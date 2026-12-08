#!/usr/bin/env bash
# install-cdt-agent.sh —— 在需要「本地统计流量」的那台 VPS 上装上报 agent
#
#   CDT_TRAFFIC_TOKEN=xxxxx CDT_INSTANCE_ID=i-xxxxx bash install-cdt-agent.sh
#
# 可选环境变量：
#   CDT_REPORTER_URL   面板地址（必填，如 https://panel.example.com）
#   CDT_IFACE          指定网卡（默认自动取第一块非 lo）
#
# 做完三件事：装 vnstat、写 /usr/local/bin/cdt-agent.sh、配 cron 每分钟上报一次。
set -euo pipefail

REPORTER_URL="${CDT_REPORTER_URL:-}"
[ -n "$REPORTER_URL" ] || { echo "缺少 CDT_REPORTER_URL（面板地址）" >&2; exit 1; }
# agent 正文优先从面板自己取（面板有 /agent.sh），也可用 CDT_BASE 指到别处
BASE="${CDT_BASE:-$REPORTER_URL}"
TOKEN="${CDT_TRAFFIC_TOKEN:-}"
INSTANCE_ID="${CDT_INSTANCE_ID:-}"
IFACE="${CDT_IFACE:-}"

if [ -z "$TOKEN" ] || [ -z "$INSTANCE_ID" ]; then
    cat >&2 <<'EOF'
用法：
  CDT_TRAFFIC_TOKEN=<面板给的 token> CDT_INSTANCE_ID=<阿里云实例 ID> bash install-cdt-agent.sh

可选：
  CDT_REPORTER_URL=https://panel.example.com
  CDT_IFACE=eth0
EOF
    exit 1
fi

say() { printf '\033[32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[33m[!]\033[0m %s\n' "$*"; }

if [ "$(id -u)" != "0" ]; then
    echo "请用 root 跑（要装包、写 /usr/local/bin 和 crontab）" >&2
    exit 1
fi

# 0. python3（agent 用它解析 vnstat 的 JSON；精简系统里常常没有）
if ! command -v python3 >/dev/null 2>&1; then
    say "安装 python3"
    (apt-get update -qq && apt-get install -y -qq python3-minimal) >/dev/null 2>&1 \
        || { echo "python3 装不上，agent 没法解析 vnstat 输出" >&2; exit 1; }
fi

# 1. vnstat
if ! command -v vnstat >/dev/null 2>&1; then
    say "安装 vnstat"
    (apt-get update -qq && apt-get install -y -qq vnstat) >/dev/null 2>&1 \
        || { echo "vnstat 装不上，请手动 apt install vnstat" >&2; exit 1; }
fi
systemctl enable --now vnstat >/dev/null 2>&1 || true

# vnstat 刚装好时数据库还没建，等它出第一次统计
for _ in $(seq 1 10); do
    vnstat --json m >/dev/null 2>&1 && break
    sleep 2
done

# 2. agent 本体
say "下载 cdt-agent.sh"
curl -fsSL "$BASE/agent.sh" -o /usr/local/bin/cdt-agent.sh
chmod +x /usr/local/bin/cdt-agent.sh

# 3. 配置
say "写配置 /etc/default/cdt-agent"
cat > /etc/default/cdt-agent <<EOF
CDT_REPORTER_URL=$REPORTER_URL
CDT_TRAFFIC_TOKEN=$TOKEN
CDT_INSTANCE_ID=$INSTANCE_ID
EOF
[ -n "$IFACE" ] && echo "CDT_IFACE=$IFACE" >> /etc/default/cdt-agent
chmod 600 /etc/default/cdt-agent

# 4. cron
say "配置 cron（每分钟一次）"
LINE='* * * * * . /etc/default/cdt-agent; /usr/local/bin/cdt-agent.sh >/dev/null 2>&1'
# grep -v 在「没有旧行」时会返回 1，set -e 下会让整条管道提前退出，
# 所以这里必须 || true，否则新行根本写不进去（第一次装就是踩这个坑）
{ crontab -l 2>/dev/null | grep -v 'cdt-agent.sh' || true; echo "$LINE"; } | crontab -

# 5. 立刻跑一次验证
say "立刻上报一次验证"
if . /etc/default/cdt-agent && /usr/local/bin/cdt-agent.sh; then
    say "上报成功。本机当月（$(date +%Y-%m)）已上报，稍后到面板看这台机器的流量。"
    echo
    echo "查看状态：  grep cdt /var/log/syslog | tail   （或 journalctl -t CRON -n 20）"
    echo "手动跑一次： . /etc/default/cdt-agent; /usr/local/bin/cdt-agent.sh && echo ok"
else
    warn "上报失败。检查：① 面板地址对不对 ② token 有没有输错 ③ 本机能不能访问 $REPORTER_URL"
    exit 1
fi
