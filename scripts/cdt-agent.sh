#!/usr/bin/env bash
# cdt-agent.sh —— 把本机当月出口流量上报给 CDT 面板
#
# 通常不用手工跑，装 install-cdt-agent.sh 时会配好 cron（每分钟一次）。
# 想手动试一次：. /etc/default/cdt-agent; cdt-agent.sh
set -euo pipefail

# 允许把配置放在 /etc/default/cdt-agent 里
if [ -r /etc/default/cdt-agent ]; then
    # shellcheck disable=SC1091
    . /etc/default/cdt-agent
fi

REPORTER_URL="${CDT_REPORTER_URL:-https://cdt.nluva.com}"
TOKEN="${CDT_TRAFFIC_TOKEN:-}"
INSTANCE_ID="${CDT_INSTANCE_ID:-}"
IFACE="${CDT_IFACE:-}"

[ -n "$TOKEN" ] || { echo "缺少 CDT_TRAFFIC_TOKEN" >&2; exit 1; }
[ -n "$INSTANCE_ID" ] || { echo "缺少 CDT_INSTANCE_ID" >&2; exit 1; }

month=$(date +%Y-%m)
bytes=0

if command -v vnstat >/dev/null 2>&1; then
    if [ -z "$IFACE" ]; then
        IFACE=$(vnstat --iflist 2>/dev/null | sed 's/^Available interfaces: //' | awk '{print $1}')
    fi
    # 上报上下行两个数，计费口径交给面板按服务器配置算（max / sum）
    pair=$(vnstat --json m -i "$IFACE" 2>/dev/null | python3 -c '
import json, sys
d = json.load(sys.stdin)
t = d["interfaces"][0]["traffic"]
months = t.get("months") or t.get("month") or []
if not months:
    print("0 0")
    raise SystemExit
m = months[-1]
print(int(m.get("rx", 0)), int(m.get("tx", 0)))
' 2>/dev/null || echo "0 0")
    RX=$(echo "$pair" | awk '{print $1+0}')
    TX=$(echo "$pair" | awk '{print $2+0}')
else
    # 兜底：/proc/net/dev 自开机累计（重启归零，只能应急）
    if [ -z "$IFACE" ]; then
        IFACE=$(awk -F: 'NR > 2 && $1 !~ /lo/ {gsub(/ /, "", $1); print $1; exit}' /proc/net/dev)
    fi
    read -r RX TX <<<"$(awk -v ifc="$IFACE" '
        $0 ~ ifc":" {
            gsub(/^[ \t]+|[ \t]+$/, "", $0)
            split($0, a, ifc":")
            split(a[2], f, " ")
            print (f[9]+0), (f[17]+0)
        }' /proc/net/dev)"
fi

RX=${RX:-0}
TX=${TX:-0}
bytes=$(( RX > TX ? RX : TX ))

curl -fsS -m 10 -X POST "$REPORTER_URL/api/v1/local-traffic" \
    -H "X-Traffic-Token: $TOKEN" \
    -H "Content-Type: application/json" \
    -d "{\"instance_id\":\"$INSTANCE_ID\",\"month\":\"$month\",\"rx\":$RX,\"tx\":$TX,\"bytes\":$bytes}" >/dev/null
