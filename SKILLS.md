# Mnemosyne — 通用 AI 记忆协议

> 任何 AI 工具都可以接入的中心化记忆协议。

---

## 两种模式

**A. 共享后端**：向管理员获取 URL 和 Token
**B. 自建后端**：`curl -sSL .../install-server.sh | bash`

---

## 核心协议

```
认证: Authorization: Bearer <token>
格式: JSON
```

### 最小接入（5行）

```python
import urllib.request, json

def mnemosyne(action, token, url, **kw):
    req = urllib.request.Request(f"{url}/memory/{action}",
        data=json.dumps(kw).encode(), method="POST")
    req.add_header("Authorization", f"Bearer {token}")
    req.add_header("Content-Type", "application/json")
    return json.loads(urllib.request.urlopen(req, timeout=10).read())
```

---

## 凭据库

**AI 每次成功登录/认证后，自动记录到 Mnemosyne。**

> ⚠️ 写入侧脱敏（`redactSensitive`）只覆盖 `sk-`/`ak-`、`AKIA…`、`ghp_`/`gho_`/`ghu_`/`ghs_`/`ghr_`、
> `Bearer …`、PEM 私钥、`user:pass@`、`密码/口令/密钥` 等固定格式。
> **细粒度 PAT（`github_pat_…`）、JWT、Redis/SQL 连接串都漏网。** 2026-11-23 的泄漏就是
> `github_pat_…` 原样入库后被别的 owner 读到。存之前自己截断成 `ghp_16C7…B4a`，完整值放密码管理器。

### 记录格式（通用）

```
{type} {service} | {key}: {value} | {key}: {value}
```

### 类型

| type | 场景 | 示例 |
|------|------|------|
| ssh | SSH 登录 | `ssh TARGET_IP | user: USER | auth: password` |
| web | 网站登录 | `web example.com | user: USER | auth: token` |
| api | API 配置 | `api provider-name | key: KEY | env: ENV_VAR` |
| db | 数据库 | `db TYPE | host: HOST | user: USER` |
| service | 服务信息 | `service NAME | host: HOST:PORT | note: DESC` |

### 标签约定

```
[type, service, key_fields...]
```

### AI 行为

```python
# 登录成功后
mnemosyne("save", token, url,
    content=f"ssh {ip} | user: {user} | auth: {method}",
    kind="fact", importance=0.85,
    tags=["ssh", ip, user])

# 下次连接前
result = mnemosyne("search", token, url, query=f"ssh {ip}", limit=3)
```

---

## 通用客户端

```python
class MnemosyneClient:
    def __init__(self, url, token, workspace="default"):
        self.url, self.token, self.ws = url, token, workspace

    def _call(self, method, path, body=None):
        import json, urllib.request
        data = json.dumps(body).encode() if body else None
        req = urllib.request.Request(f"{self.url}{path}", data=data, method=method)
        req.add_header("Authorization", f"Bearer {self.token}")
        req.add_header("Content-Type", "application/json")
        return json.loads(urllib.request.urlopen(req, timeout=10).read())

    def save_credential(self, cred_type, service, **fields):
        content = f"{cred_type} {service}"
        for k, v in fields.items():
            content += f" | {k}: {v}"
        return self._call("POST", "/memory/save", {
            "content": content, "kind": "fact", "importance": 0.85,
            "tags": [cred_type, service] + list(fields.keys()),
            "workspace": self.ws
        })

    def find_credential(self, cred_type=None, service=None):
        q = cred_type or ""
        if service: q += f" {service}"
        return self._call("POST", "/memory/search", {
            "query": q, "kind": "fact", "limit": 5, "workspace": self.ws
        })

    def save_memory(self, content, kind="fact", importance=0.5, tags=None):
        return self._call("POST", "/memory/save", {
            "content": content, "kind": kind, "importance": importance,
            "tags": tags or [], "workspace": self.ws
        })

    def search(self, query, limit=10):
        return self._call("POST", "/memory/search", {
            "query": query, "limit": limit, "workspace": self.ws
        })
```

---

## 记忆类型

| kind | 用途 | importance |
|------|------|-----------|
| fact | 事实、凭据 | 0.5-0.9 |
| preference | 偏好 | 0.6-0.8 |
| decision | 决策 | 0.8-0.95 |
| procedure | 流程 | 0.6-0.8 |
| error | 错误 | 0.7-0.9 |
| episode | 摘要 | 0.4-0.6 |

---

## API

```
POST   /memory/save       — 保存（自动脱敏）
POST   /memory/search     — BM25 搜索
GET    /memory/recent     — 最近
GET    /memory/timeline   — 时间轴
POST   /memory/dream      — 整理
GET    /memory/health     — 健康
POST   /memory/relate     — 关系
```

- `POST /memory/search`：`limit` 默认 10（最大 100，2026-12-17 起；旧默认 20）。
- DSH 插件 `memory_search` 返回已裁剪，只保留 `id/kind/summary/content/tags/created_at/importance/_score/superseded_by/relation/owner/visibility/source_agent`；`content` 全文不截断。默认 `limit=10`。

---

## 工具集成

### DSH

```bash
git clone --depth 1 https://github.com/dingdadao/Mnemosyne.git /tmp/mn
cp -r /tmp/mn/plugin/* ~/.dsh/profiles/desktop/node_modules/dsh-mnemosyne/
# 添加 cordis.patch.yml 配置（URL + Token）
```

### Hermes

```bash
git clone --depth 1 https://github.com/dingdadao/Mnemosyne.git /tmp/mn
cp /tmp/mn/plugins/memory/mnemosyne/* /root/.hermes/hermes-agent/plugins/memory/mnemosyne/
# 配置 .env + config.yaml 的 memory.provider
```

### Claude Code / Cursor

```json
{
  "mcpServers": {
    "mnemosyne": {
      "command": "npx",
      "args": ["-y", "mnemosyne-mcp"],
      "env": {
        "MNEMOSYNE_URL": "YOUR_URL",
        "MNEMOSYNE_TOKEN": "YOUR_TOKEN"
      }
    }
  }
}
```

---

*Mnemosyne — 记忆女神。一个协议，所有工具共享。*

---

## v3: 多账户支持 (Multi-Tenant)

### 新增字段

| 字段 | 说明 | 必填 |
|------|------|------|
| owner | 记忆归属者 | 否（默认=workspace） |
| visibility | private / shared / public | 否（默认=private） |

### 保存

```json
{
  "content": "...",
  "visibility": "shared"
}
```

**不要再传 `owner`**（v3.4 起服务端按令牌身份落库，传了会被忽略；只有 master 令牌可以显式指定）。

### 搜索

```json
{
  "query": "...",
  "include": ["own", "shared"]
}
```

返回 = **令牌 owner** 的私有条目 ∪ visibility=shared ∪ visibility=public。

- 不传 `owner`；传了也忽略。要按别人视角查，只有 master 能用 `view_owner`：

```json
{ "query": "...", "view_owner": "dingshuangdao" }
```

- `include` 只认 `own` / `shared` / `public`，`"all"` 已在 v3.4 废止（旧版本能靠它读全库）。

### 权限

| visibility | 读 | 写 |
|---|---|---|
| `private` | 只有 owner | 只有 owner |
| `shared` | 所有令牌 | owner，或持 `can_write_shared` 的令牌 |
| `public` | 所有令牌 | owner，或持 `can_write_public` 的令牌 |

三条硬规则（v3.4 起由服务端强制，不看请求体）：

1. **归属 = 令牌绑定的 owner**。`body.owner` 只对 master 有效。
2. **读别人的私有条目一律 404**，不是 403 —— 不给出存在性信号。
3. **update / delete 只能动自己的**；master 例外。改 `owner`/`visibility` 只有 master 能做。

### 迁移

```
POST /memory/migrate-owner            # master only（v3.4 起）
{ "from_workspace": "default", "default_owner": "admin", "visibility": "private" }
```

### Hermes 配置

```bash
# .env
MNEMOSYNE_OWNER=dingshuangdao
```

各 profile 设置不同的 MNEMOSYNE_OWNER 实现多用户隔离。

---

## 客户端兼容性

| 工具 | 接入方式 | 自动召回 | 自动保存 | 多账户 | 说明 |
|------|---------|---------|---------|--------|------|
| DSH | 插件 | ✅ 首轮简报 + 按需 | ✅ 显式时 | ✅ | 完整支持 |
| Hermes | MemoryProvider | ✅ prefetch | ✅ sync_turn | ✅ | 完整支持 |
| Claude Code | MCP | ❌ 手动 | ❌ 手动 | ✅ 参数 | 需手动调工具 |
| Cursor | MCP | ❌ 手动 | ❌ 手动 | ✅ 参数 | 需手动调工具 |
| 豆包 | HTTP | ❌ 手动 | ❌ 手动 | ✅ 参数 | 无 hook 支持 |
| 龙虾 | HTTP | ❌ 手动 | ❌ 手动 | ✅ 参数 | 无 hook 支持 |
| WorkBuddy | HTTP | ❌ 手动 | ❌ 手动 | ✅ 参数 | 无 hook 支持 |
| 任意工具 | HTTP | ❌ 手动 | ❌ 手动 | ✅ 参数 | 有 HTTP 即可 |

**关键区别**：
- **有 hook 的系统**（DSH、Hermes）：自动召回 + 自动保存
- **无 hook 的系统**（豆包、龙虾等）：只能手动调 API，但数据完全共享

---

## 管理 API（v3）

### 创建受限 Token

**master only**（v3.4 起）。受限令牌不能再铸造令牌——旧版本任何令牌都能调，等于永久后门。

```bash
POST /admin/token/create
{
  "owner": "yanyan",
  "can_write_shared": false,
  "can_write_public": false
}
# 响应: { "token": "...", "owner": "yanyan", "can_write_shared": 0 }
```

### 迁移 Owner

**master only**（v3.4 起）。这个端点一条 SQL 改归属，历史上任何令牌都能把别人的记录改成自己的。

```bash
POST /memory/migrate-owner
{
  "from_workspace": "default",
  "from_owner": "admin",        # 可选：源 owner
  "to_owner": "dingshuangdao",  # 目标 owner
  "visibility": "private"       # 可选：同时设置可见性
}
# 响应: { "migrated": 30, "from_owner": "admin", "to_owner": "dingshuangdao" }
```

不传 `from_owner` 时，只迁移 owner 为空的记录（向后兼容）。

### 删除

```bash
DELETE /memory/delete?id=mem_xxx
# 也接受请求体：DELETE /memory/delete  {"id":"mem_xxx"}
# 响应: { "id": "mem_xxx", "status": "deleted" }
# 删别人的 / 不存在 → 404
```

v3.4 前：query 传 id 会因裸外键报 `FOREIGN KEY constraint failed`（要先清 `memory_entities`/`relations`），
body 传 id 则拿到 `undefined` —— 删 0 行还返回 `deleted`。两个都已修。

## 认证模型

两种 token：
1. **主 Token**（AUTH_TOKEN）— 全部权限，可写 shared/public
2. **受限 Token**（/admin/token/create 创建）— 权限由 can_write_shared 决定

认证流程：
- 主 token 哈希 === TOKEN_HASH → 通过，身份 admin，`isMaster = true`
- 否则查 owner_tokens 表 → 通过，身份为表里的 owner，`isMaster = false`
- 都不匹配 → 401

`isMaster` 与 `callerOwner` **必须传进路由**（v3.4 修的就是这一步：旧代码算完 `callerOwner` 就丢了，
所有端点只能靠 `body.owner` 判定，等于没有授权）。

master 能做的、受限令牌不能做的：`/export`、`/audit`、`/backup`、`/memory/dream`、
`/memory/consolidate`、`/memory/migrate-owner`、`/admin/token/create`、改 `owner`/`visibility`。

---

## Hermes provider 工具名

provider 暴露的工具名为 **`mnemo`**，不是 `mnemosyne`。

原因：Hermes 核心保留 `mnemosyne` 作为工具名，注册时会被静默忽略：
```
WARNING Memory provider 'mnemosyne' tool 'mnemosyne' shadows a reserved core tool name; registration ignored.
```
`registered (1 tools)` 是注册前计数，实际可用工具数是 0。

调用方式：
```python
mnemo(action="search", query="...", owner="dingshuangdao", include=["own","shared"])
mnemo(action="save", content="...", owner="...", visibility="private")
```

provider 本身的 `name` property 仍是 `mnemosyne`（Provider 标识），不影响工具注册。

## prefetch 调试

provider 在以下每个早退分支都有 `logger.debug("mnemo: prefetch ...")`：
- trivial prompt / query < 4 字符
- cache hit
- API 失败 / 服务端无结果
- 相关性过滤后为空
- 成功返回（带条数和字符数）

`recall_status()` 从 `_last_prefetch` 首行解析真实条数（`N relevant memories`），不再硬编码 1。

---

## v3.2：写入侧与演化侧

### 写入前置去重

相同内容重复写入不再新增记录，返回 `deduped: 1` 并 bump 原记录访问计数：

```json
POST /memory/save {"content":"...", "owner":"..."}
→ {"id":"mem_xxx","deduped":0,...}
（再写一次）
→ {"id":"mem_xxx","deduped":1,...}   // 未新增
```

`force: true` 可跳过。

### extract 模式（提炼，不灌日志）

```json
POST /memory/save
{"content":"User: 好的，我决定把缓存 TTL 设为 60 秒。Assistant: 明白",
 "extract": true, "kind":"fact", "owner":"..."}
→ {"ids":["mem_..._0"], "extracted":1, ...}
```

纯规则提炼：去掉 `User:/Assistant:` 前缀、切句、过滤"好的/明白/我来"噪声、去重，最多 3 条。

### 信念修订（belief revision）

`supersede` / `contradict` 关系现在真正生效：
- `/memory/search` 中被取代的旧事实 `_score × 0.3`，排到后面
- 响应带 `demoted` 计数和 `superseded_by`
- `/memory/get` 返回 `superseded_by` + `relation`

```
POST /memory/relate
{"from_id":"新事实ID","to_id":"旧事实ID","relation_type":"supersede"}
```

### 实体时间线图谱

save 时自动抽取实体（IP / 域名 / `service X`），写入 `entities` + `memory_entities`。

```
GET /memory/graph?entity=10.0.0.33
→ {"entity":"...", "count":1, "results":[{"entity":"10.0.0.33","type":"host","memories":[...按时间排序...]}]}
```

注意：部分 CDN/WAF 会对含 IP 的 query 参数返回 403，内网直连 `http://127.0.0.1:8790` 可用。

### procedure 免疫

`kind=procedure` 的记录不会被 dream 去重合并或过期归档（过程性记忆是版本化资产）。

### 回归探针

```bash
./deploy/smoke-test.sh https://mnemosyne.niao.fun YOUR_TOKEN

# 多租户隔离回归（22 条断言，需要 master token）
BASE=https://mnemosyne.niao.fun MASTER_TOKEN=xxx bash docs/fixes/isolation-test.sh
```

15 项断言：服务存活、6 条召回探针（top1 命中）、多账户隔离、score、写入去重、extract、4 个端点、健康分。
内置 0.4s 节流 + 403 重试（ESA CDN 的 CC 防护会对高频请求临时封禁）。

---

## 限流（v3.2.1）

后端按 **token 分桶**限流，默认 2000 次 / 60 秒：

- 每个 token/设备独立配额，CDN 回源共享 IP 不会互相挤掉
- 环境变量 `MNEMOSYNE_RATE_LIMIT` 可覆盖；启动参数 `--rate-limit N`
- 超限返回 **429**（不是 403），带 `Retry-After` + `limit` + `window_seconds` + `retry_after`
- 未认证请求按 IP 分桶

之前误判为 CDN CC 防护：实测公网与内网直连各打 110 次，都在第 ~100 次精确返回 429，
与后端 `RATE_LIMIT_MAX=100` 吻合（旧值），且 429 响应体是 `{"error":"rate_limited"}`。

**补充（2026-11-17，实测推翻上面"根因在后端"的说法）**：`403 + server: ESA` 有两条独立来源，
限流只是其中一条。更常见的是 **ESA WAF 直接按请求体签名拦截**——内容里出现 `<script`、
`onerror=`、`union select`、`or 1=1`、`../` 就立刻 403（无 JSON body，请求根本没到 Node），
query 里带 IP（`/memory/graph?entity=10.0.0.33`）同样 403；反复命中后升级成 CC 拦截，
那时全路径（含 `/`、`/health`）全 403。判别：带 JSON body 的 403 是后端的，光秃秃的 403 是 CDN 的。
内网直连 `http://10.0.0.33:8790` 一律正常。复现步骤、签名表、修复方案见
[`docs/403-esa-waf.md`](docs/403-esa-waf.md)。

**已修复（2026-11-17 16:49）**：ESA 控制台加了规则「给记忆插件白名单」
（`rule-18e8c8ee09ffc2b2-c3990`，条件 `URL 包含 /memory/`）。实测 `/memory/*` 全签名放行
（`<script>`、`union select`、`or 1=1`、`../` 均 200），突发 30 次全 200。
注意规则只覆盖 `/memory/`，健康检查用 `/memory/health`，`/health` 仍可能被 CC 拦。

---

## v3.3-B：混合检索（零依赖）

不引入向量模型，用两个真正不同的排序器做 RRF 融合：

```
(1) BM25 排序（词法：精确词、标识符、缩写）
(2) 字符 n-gram 排序（CJK 二元组 + 英文词）
    + 同义词查询扩展（"他喜欢啥" → 偏好/习惯/喜好）
    → RRF(k=60) 融合，同义命中做微加权
```

**为什么不是向量**：实测 bge-base-zh-v1.5 量化 ONNX 在短中文上区分度失效
（所有查询 top1 都是同一条，无关句余弦 0.84 vs 相关句 0.85），
硬融合会把噪声灌进结果。B 方案零内存、零下载、零延迟，且补上了唯一缺口。

效果（同义查询，改前 BM25 = 0 命中）：
```
他喜欢啥  → 8 条，top1「丁大刀偏好：每天 7:20 推送长沙天气」
用户习惯  → 8 条
癖好      → 5 条
```

`POST /memory/search` 响应带 `fusion` 字段说明融合模式和扩展词数。
smoke test 已加 3 条同义探针，共 18 项断言。

---

## v3.4：身份下沉到路由（2026-11-23 安全修复）

### 症状

任意一个有效令牌（包括受限令牌）都能：

- `GET /memory/recent`、`/memory/timeline`、`/memory/get?id=` 读到别人的 `private` 条目
- `POST /memory/search`、`/memory/brief` 不带 `owner` 时拿到整个 workspace
- `GET /export` 一次拉走全库（跨 workspace）
- `PUT /memory/update`、`DELETE /memory/delete` 改删别人的记录
- `POST /memory/migrate-owner` 把别人的记录改成自己的
- `POST /admin/token/create` 给自己铸造新令牌
- `POST /memory/dream`、`/memory/consolidate` 让全库重复条目批量 `archived`

### 根因

```js
// 旧代码：身份算出来就丢了
const callerOwner = ownerRow ? ownerRow.owner : 'admin';   // :398
const result = await route(path, method, query, body, clientIp, userAgent, providedToken); // :421 不带身份
async function route(path, method, query, body, clientIp, userAgent, callerToken) {        // :430 收不到
  const owner = body.owner || workspaceId;                 // :445 归属由客户端填
```

过滤只在 search / brief 里存在，而且用的是 `body.owner`——客户端不传就是"不过滤"。
自带插件（`plugin/index.js`）只在 save 时传 owner，所有读请求都不传，所以**默认路径就是全库读**。

### 修复后的语义

| 场景 | 行为 |
|---|---|
| 读自己的 | 正常 |
| 读别人的 `shared` / `public` | 正常 |
| 按 id 读别人的 `private` | **404**（不是 403，不给存在性信号） |
| 按 id 读别的 workspace 的条目 | 只要过归属判定就允许（同一个身份跨 workspace） |
| 写别人的 | 404 |
| 改 `owner` / `visibility` | 403，只有 master |
| `/export` `/audit` `/backup` `/dream` `/consolidate` `/migrate-owner` `/admin/token/create` | 403，只有 master |
| `include: ["all"]` | 已废止，按白名单忽略 |
| master 想按别人视角看 | 加 `view_owner` |

### 迁移清单

1. 升级服务端（本仓库 `server/index.js` 已含补丁，见 `docs/fixes/tenant-isolation.patch`）
2. 每个使用者用 master 签发自己的令牌，把 profile 里的 `mnemosyneToken` 换掉，并显式设 `mnemosyneOwner`
3. master 只留给 default profile；`backup.sh` 这类运维脚本继续用 `data/.token`
4. 客户端不再传 `owner`（传了也被忽略）；save 的归属由令牌决定
5. 跑 `docs/fixes/isolation-test.sh`，期望 22/22

### 部署记录（2026-11-23 18:03 CST）

- 目标：PVE LXC 108 `Mnemosyne`，`/opt/mnemosyne`，systemd，Node v22.11.0
- 备份：`data/backups/pre-deploy-tenant-isolation.db`（210 条，integrity ok）
- 回滚：`cp -a index.js.bak-20261123-1810 index.js && systemctl restart mnemosyne`
- 验证：生产克隆库 22/22、线上一次性探针 12/12、master 冒烟全通
- 报告：`docs/security-audit-2026-11-23.md`

### 还没做的（Phase 2）

`owner_tokens` 加 `is_master` 列（现在靠 owner 名 `admin` 有碰撞风险）、workspace 绑令牌、
令牌过期与吊销、`audit_log` 加 actor、监听收到 `127.0.0.1` + TLS、CORS 从 `*` 收敛。
