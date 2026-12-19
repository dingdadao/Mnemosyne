---
name: mnemosyne-center
description: Read and write the operator's central Mnemosyne memory bank from any agent tool (dsh, Hermes, Claude Code, Cursor, scripts). Covers LAN-direct connection, the three master tables, credential storage rules, owner/workspace conventions, and the SQLite pitfalls when editing memories by hand.
---

# 中心记忆库（Mnemosyne）

跨设备、跨 agent 共用的一份记忆。三台机器（Mac mini / 10.0.0.11 / 10.0.0.29）看到的都是同一份数据。

## 什么时候该用

- 需要「上次做过什么 / 之前怎么定的 / 那台机器什么配置」
- 要取凭据（账号、密码、token、SSH key 位置）
- 要把结论、决策、踩坑留下来给别的 agent 用
- 用户说「上次 / 之前 / 继续 / 那个」

## 一、连接（按顺序试，别一上来就用域名）

| 方式 | 地址 | 用在哪 |
|---|---|---|
| **局域网直连** | `http://10.0.0.33:8790` | 和设备在 10.0.0.0/24 同一网段时，**优先用这个** |
| 公网域名 | `https://mnemosyne.niao.fun` | 设备在外网时才用 |
| MCP | 见第四节 | agent 需要工具形态时 |

**为什么先走 IP**：域名链路是 `DNS(10.0.0.30) → WAF(10.0.0.31) → 后端(10.0.0.33:8790)`，绕出去还会落到 CDN。局域网内直连 3 个跳板全省。

**IPv6 的坑**：某些机器 DNS 会先解析到 IPv6 而没有到那边的路由，表现为请求挂到超时（不是拒绝）。写客户端时把 socket 地址族钉成 IPv4，或直接用 IP。

认证：`Authorization: Bearer <token>`，token 在各自环境的 `.env`（`MNEMOSYNE_TOKEN`）。

```bash
curl -X POST http://10.0.0.33:8790/memory/search \
  -H "Authorization: Bearer $MNEMOSYNE_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{"query":"凭据总表","limit":5,"workspace":"default"}'
```

## 二、API 速查

| 方法 | 路径 | 说明 |
|---|---|---|
| POST | `/memory/save` | 存一条：content / kind / summary / tags / importance / visibility / owner |
| POST | `/memory/search` | 检索：query / limit / workspace / owner / kind |
| GET | `/memory/recent` | 最近的：workspace / limit |
| POST | `/memory/brief` | 开场简报：goal / budget |
| PUT | `/memory/update` | 改：id + content/summary/kind/tags/importance |
| DELETE | `/memory/delete` | 删：id |
| POST | `/backup` | 备份（服务端 cron 每 6 小时也在跑） |

`kind` 取值：`fact` / `preference` / `decision` / `procedure` / `error` / `credential`。

**事件只增不改，活状态覆盖更新**：事件（做过什么）不要改写历史；活状态（现在是啥样）用 update 覆盖，summary 前缀写 `[LIVE]`。

## 三、三张总表（动手前先查）

```
凭据总表   → memory_search「凭据总表」    账号/密码/密钥/SSH 在哪
能力总表   → memory_search「能力总表」    要做 X 该用哪个技能
仓库清单   → memory_search「仓库清单」    代码仓库在哪
资产总表   → memory_search「资产总表」    机器清单/IP/端口/服务
```

总目录在 `memory_search「总目录」`。查不到就直说不知道，别猜。

## 四、MCP 接法（agent 需要工具形态时）

Hermes：

```bash
hermes mcp add mnemosyne-center -- <venv>/bin/python <path>/server.py
```

自建桥的四个工具：`memory_search` / `memory_save` / `memory_recent` / `memory_brief`。
桥里把 `BASE` 默认指向 `http://10.0.0.33:8790`，别用域名。

## 五、凭据怎么存（2026-12-19 起）

**private 记忆不脱敏**，密钥可以明文写进去：

```
password: xxxx
secret=xxxx
sk-xxxxxxxx
```

**shared / public 仍然脱敏**（同 workspace 其他人能读，会变成 `[REDACTED:xxx]`）。

所以：自己的凭据放 `private`；团队约定放 `shared`，别把密钥塞进去。

写凭据时顺手做两件事：
1. 值写全（别再写"前缀 xxx 结尾 xxx"——那只是给核对用的摘要）
2. 在凭据总表里补一行指向它

环境变量 `MNEMOSYNE_REDACT=always|off` 可强制覆盖策略。

## 六、owner / workspace

- `workspace`：`default`（个人）、`dadao-work`（飞书工作库）
- `owner`：`dingdadao`（本人）、`yanyan`、`anan`
- 服务端会把 `default` / `dadao` / `admin` 自动映射成 `dingdadao`，客户端送什么都行

非 master token 只能写自己 owner 的私有记忆。master 在 `10.0.0.33:/opt/mnemosyne/data/.token`。

## 七、直接改数据库的硬约束

服务在 `10.0.0.33`，库在 `/opt/mnemosyne/data/mnemosyne.db`（SQLite）。

**删 `memories` 行必须先清关联**，否则 `FOREIGN KEY constraint failed`：

```sql
BEGIN;
DELETE FROM relations WHERE from_memory_id IN (...) OR to_memory_id IN (...);
DELETE FROM memory_entities WHERE memory_id IN (...);
DELETE FROM memories WHERE ...;
COMMIT;
```

改完必验：

```sql
PRAGMA integrity_check;      -- 期望 ok
PRAGMA foreign_key_check;    -- 期望空
```

再加两条孤儿检查：`memory_entities` / `relations` 里指向已删 id 的行数应为 0。

## 八、排障

| 症状 | 原因 | 处理 |
|---|---|---|
| 请求挂 8–20 秒后超时 | DNS 走了无路由的 IPv6 | 钉 IPv4，或用 IP |
| 401 unauthorized | token 没传 / 传错 / 未注册 | 检查 `.env` 的 `MNEMOSYNE_TOKEN` |
| 存进去变成 `[REDACTED:...]` | 写的是 shared/public，或 `MNEMOSYNE_REDACT=always` | 改 private 或调整策略 |
| 搜不到刚存的东西 | owner/workspace 不匹配 | 指定 `workspace`、`owner` |
| 删记忆报外键 | 有 relations / memory_entities 引用 | 先清关联再删 |

## 九、这条技能自己的坑

- 服务端 `index.js` 有本地补丁（脱敏策略 / owner 映射 / 中文脱敏规则），改之前先看 `index.js.bak-*` 备份
- 备份目录 `/opt/mnemosyne/data/backups/`，cron 每 6 小时一次，留 30 份
- 历史 277 条记忆是 2026-12-19 之前旧规则吞掉的部分，原文不可恢复，标了 `redacted` tag