#!/usr/bin/env bash
# smoke_native.sh — 原生部署冒烟测试
#
# 用法: smoke_native.sh [--json]
#
# 退出码:任一检查失败 → 1;仅有 warn → 0

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

JSON_ONLY=0
if [ "${1:-}" = "--json" ]; then
    JSON_ONLY=1
fi

HTTP_PORT="$(env_get NGINX_HTTP_PORT)"
HTTP_PORT="${HTTP_PORT:-${NGINX_HTTP_PORT:-80}}"
BACKEND_PORT="${BACKEND_PORT:-8000}"

SMOKE_IDS=()
SMOKE_NAMES=()
SMOKE_STATES=()
SMOKE_MESSAGES=()
SMOKE_TOTAL=0
SMOKE_PASSED=0
SMOKE_WARNED=0
SMOKE_FAILED=0

record() {
    SMOKE_IDS+=("$1")
    SMOKE_NAMES+=("$2")
    SMOKE_STATES+=("$3")
    SMOKE_MESSAGES+=("$4")
    SMOKE_TOTAL=$((SMOKE_TOTAL + 1))
    case "$3" in
        pass) SMOKE_PASSED=$((SMOKE_PASSED + 1)) ;;
        warn) SMOKE_WARNED=$((SMOKE_WARNED + 1)) ;;
        fail) SMOKE_FAILED=$((SMOKE_FAILED + 1)) ;;
    esac
}

_json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '
}

http_code() {
    # curl 连不上时自己就会输出 000 再返回非 0,不能用 `|| printf` 兜底
    local code
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$1" 2>/dev/null)" || code=""
    if [ -z "$code" ]; then
        printf '000'
    else
        printf '%s' "$code"
    fi
}

http_body() {
    curl -s --max-time 10 "$1" 2>/dev/null || printf ''
}

compose_cmd() {
    docker compose \
        -f "$OMNIDESK_ROOT/compose/docker-compose.middleware.yml" \
        --env-file "$OMNIDESK_ROOT/compose/.env.production" "$@"
}

# ─── S01 current 软链 ────────────────────────────────────
cur_link="$(omnidesk_path current)"
if [ -L "$cur_link" ] && [ -d "$cur_link" ]; then
    record S01 "current 软链" pass "$(readlink -f "$cur_link")"
else
    record S01 "current 软链" fail "current 软链不存在或悬空: $cur_link"
fi

# ─── S02 后端 HTTP ───────────────────────────────────────
code="$(http_code "http://127.0.0.1:${BACKEND_PORT}/admin/login/")"
if [ "$code" = "200" ]; then
    record S02 "后端 HTTP" pass "admin/login 返回 200"
else
    record S02 "后端 HTTP" fail "admin/login 返回 ${code}(期望 200)"
fi

# ─── S03 前端首页 ────────────────────────────────────────
body="$(http_body "http://127.0.0.1:${HTTP_PORT}/")"
case "$body" in
    *'<div id="root"'*) record S03 "前端首页" pass "首页返回 React 挂载点" ;;
    *) record S03 "前端首页" fail "首页未返回 <div id=\"root\">(nginx root 或 build 目录不对)" ;;
esac

# ─── S04 静态文件 ────────────────────────────────────────
code="$(http_code "http://127.0.0.1:${HTTP_PORT}/django-static/admin/css/base.css")"
if [ "$code" = "200" ]; then
    record S04 "静态文件" pass "admin base.css 返回 200"
else
    record S04 "静态文件" fail "admin base.css 返回 ${code}(期望 200,检查 collectstatic)"
fi

# ─── S05 API 路由 ────────────────────────────────────────
code="$(http_code "http://127.0.0.1:${HTTP_PORT}/api/system/version/")"
case "$code" in
    200|401) record S05 "API 路由" pass "/api/system/version/ 返回 ${code}" ;;
    404)     record S05 "API 路由" fail "返回 404(nginx /api/ 反代或后端路由异常)" ;;
    *)       record S05 "API 路由" fail "返回 ${code}" ;;
esac

# ─── S06 三个服务 ────────────────────────────────────────
svc_fail=""
for s in omnidesk-backend omnidesk-worker omnidesk-beat; do
    if ! systemctl is-active --quiet "$s" 2>/dev/null; then
        svc_fail="$svc_fail $s"
    fi
done
if [ -z "$svc_fail" ]; then
    record S06 "三个服务" pass "backend / worker / beat 均 active"
else
    record S06 "三个服务" fail "未运行:$svc_fail"
fi

# ─── S07 Postgres ────────────────────────────────────────
if compose_cmd exec -T db pg_isready >/dev/null 2>&1; then
    record S07 "Postgres" pass "pg_isready 通过"
else
    record S07 "Postgres" fail "pg_isready 失败"
fi

# ─── S08 Redis ───────────────────────────────────────────
if compose_cmd exec -T redis redis-cli ping 2>/dev/null | grep -q PONG; then
    record S08 "Redis" pass "PONG"
else
    record S08 "Redis" fail "redis-cli ping 未返回 PONG"
fi

# ─── 输出 ─────────────────────────────────────────────────
smoke_json() {
    local i
    printf '{\n'
    printf '  "checked_at": "%s",\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    printf '  "omnidesk_root": "%s",\n' "$(_json_escape "$(omnidesk_path root)")"
    printf '  "summary": {"total": %d, "passed": %d, "warned": %d, "failed": %d},\n' \
        "$SMOKE_TOTAL" "$SMOKE_PASSED" "$SMOKE_WARNED" "$SMOKE_FAILED"
    printf '  "checks": [\n'
    for i in $(seq 0 $((SMOKE_TOTAL - 1))); do
        printf '    {"id": "%s", "name": "%s", "state": "%s", "message": "%s"}' \
            "$(_json_escape "${SMOKE_IDS[$i]}")" "$(_json_escape "${SMOKE_NAMES[$i]}")" \
            "${SMOKE_STATES[$i]}" "$(_json_escape "${SMOKE_MESSAGES[$i]}")"
        if [ "$i" -lt $((SMOKE_TOTAL - 1)) ]; then printf ',\n'; else printf '\n'; fi
    done
    printf '  ]\n}\n'
}

if [ "$JSON_ONLY" -eq 1 ]; then
    smoke_json
else
    echo "=========================================="
    echo "  OmniDesk 原生部署冒烟测试"
    echo "  检查时间: $(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    echo "=========================================="
    i=0
    while [ "$i" -lt "$SMOKE_TOTAL" ]; do
        case "${SMOKE_STATES[$i]}" in
            pass) label="PASS" ;;
            warn) label="WARN" ;;
            *)    label="FAIL" ;;
        esac
        printf '  [%-4s] %s %s\n' "$label" "${SMOKE_IDS[$i]}" "${SMOKE_NAMES[$i]}"
        printf '         %s\n' "${SMOKE_MESSAGES[$i]}"
        i=$((i + 1))
    done
    echo "=========================================="
    printf '  汇总: %d 项 — 通过 %d / 警告 %d / 失败 %d\n' \
        "$SMOKE_TOTAL" "$SMOKE_PASSED" "$SMOKE_WARNED" "$SMOKE_FAILED"
    echo "=========================================="
fi

[ "$SMOKE_FAILED" -eq 0 ] || exit 1
exit 0
