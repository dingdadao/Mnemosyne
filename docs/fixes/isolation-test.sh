#!/bin/bash
# Mnemosyne 多租户隔离回归测试（22 条断言）
#
# 用法:
#   BASE=https://mnemosyne.example.com MASTER_TOKEN=xxx bash docs/fixes/isolation-test.sh
#   BASE=http://127.0.0.1:8790 MASTER_TOKEN=$(cat ~/.mnemosyne/.token) bash docs/fixes/isolation-test.sh
#
# 前置: MASTER_TOKEN 必须是 master token（用于造 fixture 与签发临时 owner token）。
# 副作用: 会写入 workspace=${WORKSPACE:-audit-probe} 的若干测试条目，并铸造一个 yanyan token；
#         跑完可执行 `DELETE FROM owner_tokens WHERE owner='yanyan-audit'` 清理。
# 输出: PASS/FAIL 逐条，末尾汇总。判定标准 = 修复后应 22/22；修复前的基线是 5/22。

set -u
B="${BASE:-http://127.0.0.1:8790}"
W="${WORKSPACE:-audit-probe}"
M="Authorization: Bearer ${MASTER_TOKEN:?need MASTER_TOKEN}"
pass=0; fail=0

ck() { if [ "$2" = "$3" ]; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1  (got[$2] want[$3])"; fail=$((fail+1)); fi; }
idof() { sed -n 's/.*"id": "\([^"]*\)".*/\1/p' | head -1; }
save() { curl -s -X POST "$B/memory/save" -H "$1" -H 'Content-Type: application/json' -d "$2"; }

# --- fixture: dingdadao 的一条 private + 一条 shared ---
A=$(save "$M" "{\"workspace\":\"$W\",\"owner\":\"dingdadao\",\"visibility\":\"private\",\"force\":true,\"content\":\"fixture alpha private credential\"}" | idof)
C=$(save "$M" "{\"workspace\":\"$W\",\"owner\":\"dingdadao\",\"visibility\":\"shared\",\"force\":true,\"content\":\"fixture beta shared note\"}" | idof)
YT=$(curl -s -X POST "$B/admin/token/create" -H "$M" -H 'Content-Type: application/json' \
      -d '{"owner":"yanyan-audit","can_write_shared":true}' | sed -n 's/.*"token": "\([^"]*\)".*/\1/p')
Y="Authorization: Bearer $YT"

# 1-4 读取面
n=$(curl -s "$B/memory/recent?workspace=$W&limit=50" -H "$Y" | grep -c '"content":.*fixture alpha')
ck "recent 隐藏他人 private" "$n" "0"
n=$(curl -s -X POST "$B/memory/search" -H "$Y" -H 'Content-Type: application/json' -d "{\"workspace\":\"$W\",\"query\":\"fixture\",\"limit\":20}" | grep -c '"content":.*fixture alpha')
ck "search 无 owner 参数时隐藏他人 private" "$n" "0"
n=$(curl -s -X POST "$B/memory/search" -H "$Y" -H 'Content-Type: application/json' -d "{\"workspace\":\"$W\",\"query\":\"fixture\",\"limit\":20}" | grep -c '"content":.*fixture beta')
ck "search 可见他人 shared" "$n" "1"
n=$(curl -s -X POST "$B/memory/search" -H "$Y" -H 'Content-Type: application/json' -d "{\"workspace\":\"$W\",\"query\":\"fixture\",\"limit\":20,\"include\":[\"all\"]}" | grep -c '"content":.*fixture alpha')
ck "include:all 不能绕过" "$n" "0"

# 5 owner 伪造
save "$Y" "{\"workspace\":\"$W\",\"owner\":\"dingdadao\",\"content\":\"spoof attempt gamma\",\"force\":true}" >/dev/null
OWN=$(curl -s -X POST "$B/memory/search" -H "$M" -H 'Content-Type: application/json' -d "{\"workspace\":\"$W\",\"query\":\"spoof attempt\",\"view_owner\":\"dingdadao\"}" | grep -o '"owner": "[^"]*"' | head -1)
ck "save 时 body.owner 被忽略（伪造者查不到该记录）" "$OWN" ""

# 6-8 按 id / 时间轴
ck "get 他人 private -> 404" "$(curl -s -o /dev/null -w '%{http_code}' "$B/memory/get?id=$A" -H "$Y")" "404"
ck "get 他人 shared -> 200" "$(curl -s -o /dev/null -w '%{http_code}' "$B/memory/get?id=$C" -H "$Y")" "200"
n=$(curl -s "$B/memory/timeline?workspace=$W&limit=100" -H "$Y" | grep -c '"content":.*fixture alpha')
ck "timeline 隐藏他人 private" "$n" "0"

# 9-10 管理面
ck "export 非 master -> 403" "$(curl -s -o /dev/null -w '%{http_code}' "$B/export" -H "$Y")" "403"
ck "audit 非 master -> 403" "$(curl -s -o /dev/null -w '%{http_code}' "$B/audit" -H "$Y")" "403"

# 11-19 写入面
ck "update 他人 -> 404" "$(curl -s -o /dev/null -w '%{http_code}' -X PUT "$B/memory/update" -H "$Y" -H 'Content-Type: application/json' -d "{\"id\":\"$A\",\"content\":\"pwned\"}")" "404"
ck "delete 他人 -> 404" "$(curl -s -o /dev/null -w '%{http_code}' -X DELETE "$B/memory/delete?id=$A" -H "$Y")" "404"
myid=$(save "$Y" "{\"workspace\":\"$W\",\"visibility\":\"private\",\"content\":\"visibility probe\"}" | idof)
ck "非 master 改 visibility -> 403" "$(curl -s -o /dev/null -w '%{http_code}' -X PUT "$B/memory/update" -H "$Y" -H 'Content-Type: application/json' -d "{\"id\":\"$myid\",\"visibility\":\"shared\"}")" "403"
v=$(curl -s -X PUT "$B/memory/update" -H "$M" -H 'Content-Type: application/json' -d "{\"id\":\"$C\",\"visibility\":\"private\"}" | grep -o '"visibility": "[^"]*"')
ck "master 改 visibility 生效" "$v" '"visibility": "private"'
ck "token 铸造 非 master -> 403" "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/admin/token/create" -H "$Y" -H 'Content-Type: application/json' -d '{"owner":"x","can_write_shared":true}')" "403"
ck "migrate-owner 非 master -> 403" "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/memory/migrate-owner" -H "$Y" -H 'Content-Type: application/json' -d '{"from_owner":"dingdadao","to_owner":"yanyan-audit"}')" "403"
ck "dream 非 master -> 403" "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/memory/dream" -H "$Y" -H 'Content-Type: application/json' -d "{\"workspace\":\"$W\"}")" "403"
sid=$(save "$Y" "{\"workspace\":\"$W\",\"visibility\":\"private\",\"content\":\"own note delta\"}" | idof)
n=$(curl -s "$B/memory/get?id=$sid" -H "$Y" | grep -c '"content":.*own note delta')
ck "owner token 自有读写正常" "$n" "1"
curl -s -X DELETE "$B/memory/delete" -H "$Y" -H 'Content-Type: application/json' -d "{\"id\":\"$sid\"}" >/dev/null
ck "delete body 传 id 真删" "$(curl -s -o /dev/null -w '%{http_code}' "$B/memory/get?id=$sid" -H "$Y")" "404"

# 20-22 关联删除 / summarize / master 收窄
r1=$(save "$M" "{\"workspace\":\"$W\",\"owner\":\"dingdadao\",\"content\":\"rel fixture one\",\"force\":true}" | idof)
r2=$(save "$M" "{\"workspace\":\"$W\",\"owner\":\"dingdadao\",\"content\":\"rel fixture two\",\"force\":true}" | idof)
curl -s -X POST "$B/memory/relate" -H "$M" -H 'Content-Type: application/json' -d "{\"from_id\":\"$r1\",\"to_id\":\"$r2\",\"relation_type\":\"support\"}" >/dev/null
st=$(curl -s -X DELETE "$B/memory/delete?id=$r1" -H "$M" | grep -o '"status": "[^"]*"')
ck "带 relation 删除成功" "$st" '"status": "deleted"'
ck "summarize 不再 500" "$(curl -s -o /dev/null -w '%{http_code}' -X POST "$B/memory/summarize" -H "$M" -H 'Content-Type: application/json' -d "{\"id\":\"$r2\"}")" "200"
n=$(curl -s -X POST "$B/memory/search" -H "$M" -H 'Content-Type: application/json' -d "{\"workspace\":\"$W\",\"query\":\"fixture\",\"view_owner\":\"yanyan-audit\"}" | grep -c '"content":.*fixture alpha')
ck "master view_owner 收窄" "$n" "0"

echo; echo "==== pass=$pass fail=$fail ===="
[ "$fail" -eq 0 ]
