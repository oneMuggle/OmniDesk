#!/usr/bin/env bash
# render_env.sh — 从单一模板渲染两份 env 文件
#
#   systemd 扁平 env : 值全部展开,供 systemd EnvironmentFile 使用
#                       (systemd 的 EnvironmentFile 不支持 ${} 展开)
#   compose 格式 env : 保留 ${} 引用,供 docker compose 插值使用
#
# 用法:
#   render_env.sh --template <模板> --systemd-out <路径> --compose-out <路径>

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TEMPLATE=""
SYSTEMD_OUT=""
COMPOSE_OUT=""

usage() {
    cat <<'USAGE'
用法: render_env.sh --template <模板> --systemd-out <路径> --compose-out <路径>

  --template     env 模板文件(默认: <脚本目录>/../env/native.env.template)
  --systemd-out  systemd 扁平 env 输出路径
  --compose-out  compose 格式 env 输出路径
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --template)    TEMPLATE="$2"; shift 2 ;;
        --systemd-out) SYSTEMD_OUT="$2"; shift 2 ;;
        --compose-out) COMPOSE_OUT="$2"; shift 2 ;;
        -h|--help)     usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

[ -n "$TEMPLATE" ] || TEMPLATE="$SCRIPT_DIR/../env/native.env.template"
[ -n "$SYSTEMD_OUT" ] || { echo "[ERROR] 缺少 --systemd-out" >&2; exit 1; }
[ -n "$COMPOSE_OUT" ] || { echo "[ERROR] 缺少 --compose-out" >&2; exit 1; }
[ -f "$TEMPLATE" ] || { echo "[ERROR] 模板不存在: $TEMPLATE" >&2; exit 1; }

# compose 侧需要的变量白名单:只有这些进入 compose env,避免泄漏 SECRET_KEY 等
COMPOSE_WHITELIST_KEYS="CHANNEL COMPOSE_PROJECT_NAME POSTGRES_DB POSTGRES_USER POSTGRES_PASSWORD DB_PORT REDIS_PASSWORD REDIS_PORT RAGFLOW_MYSQL_PASSWORD RAGFLOW_PORT OMNIDESK_POSTGRES_VOLUME OMNIDESK_REDIS_VOLUME"

WHITELIST_FILE="$(mktemp)"
trap 'rm -f "$WHITELIST_FILE"' EXIT
for k in $COMPOSE_WHITELIST_KEYS; do
    echo "$k"
done > "$WHITELIST_FILE"

# render <expand|compose> — 解析模板并输出
render() {
    awk -v mode="$1" -v wlfile="$WHITELIST_FILE" '
    BEGIN {
        while ((getline wl < wlfile) > 0) {
            sub(/\r$/, "", wl)
            gsub(/^[ \t]+|[ \t]+$/, "", wl)
            if (wl == "" || substr(wl, 1, 1) == "#") continue
            allow[wl] = 1
        }
        close(wlfile)
    }
    {
        line = $0
        sub(/\r$/, "", line)
        gsub(/^[ \t]+|[ \t]+$/, "", line)
        if (line == "" || substr(line, 1, 1) == "#") next
        pos = index(line, "=")
        if (pos == 0) next
        k = substr(line, 1, pos - 1)
        v = substr(line, pos + 1)
        gsub(/^[ \t]+|[ \t]+$/, "", k)
        gsub(/^[ \t]+|[ \t]+$/, "", v)
        if (k == "") next
        raw[k] = v
        if (!(k in seen)) { seen[k] = 1; order[++n] = k }
    }
    END {
        for (k in raw) expanded[k] = raw[k]
        # 迭代展开 ${VAR},最多 10 轮,直到不再变化(防止自引用死循环)
        for (iter = 0; iter < 10; iter++) {
            changed = 0
            for (i = 1; i <= n; i++) {
                k = order[i]
                nv = expanded[k]
                while (match(nv, /\$\{[A-Za-z_][A-Za-z0-9_]*\}/)) {
                    ref = substr(nv, RSTART + 2, RLENGTH - 3)
                    rep = (ref in expanded) ? expanded[ref] : ref
                    nv = substr(nv, 1, RSTART - 1) rep substr(nv, RSTART + RLENGTH)
                }
                if (nv != expanded[k]) { expanded[k] = nv; changed = 1 }
            }
            if (!changed) break
        }
        for (i = 1; i <= n; i++) {
            k = order[i]
            if (mode == "compose" && !(k in allow)) continue
            v = (mode == "compose") ? raw[k] : expanded[k]
            printf "%s=%s\n", k, v
        }
    }
    ' "$TEMPLATE"
}

mkdir -p "$(dirname "$SYSTEMD_OUT")" "$(dirname "$COMPOSE_OUT")"

# 1) systemd 扁平 env(展开值 + 派生键)
render expand > "$SYSTEMD_OUT"

OMNIDESK_ROOT_VALUE="$(awk -F= '$1 == "OMNIDESK_ROOT" { print substr($0, index($0, "=") + 1); exit }' "$SYSTEMD_OUT")"
: "${OMNIDESK_ROOT_VALUE:=/opt/omnidesk}"
{
    echo ""
    echo "# ─── 派生变量(render_env.sh 自动追加,勿手工修改) ───"
    echo "DJANGO_SETTINGS_MODULE=omni_desk_backend.settings.production"
    echo "DJANGO_ENV=production"
    echo "OMNIDESK_MEDIA_ROOT=${OMNIDESK_ROOT_VALUE}/shared/media"
    echo "PYTHONUNBUFFERED=1"
    echo "PYTHONDONTWRITEBYTECODE=1"
} >> "$SYSTEMD_OUT"

# 2) compose 格式 env(原始值,保留 ${} 引用)
render compose > "$COMPOSE_OUT"

log_info() { printf '[render_env] %s\n' "$*"; }
log_info "已生成 systemd env: $SYSTEMD_OUT"
log_info "已生成 compose env: $COMPOSE_OUT"
