#!/usr/bin/env bash
# status.sh — 查看当前部署状态
#
# 用法: status.sh [--json]

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
# shellcheck source=upgrade_state.sh
source "$SCRIPT_DIR/upgrade_state.sh"

JSON_ONLY=0
if [ "${1:-}" = "--json" ]; then
    JSON_ONLY=1
fi

_json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

CUR="$(current_version)"
UP_STATE="$(upgrade_state_read)"
HTTP_PORT="$(env_get NGINX_HTTP_PORT)"
HTTP_PORT="${HTTP_PORT:-80}"

svc_state() {
    # systemctl is-active 自己会打印 "inactive"/"failed" 并返回非 0,
    # 不能用 `|| printf` 兜底 —— 会打印两次。
    local st
    st="$(systemctl is-active "$1" 2>/dev/null)" || st=""
    if [ -z "$st" ]; then
        printf 'inactive'
    else
        printf '%s' "$st"
    fi
}

BACKEND_ST="$(svc_state omnidesk-backend)"
WORKER_ST="$(svc_state omnidesk-worker)"
BEAT_ST="$(svc_state omnidesk-beat)"

HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
    "http://127.0.0.1:${HTTP_PORT}/" 2>/dev/null)" || HTTP_CODE=""
if [ -z "$HTTP_CODE" ]; then
    HTTP_CODE="000"
fi

if [ "$JSON_ONLY" -eq 1 ]; then
    cat <<EOF
{
  "current_version": "$(_json_escape "$CUR")",
  "omnidesk_root": "$(_json_escape "$(omnidesk_path root)")",
  "upgrade_state": "$(_json_escape "$UP_STATE")",
  "services": {
    "omnidesk-backend": "$(_json_escape "$BACKEND_ST")",
    "omnidesk-worker": "$(_json_escape "$WORKER_ST")",
    "omnidesk-beat": "$(_json_escape "$BEAT_ST")"
  },
  "http_code": "$(_json_escape "$HTTP_CODE")"
}
EOF
    exit 0
fi

echo "OmniDesk 原生部署状态"
echo "=========================================="
printf '  安装根目录 : %s\n' "$(omnidesk_path root)"
printf '  当前版本   : %s\n' "${CUR:-<未安装>}"
printf '  升级状态   : %s\n' "$UP_STATE"
printf '  HTTP 状态  : %s (127.0.0.1:%s)\n' "$HTTP_CODE" "$HTTP_PORT"
echo "------------------------------------------"
printf '  %-22s %s\n' "omnidesk-backend" "$BACKEND_ST"
printf '  %-22s %s\n' "omnidesk-worker" "$WORKER_ST"
printf '  %-22s %s\n' "omnidesk-beat" "$BEAT_ST"
echo "=========================================="
