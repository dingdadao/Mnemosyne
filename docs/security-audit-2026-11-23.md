# Mnemosyne 多租户权限模型审计报告

| 项 | 值 |
|---|---|
| 审计对象 | `server/index.js`（950 行，md5 `027316e7657e7c99d2759c6f358779e2`，工作树含未提交的 +5 行 v4 brief 改动） |
| 相关文件 | `server/db.js`（schema + 预备语句）、`server/search.js`、`plugin/index.js`（客户端） |
| 部署形态 | 远程 `https://mnemosyne.niao.fun` → 源站 `10.0.0.33:8790`（PVE LXC 108，`/opt/mnemosyne`，systemd），`HOST` 默认 `0.0.0.0`（index.js:30） |
| 生产版本（部署前） | 945 行，md5 `a7ca75771954f41031f4becefcade479`，Node v22.11.0 —— 比仓库少 delete 的 5 行 FK 清理 |
| 审计方法 | 静态读码 + 双实例对照实验（未打补丁 :18790 / 已打补丁 :18791，Node 20.2.0）+ 生产 DB 克隆回归 + 生产一次性探针 |
| 结论 | **隔离层不存在**：token 只完成认证，身份没有进入任何数据通路。22 条断言修复前 5 通过、修复后 22 通过 |
| 修复状态 | **已部署生产**（2026-11-23 18:03 CST）：生产克隆库 22/22，生产实测探针 12/12，备份与回滚点已留（见 §8） |

---

## 1. 一句话结论

这条服务只有 **认证**（token 是否有效）和 **workspace 字符串**这两层概念，**没有授权**。`owner` 与 `visibility` 是数据库里的两列装饰，读的时候不参与 SQL，写的时候由客户端填。任何持有令牌的人，读到的是整个 workspace 的全部记忆；能改的也是全部记忆。

三个根因：

| # | 根因 | 证据 |
|---|---|---|
| R1 | 身份算出来了，但没进路由 | `callerOwner` 在 index.js:398 计算后**再无任何引用**；`route()` 的调用（:421）与签名（:430）都不带身份；`ctx.isMaster` 在路由内部不可见，所以**没有任何端点能做 master 判定** |
| R2 | 过滤只在 2 个端点存在，且默认 fail-open | search / brief 用 `body.owner` 决定过滤范围（:594、:543），`owner` 缺省即 `''`，代码走"不过滤"分支；而自带插件只在 save 时传 owner，所有读请求都不传 |
| R3 | 破坏性端点零校验 | update / delete / migrate-owner / dream / consolidate / token-create / export / audit 全部只校验令牌有效性 |

补充一个被忽略的事实：**workspace 也不是服务端强制的**（index.js:431 `const workspaceId = query.workspace || body.workspace || 'default'`）。也就是说从认证到数据，整条链路上没有一个边界是服务端说了算的。

---

## 2. 发现清单

严重度口径：P0 = 直接泄漏或破坏他人数据 / 提权；P1 = 功能假成功或安全控制形同虚设；P2 = 设计缺陷，P0 的温床；P3 = 加固项。

| ID | 级别 | 端点 | 行号 | 现象 | 实测 |
|---|---|---|---|---|---|
| P0-01 | 严重 | `GET /memory/recent` | 642 | 无 owner / visibility 过滤 | 用 yanyan token 直接读到 dingdadao 的 private 凭据全文 |
| P0-02 | 严重 | `GET /memory/get` | 518 | 按 id 直取，无过滤、无 workspace 校验 | 他人 private → 200；且可跨 workspace 取（`workspace_id=redact` 也能取） |
| P0-03 | 严重 | `GET /memory/timeline` | 633 | 同 recent，无过滤 | 他人 private 条目出现 |
| P0-04 | 严重 | `POST /memory/search` | 594 | `owner` 由客户端给，缺省 = 全量；`include:["all"]` 直接放行 | 不带 owner（= 插件默认行为）→ 读到他人 private |
| P0-05 | 严重 | `POST /memory/brief` | 543 | 同 search；`owner=''` 时 `visible = allMemories` | 首轮简报直接把别人的记忆注入到别人会话 |
| P0-06 | 严重 | `GET /export` | 702 | 无 master 校验、无 workspace 限制 | 任意 token 一次拉走全部 workspace 的 private 条目 |
| P0-07 | 严重 | `PUT /memory/update` | 649 | 无归属校验；可改任意条目正文 | 改写他人凭据正文（写入侧脱敏会把它变成 `[REDACTED:secret]`，等于不可逆销毁） |
| P0-08 | 严重 | `DELETE /memory/delete` | 661 | 无归属校验 | 他人记录被删，返回 `deleted` |
| P0-09 | 严重 | `POST /memory/migrate-owner` | 891 | 无校验，一条 SQL 批量改 owner | yanyan 执行后 `migrated: 1`，dingdadao 的记录归属变成 yanyan |
| P0-10 | 严重 | `POST /admin/token/create` | 857 | **零校验**（不是"漏了 caller"，是连 `isMaster` 都拿不到） | yanyan 给自己铸造了 `can_write_shared=1` 的令牌（持久化后门） |
| P0-11 | 严重 | `POST /memory/dream`、`/memory/consolidate` | 800 / 740 | 跨 owner 归档、合并、改写 | 任何人可让全库的重复条目批量 `archived` |
| P0-12 | 严重 | `GET /audit` | 695 | 无限制 | 任意 token 可读全部操作记录（谁在什么时候访问了什么 id） |
| P1-01 | 高 | `PUT /memory/update` | 649 | `visibility` / `owner` 被静默忽略，仍返回 `status: updated` | 提交 `visibility: shared` 后查询仍是 `private` |
| P1-02 | 高 | `DELETE /memory/delete` | 661 | 只读 `query.id`；DELETE 请求体根本没解析（:407 仅 POST/PUT）→ `body.id` 恒为 `undefined` | body 传 id：返回 `deleted`，实际一行没删 |
| P1-03 | 高 | `POST /memory/summarize` | 775 | `dryRun` 在此作用域未定义（定义在 :742 的 consolidate 里） | 恒 500 `{"error":"dryRun is not defined"}` |
| P1-04 | 高 | `redactSensitive` | 170-186 | 只覆盖 `gh[pousr]_`，**不覆盖细粒度 PAT `github_pat_...`** | 原样入库；这解释了为什么泄漏的是"PAT 全文" |
| P1-05 | 高 | `POST /backup` | 712 | `db.backup()` 是异步，未 await 就返回 `backed_up` | 部署时实测：接口返回时文件 **0 字节**，几秒后才涨到 581 KB。备份脚本据此认为成功，中间若进程退出就是空备份 |
| P2-01 | 中 | `POST /memory/save` | 445 | `owner = body.owner \|\| workspaceId`，客户端说了算 | 冒充任意 owner 落库 |
| P2-02 | 中 | 全局 | 431 | workspace 由 query/body 决定 | 客户端可切任意 workspace，隔离边界失效 |
| P2-03 | 中 | search / brief | 595 | `include` 里的 `all` 选项跳过全部过滤 | `{"include":["all"]}` 直读他人 private |
| P2-04 | 中 | 部署 | `cordis.patch.yml` | desktop profile 用 master token 直连、`workspace: 'default'`、未设 `mnemosyneOwner` | 身份恒为 `admin`；若 wx2/wx3 复用同一 token，三端同一身份（需在 10.0.0.33 上核对） |
| P2-05 | 中 | `owner_tokens` | 279-285 | 无 `expires_at`、无吊销、无轮换 | 令牌泄漏即永久有效 |
| P3-01 | 低 | `audit_log` | 287-296 | 无 actor 列，只有 ip/ua | 无法回答"是哪个 owner 读的" |
| P3-02 | 低 | CORS | 349 | `Access-Control-Allow-Origin: *` | 任意站点可携带令牌调用 |
| P3-03 | 低 | 监听 | 30 | `0.0.0.0` + 明文 HTTP（依赖 CDN 终止 TLS） | 内网可直连源站明文 |
| P3-04 | 低 | `POST /backup` | 712 | 返回服务器绝对路径 | 目录结构泄漏；且写盘无配额 |
| P3-05 | 低 | `/stats`、`/memory/stats/detailed` | 690 / 783 | 聚合数字跨 owner | 可推断他人记忆量、活跃度 |

路由总数 23，修复前真正做了 owner+visibility 过滤的端点：**0**（search/brief 只在客户端主动传 owner 时才过滤，而自带客户端不传）。

---

## 3. 关键证据（实测输出摘录）

实验环境：本地起两份实例，同一份 fixture，`auditmaster123` 作 master，`yanyan` 作被审计身份。

### 3.1 读：任意 token 拿到他人 private 凭据

```text
### yanyan GET /memory/recent
      "content": "GitHub PAT = ghp_FAKE_AUDIT_TOKEN_0001 (fake fixture)",
      "owner": "dingdadao",
      "visibility": "private"

### yanyan POST /memory/search   （不带 owner —— 等同插件默认行为）
  "count": 1, "total": 1,
      "content": "GitHub PAT = ghp_FAKE_AUDIT_TOKEN_0001 (fake fixture)",
```

插件侧可直接对照：`plugin/index.js:223` 只有 save 带 `owner`，`memory_search`（:249）与 brief（:460）都不带。所以"search 过滤正确"只在手工传参时成立。

### 3.2 写：改、删、夺权

```text
### yanyan PUT /memory/update  → {"status":"updated"}
### yanyan DELETE /memory/delete?id=... → {"status":"deleted"}
### yanyan POST /memory/migrate-owner {"from_owner":"dingdadao","to_owner":"yanyan"}
{"migrated": 1, ...}
### 复查： "owner": "yanyan"            ← 归属已被夺走
```

### 3.3 提权：自我铸造令牌

```text
### yanyan POST /admin/token/create
{"token": "e5d43d20...", "owner": "dingdadao", "can_write_shared": 1, "can_write_public": 1}
```

### 3.4 假成功

```text
### yanyan PUT /memory/update {"visibility":"shared"} → {"status":"updated"}
### 复查                          → "visibility": "private"      ← 静默忽略
### yanyan DELETE（body 传 id）   → {"status":"deleted"}          ← 未删
### POST /memory/summarize        → {"error":"dryRun is not defined"}
```

### 3.5 脱敏缺口

```text
classic=[REDACTED:github_token]  finegrained=github_pat_11ABCDEFG...   ← 后者原样入库
```

---

## 4. 修复

### 4.1 补丁

`docs/fixes/tenant-isolation.patch`（341 行，23 处改动），核心是把身份变成路由的第一等参数，并把过滤收到一处：

```js
// index.js:421  把身份传进路由
const result = await route(path, req.method, query, body, clientIp, userAgent,
                           providedToken, { callerOwner, isMaster });

// 新增统一判定：归属来自 token，不读 body.owner
function filterVisible(rows, ctx, include = DEFAULT_INCLUDE, viewOwner = '') {
  if (ctx.isMaster && !viewOwner) return rows;      // master 全量，可用 view_owner 收窄
  const owner = ctx.isMaster ? viewOwner : ctx.callerOwner;
  return rows.filter(m => {
    if (memOwner(m) === owner) return true;
    const v = memVis(m);
    return (v === 'shared' && include.includes('shared'))
        || (v === 'public' && include.includes('public'));
  });
}
```

逐个端点的处置：

| 端点 | 修复后行为 |
|---|---|
| save | `owner` 只取 `ctx.callerOwner`（master 可显式指定） |
| get / timeline / recent / graph / duplicates / memory/health | 统一过 `filterVisible`；不可见一律 **404**（不做存在性探针） |
| search / brief | 同上一行；`include` 收窄到 `own/shared/public` 白名单，`all` 废除；master 可 `view_owner` |
| update | 先取原记录校验归属；`owner/visibility` 只有 master 能改，且 `visibility` 需过白名单与 `canWriteShared`；返回值回显真实状态 |
| delete | `id` 支持 query 与 body；校验归属；删主表前在同一事务里清 `memory_entities` / `relations`；返回 `changes` |
| export / audit / backup / dream / consolidate / migrate-owner / token-create | `requireMaster`（403） |
| summarize | `body.dry_run !== true`（修 ReferenceError） |
| getMemory | 仍支持跨 workspace 按 id 取，但必须过归属校验 |

### 4.2 应用

> 仓库当前**已经应用**该补丁（`server/index.js` = 1022 行，md5 `8b0abfa8`，与生产一致）。
> 下面步骤用于另一套尚未升级的部署。

```bash
cd /path/to/mnemosyne
cp -a server/index.js /tmp/index.js.bak-$(date +%Y%m%d-%H%M%S)   # 先留原件
git apply --check docs/fixes/tenant-isolation.patch                # 已验证通过
git apply docs/fixes/tenant-isolation.patch
systemctl restart mnemosyne
curl -s -H "Authorization: Bearer $TOKEN" http://127.0.0.1:8790/health | head -3
bash docs/fixes/isolation-test.sh        # 期望 22/22
```

回滚：

```bash
git checkout -- server/index.js
# 或 git apply -R docs/fixes/tenant-isolation.patch
```

### 4.3 上线前后必须核对的一件事

补丁把"过滤"改成"按 token 身份过滤"，但**它分不清令牌属于谁**——`isMaster` 只看令牌哈希是否等于 `.token`，与 owner 名无关。部署时核对生产 `owner_tokens`，实况是：

```text
tokens: 4   ["admin"(master), "testrestricted", "yanyan", "yanyan"]
memories: 210   分布: default 84 / dingdadao 93 private + 5 shared / anan 5 / wafprobe 20 / smoke 2 / 一个十六进制 owner 1
```

两件事：

1. **yanyan 已经持有 owner token（不是 master）**，所以补丁对她立刻生效：她的可见范围从"整个 default 工作区 210 条"收缩到"自己的 + shared/public"。这是预期行为，但要提前打招呼，否则她会以为记忆丢了。
2. **`yanyan` 有两个令牌**（两条 hash 不同、owner 相同）。同一个身份多把钥匙，轮换时会漏掉一把。建议保留一把、删掉另一把：

```bash
# 先确认哪把在用（看审计里的 IP/UA），再删
sqlite3 data/mnemosyne.db "select rowid, owner, datetime(created_at,'unixepoch') from owner_tokens order by rowid;"
sqlite3 data/mnemosyne.db "delete from owner_tokens where rowid = <要删的那一行>;"
```

master 仍然只留给 default profile；其余人用 `/admin/token/create` 各自签发。

---

## 5. 验证

```bash
# 基线（修复前应为 5/22）
BASE=http://127.0.0.1:8790 MASTER_TOKEN=$TOKEN bash docs/fixes/isolation-test.sh
# 回归（修复后应 22/22）
BASE=http://127.0.0.1:8791 MASTER_TOKEN=$TOKEN bash docs/fixes/isolation-test.sh
```

本次实测对照：

| 断言 | 修复前 | 修复后 |
|---|---|---|
| recent / timeline / search / get 隐藏他人 private | FAIL | PASS |
| search 可见他人 shared、get 他人 shared 200 | PASS | PASS |
| `include:["all"]` 不能绕过 | FAIL | PASS |
| save 时 `body.owner` 被忽略 | FAIL | PASS |
| export / audit / token-create / migrate-owner / dream 非 master → 403 | FAIL | PASS |
| update / delete 他人 → 404 | FAIL | PASS |
| 非 master 改 visibility → 403；master 改 → 生效 | FAIL | PASS |
| delete body 传 id 真删 | FAIL | PASS |
| 带 relation 删除成功 | PASS | PASS |
| summarize 不再 500 | FAIL | PASS |
| **合计** | **5 / 22** | **22 / 22** |

生产侧（2026-11-23 18:03 部署后）：

| 验证 | 方式 | 结果 |
|---|---|---|
| 全量回归 | 生产备份库克隆 + 容器内 8791 实例 | 22 / 22 |
| 线上实况 | 一次性探针令牌打 12 条关键断言（读面 4 条、管理面 5 条、写面 3 条） | 12 / 12 |
| 主流程 | master：save → get → search → delete → brief → export → audit | 全通，删后 404 |

---

## 6. 对上一版结论的修正

上一稿的判断建立在"search / brief 是好的，其余端点是坏的"。逐条实测后需要改 6 处——这些改动不削弱结论，反而把结论推得更彻底：**没有一个是好的**。

| 上一版说法 | 实测 / 读码事实 | 影响 |
|---|---|---|
| search 与 brief 的权限模型正确 | 只在你手工传 `owner` 时正确。`owner` 缺省即全量（:594 / :543），而插件从不传 → 默认就是全库读 | 读面泄漏从 2 个端点扩到 5 个，且默认路径就是泄漏路径 |
| `/memory/recent` 是"忘了加过滤" | 不是忘：`callerOwner` 算出来了却没进 `route()`，路由根本没有身份可用。加过滤只能靠客户端传参——那还是没修 | 修复必须改路由签名，不是补一个 `if` |
| `/admin/token/create` 只检查 master | **零检查**。`isMaster` 在 HTTP 处理器作用域内，`route()` 拿不到，所以不存在任何 master-only 端点 | 任何令牌都能铸造新令牌，等于持久化后门；优先级从 P0-5 提到 P0-10 |
| 删除走 query 会报 `FOREIGN KEY constraint failed` | **你测的是生产，报错是真的**：生产跑的是 945 行旧构建（md5 `a7ca7577`），比仓库少 5 行链接表清理，而 better-sqlite3 默认 `foreign_keys=1`。仓库版本已修（:664-665），本次部署一并带上。另一个隐性问题是 DELETE 不解析请求体（:407）→ body 传 id 时删 0 行还返回成功 | 两个症状分开修：报错在仓库已修，假成功在补丁里修 |
| 修好过滤后 yanyan 仍是 admin | 生产核对：她持有的是 **owner token**，不是 master（master 只有 `admin` 一把，在 `data/.token`）。先前她能看到全部，是因为过滤根本没生效，不是因为她有 admin 权限 | 补丁对她立即生效；需要提前告知她可见范围会收缩，否则会被当成"记忆丢了" |
| `redactSensitive` 写好但从未调用 | 实际在 save（:440）与 update（:650）都调用了。真实缺陷是 pattern 不覆盖 `github_pat_` 细粒度 PAT | 你看到的 PAT 全文，不是"没脱敏"，是"这种格式不在名单里" |

另外补了上一稿漏掉的 4 个 P0：`timeline`、`migrate-owner`（所有权转移，破坏性最强）、`dream` / `consolidate`（跨 owner 归档）、`audit`。

---

## 7. 残余风险与 Phase 2

补丁关的是"端点级越权"。下面这些是结构问题，不能靠一个 patch 解决：

1. **`owner` 名可以被 master 复用为身份**。目前 master 用令牌哈希识别，但 master 写入的行 `owner='admin'`；若有人铸造 `owner='admin'` 的 owner token，就能读这些行。建议 `owner_tokens` 增 `is_master` 列，master 判定改读库。
2. **workspace 仍是客户端选的**（:431）。多租户语义应改成 token 绑定 workspace 白名单。
3. **令牌无过期、无吊销**（`owner_tokens` 无 `expires_at` / `revoked_at`）。建议 90 天轮换 + 支持吊销列表。
4. **审计缺 actor**（`audit_log` 无 `actor` 列）。建议加列，并补 `read` / `list` / `export` 的访问审计（现在 `read` 只记 memory_id，不记谁读的）。
5. **传输面**：`0.0.0.0` + 明文（:30、:936）。建议监听 `127.0.0.1`，由反代终止 TLS；CORS 从 `*` 收敛到白名单。
6. **客户端契约**：`plugin/index.js` 的 search/brief 应显式带 `owner`（补丁后服务端会忽略它，但显式化能防止再次误判），并去掉 save 时 `owner: 'default'` 的默认值，改由服务端身份决定。
7. **回归测试入 CI**：`docs/fixes/isolation-test.sh` 适合直接放进 smoke-test，防止下一次加端点时重新 fail-open。

---

## 8. 部署记录（2026-11-23 18:03 CST）

目标：PVE LXC 108 `Mnemosyne`，`/opt/mnemosyne`，systemd unit `mnemosyne.service`（`/usr/local/bin/node` v22.11.0，`--port 8790 --host 0.0.0.0 --data-dir /opt/mnemosyne/data`）。

| 步骤 | 结果 |
|---|---|
| 备份 | `data/backups/pre-deploy-tenant-isolation.db`（`backup()` await 完成：142 页、210 条、`integrity_check: ok`）。先前用 `/backup` API 也做过一次，接口返回时文件 0 字节、几秒后才写满 → 见 P1-05 |
| 源码留档 | `index.js.bak-20261123-1810`（40640 B，md5 `a7ca7577`） |
| 上线内容 | 945 行旧构建 → 1022 行：仓库 v4 的 5 行 delete FK 修复 + 隔离补丁（新增 72、改写 47，逐行核对无夹带） |
| 新文件 | md5 `8b0abfa8db46bbb0f84fc0d2312159de`，权限 711 root:root |
| 重启 | `systemctl restart mnemosyne` → active，`/health` 200 |
| 克隆库回归 | 用备份库在容器内起 8791 实例跑全量断言 → **22/22** |
| 生产探针 | 铸造一次性 `deploy-audit-probe` 令牌跑 12 条关键断言 → **12/12**，随后删除该令牌 |
| 主流程冒烟 | master：save / get / search / delete / brief / export / audit 全部正常，删后 `GET` = 404 |
| 现场清理 | 冒烟与探针产生的测试记录已删，`memories` 回到 210，`owner_tokens` 回到 4 条 |
| 仓库同步 | 同一补丁已应用到 `server/index.js` 并入库，仓库与生产 md5 一致 |

回滚（一分钟内完成）：

```bash
ssh pvehost 'pct exec 108 -- bash -lc "cd /opt/mnemosyne && cp -a index.js.bak-20261123-1810 index.js && systemctl restart mnemosyne"'
```

部署后立即生效的行为变化（均在预期内）：

- master 写入且未显式指定 owner 时，归属从 `default` 变成 `admin`（= master 令牌绑定的 owner）。插件始终显式传 `owner: 'default'`，所以插件侧写法不变。
- yanyan 的可见面从 210 条收缩到 shared/public；她的写入 owner 从"客户端随便填"变成 `yanyan`。
- 非 master 调 `/export`、`/audit`、`/backup`、`/dream`、`/consolidate`、`/migrate-owner`、`/admin/token/create` 一律 403。crontab 里的 `backup.sh` 用 `data/.token`（master），不受影响。

---

## 9. 附录

### A. 行号索引（`server/index.js`，修复前）

| 用途 | 行 |
|---|---|
| 敏感模式表 | 170-186 |
| 监听地址默认值 | 30 |
| `callerOwner` 计算（之后无引用） | 398 |
| 请求体解析（仅 POST/PUT） | 407 |
| `route()` 调用（不带身份） | 421 |
| `route()` 签名 | 430 |
| workspace 由客户端决定 | 431 |
| save 的 owner 来源 | 445 |
| get | 518 |
| brief 过滤块 | 543-556 |
| search 过滤块 | 594-612 |
| timeline | 633 |
| recent | 642 |
| update | 649 |
| delete | 661 |
| audit | 695 |
| export | 702 |
| backup | 712 |
| consolidate | 740 |
| summarize（`dryRun` 未定义） | 775 |
| dream | 800 |
| admin/token/create | 857 |
| graph | 873 |
| migrate-owner | 891 |
| CORS `*` | 349 |

### B. 实验环境

- Node 20.2.0（系统默认 v25.9.0 与 `better-sqlite3` ABI 不兼容，需指定 20.x）
- 两份实例：`:18790`（未打补丁，基线）、`:18791`（打补丁，回归），各自独立 `--data-dir`
- fixture：`owner=dingdadao` 的 private / shared 条目、master 铸造的 `owner=yanyan` 令牌
- 数据均为本地生成，未接触生产库

### C. 交付物

| 文件 | 说明 |
|---|---|
| `docs/fixes/tenant-isolation.patch` | 端点级隔离修复（23 处改动，`git apply --check` 通过） |
| `docs/fixes/isolation-test.sh` | 22 条隔离回归断言，`BASE` / `MASTER_TOKEN` 参数化 |
| `docs/security-audit-2026-11-23.md` | 本报告 |
