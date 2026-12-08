#!/usr/bin/env bash
# cdt-agent.sh —— 把本机当月出口流量上报给 CDT 面板
#
# 通常不用手工跑，装 install-cdt-agent.sh 时会配好 cron（每分钟一次）。
#
# 面板地址可以用域名，也可以直接用 IP:端口（http://1.2.3.4:8282）；
# 没有证书时加 CDT_INSECURE=1，上报会带 curl -k（token 会明文过网）。
# 想手动试一次：. /etc/default/cdt-agent; cdt-agent.sh
set -euo pipefail

ENV_FILE=/etc/default/cdt-agent
TARGET=/usr/local/bin/cdt-agent.sh

# ── 一、带参数跑 = 安装模式 ────────────────────────────────────────────
#   curl -fsSL https://<面板>/agent.sh | \
#     CDT_TRAFFIC_TOKEN=... CDT_INSTANCE_ID=... CDT_REPORTER_URL=https://<面板> bash
# 装完接着就报一次；之后 cron 每分钟跑 /usr/local/bin/cdt-agent.sh（不带参数，只上报）。
if [ -n "${CDT_TRAFFIC_TOKEN:-}" ] && [ -n "${CDT_INSTANCE_ID:-}" ]; then
    [ "$(id -u)" = "0" ] || { echo "请用 root 跑（sudo -i 或 root 下执行）" >&2; exit 1; }
    REPORTER="${CDT_REPORTER_URL:?必须给 CDT_REPORTER_URL（面板地址）}"
    # 正文一律从 GitHub 取，面板只负责收数。换分支/改仓库用 CDR_AGENT_RAW 覆盖。
    RAW_URL="${CDT_AGENT_RAW:-https://raw.githubusercontent.com/nluva/cdt-management/main/scripts/cdt-agent.sh}"

    echo "==> 保存 agent 到 $TARGET（源：$RAW_URL）"
    curl -fsSL "$RAW_URL" -o "$TARGET" || {
        echo "取 agent 本体失败：$RAW_URL" >&2
        exit 1
    }
    chmod +x "$TARGET"
    # 存下来的这份以后由 cron 直接跑，不再联网取

    if ! command -v vnstat >/dev/null 2>&1; then
        echo "==> 安装 vnstat"
        if command -v apt-get >/dev/null 2>&1; then
            DEBIAN_FRONTEND=noninteractive apt-get update -qq >/dev/null 2>&1 || true
            DEBIAN_FRONTEND=noninteractive apt-get install -y -qq vnstat python3-minimal >/dev/null 2>&1 || true
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y -q vnstat python3 >/dev/null 2>&1 || true
        elif command -v yum >/dev/null 2>&1; then
            yum install -y -q vnstat python3 >/dev/null 2>&1 || true
        fi
    fi
    command -v vnstat >/dev/null 2>&1 || { echo "vnstat 装不上，先手动装：apt install vnstat" >&2; exit 1; }
    systemctl enable --now vnstat >/dev/null 2>&1 || true

    echo "==> 写配置 $ENV_FILE"
    umask 077
    cat >"$ENV_FILE" <<EOF
CDT_REPORTER_URL=$REPORTER
CDT_TRAFFIC_TOKEN=$CDT_TRAFFIC_TOKEN
CDT_INSTANCE_ID=$CDT_INSTANCE_ID
CDT_INSECURE=${CDT_INSECURE:-0}
EOF
    chmod 600 "$ENV_FILE"

    # 定时器：优先 crontab；机器上没有 cron（精简镜像常见）就装一个，
    # 装不上就退回 systemd timer —— 两条路都不通才算失败。
    LINE='* * * * * . /etc/default/cdt-agent; /usr/local/bin/cdt-agent.sh >/dev/null 2>&1'
    echo "==> 配置每分钟上报"
    installed=""
    if ! command -v crontab >/dev/null 2>&1; then
        echo "    - 没有 crontab，先试着装 cron"
        if command -v apt-get >/dev/null 2>&1; then
            DEBIAN_FRONTEND=noninteractive apt-get install -y -qq cron >/dev/null 2>&1 || true
        elif command -v dnf >/dev/null 2>&1; then
            dnf install -y -q cronie >/dev/null 2>&1 || true
        elif command -v apk >/dev/null 2>&1; then
            apk add --no-cache dcron >/dev/null 2>&1 || true
        fi
    fi
    if command -v crontab >/dev/null 2>&1; then
        { crontab -l 2>/dev/null | grep -v 'cdt-agent.sh' || true; echo "$LINE"; } | crontab - \
            && installed="cron"
        if ! pgrep -x cron >/dev/null 2>&1 && ! pgrep -x crond >/dev/null 2>&1; then
            systemctl enable --now cron >/dev/null 2>&1 || systemctl enable --now crond >/dev/null 2>&1 || true
        fi
    fi

    if [ -z "$installed" ]; then
        if command -v systemctl >/dev/null 2>&1; then
            echo "    - 没有 cron，改用 systemd timer"
            cat >/etc/systemd/system/cdt-agent.service <<'UNIT'
[Unit]
Description=CDT 本机流量上报

[Service]
Type=oneshot
EnvironmentFile=/etc/default/cdt-agent
ExecStart=/usr/local/bin/cdt-agent.sh
UNIT
            cat >/etc/systemd/system/cdt-agent.timer <<'UNIT'
[Unit]
Description=每分钟上报一次本机流量

[Timer]
OnBootSec=60
OnUnitActiveSec=60
AccuracySec=5

[Install]
WantedBy=timers.target
UNIT
            systemctl daemon-reload >/dev/null 2>&1 || true
            systemctl enable --now cdt-agent.timer >/dev/null 2>&1 && installed="systemd-timer"
        fi
    fi

    [ -n "$installed" ] || { echo "定时器装不上（既没有 cron，也没有 systemd）。请手动把这条加进定时任务：$LINE" >&2; exit 1; }
    echo "    - 已用：$installed"
    echo "==> 安装完成，下面立刻上报一次"
fi

# 允许把配置放在 /etc/default/cdt-agent 里
if [ -r /etc/default/cdt-agent ]; then
    # shellcheck disable=SC1091
    . /etc/default/cdt-agent
fi

REPORTER_URL="${CDT_REPORTER_URL:-}"
[ -n "$REPORTER_URL" ] || { echo "缺少 CDT_REPORTER_URL（面板地址，如 https://panel.example.com 或 http://1.2.3.4:8282）" >&2; exit 1; }
REPORTER_URL="${REPORTER_URL%/}"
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

# 面板没有证书（比如直接用 IP 访问、或自签）时可以 CDT_INSECURE=1 关掉校验；
# 代价是 token 明文过网，只在信任的内网里这么用。
CURL_TLS=""
[ "${CDT_INSECURE:-0}" = "1" ] && CURL_TLS="-k"

# 面板用 http 打开、又被 301 到 https 时，直接 POST 会被跳转吞掉（curl 默认不跟随，
# 跟随也会把 POST 降级成 GET）。先探一次最终地址，之后按最终地址发。
PROBE=$(curl -sS $CURL_TLS -m 10 -o /dev/null -w '%{url_effective}' -L \
    "$REPORTER_URL/api/v1/system/init-status" 2>/dev/null || true)
case "$PROBE" in
    http*//*)
        REPORTER_URL="${PROBE%/api/v1/system/init-status}"
        ;;
esac

post_once() {
    curl -fsS $CURL_TLS -m 10 -X POST "$REPORTER_URL/api/v1/local-traffic" \
        -H "X-Traffic-Token: $TOKEN" \
        -H "Content-Type: application/json" \
        -d "{\"instance_id\":\"$INSTANCE_ID\",\"month\":\"$month\",\"rx\":$RX,\"tx\":$TX,\"bytes\":$bytes}" >/dev/null
}

# 三种地址都要能连：https 域名、http 域名（会被 301 到 https，上面已处理）、IP + 自签。
# 遇到证书问题（curl 退出码 60）就自动退回 -k 再试一次，不必让用户自己去加 CDT_INSECURE。
if ! post_once; then
    rc=$?
    if [ "$rc" = "60" ] && [ -z "$CURL_TLS" ]; then
        echo "证书校验失败，改用 -k 重试：$REPORTER_URL" >&2
        CURL_TLS="-k"
        post_once || { echo "上报失败：$REPORTER_URL（检查面板地址与 token）" >&2; exit 1; }
    else
        echo "上报失败：$REPORTER_URL（检查面板地址、token、CDT_INSECURE）" >&2
        exit 1
    fi
fi
