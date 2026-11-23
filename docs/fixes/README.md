# docs/fixes

本目录是 2026-11-23 多租户隔离修复的交付物。背景与逐条证据见
[`../security-audit-2026-11-23.md`](../security-audit-2026-11-23.md)。

## 文件

| 文件 | 说明 |
|---|---|
| `tenant-isolation.patch` | 纯 diff，针对审计时的 `server/index.js`（md5 `027316e7…`）。**该补丁已应用到仓库**，当前 `server/index.js` 是应用后的状态（1022 行，md5 `8b0abfa8db46bbb0f84fc0d2312159de`），与生产一致 |
| `isolation-test.sh` | 22 条隔离断言，`BASE` / `MASTER_TOKEN` 参数化 |

## 补丁状态

- 已应用：`server/index.js`（v3.4）
- 已部署：生产 PVE LXC 108 `/opt/mnemosyne`，2026-11-23 18:03 CST
- 校验：`git apply -R --check docs/fixes/tenant-isolation.patch` 通过（说明文件内容与补丁一一对应）

对当前 HEAD 直接 `git apply` 会失败——代码已经是打过补丁的样子，这是正常的。要回看当时的改动，
用反向校验或 `git log -p`。

## 回归

```bash
# 克隆库或本地实例，期望 22/22
BASE=http://127.0.0.1:8790 MASTER_TOKEN=$TOKEN bash docs/fixes/isolation-test.sh
```

修复前的基线是 5/22（同一脚本、同一份 fixture 结构）。
