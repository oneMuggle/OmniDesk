#!/usr/bin/env bash
# dev.sh — 现场调试:不动 systemd,前台跑应用层
#
# 用途:部署后改完源码,先用本脚本验证,确认无误再 systemctl restart。
# 与 systemd 实例互不影响,但共用同一份代码目录与数据库。
#
# 用法:
#   bash dev.sh [--backend-only] [--worker-only] [--port <端口>] [--dry-run]

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

PORT=8000
BACKEND_ONLY=0
WORKER_ONLY=0
DRY_RUN=0

usage() {
    cat <<'USAGE'
用法: dev.sh [选项]

  --backend-only  只跑后端(gunicorn)
  --worker-only   只跑 Celery worker
  --port <端口>   后端监听端口(默认 8000)
  --dry-run       只打印将要执行的命令
  -h, --help      显示本帮助
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --backend-only) BACKEND_ONLY=1; shift ;;
        --worker-only)  WORKER_ONLY=1; shift ;;
        --port)
            if [ "$#" -lt 2 ]; then
                printf '[ERROR] --port 需要一个端口值\n' >&2
                exit 1
            fi
            PORT="$2"; shift 2 ;;
        --dry-run)      DRY_RUN=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        *) printf '[ERROR] 未知参数: %s\n' "$1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ "$BACKEND_ONLY" -eq 1 ] && [ "$WORKER_ONLY" -eq 1 ]; then
    printf '[ERROR] --backend-only 与 --worker-only 互斥\n' >&2
    exit 1
fi

case "$PORT" in
    ''|*[!0-9]*) printf '[ERROR] 非法端口: %s\n' "$PORT" >&2; exit 1 ;;
esac

BACKEND_DIR="$(omnidesk_path current)/backend"
VENV_PY="$(omnidesk_path venv)/bin/python"
ENV_FILE="$(omnidesk_path env)"
RUNTIME_DIR="$(omnidesk_path runtime)"

# 干跑:只描述将要执行的命令,不要求目标机已安装部署
if [ "$DRY_RUN" -eq 1 ]; then
    printf '[DRY-RUN] 工作目录: %s\n' "$BACKEND_DIR"
    printf '[DRY-RUN] 解释器: %s\n' "$VENV_PY"
    printf '[DRY-RUN] 环境文件: %s\n' "$ENV_FILE"
    if [ "$BACKEND_ONLY" -eq 1 ]; then
        printf '[DRY-RUN] gunicorn omni_desk_backend.wsgi:application --bind 127.0.0.1:%s --reload --timeout 120\n' \
            "$PORT"
    elif [ "$WORKER_ONLY" -eq 1 ]; then
        printf '[DRY-RUN] celery -A omni_desk_backend worker -l info --concurrency=2\n'
    else
        printf '[DRY-RUN] gunicorn omni_desk_backend.wsgi:application --bind 127.0.0.1:%s --reload --timeout 120\n' \
            "$PORT"
        printf '[DRY-RUN] celery -A omni_desk_backend worker -l info --concurrency=2\n'
        printf '[DRY-RUN] celery -A omni_desk_backend beat -l info --schedule=%s/celerybeat-schedule\n' \
            "$RUNTIME_DIR"
    fi
    exit 0
fi

[ -d "$BACKEND_DIR" ] || die "找不到后端目录: $BACKEND_DIR(先执行 install.sh)"
[ -x "$VENV_PY" ] || die "找不到虚拟环境解释器: $VENV_PY(先执行 install.sh)"

# 载入已渲染的 systemd env。
# 逐行 export 而不是 `set -a; . file`:值里的 $ 与空格不会被二次解析。
load_env_file() {
    local file="$1" line key value
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%%#*}"
        case "$line" in
            *=*) ;;
            *) continue ;;
        esac
        key="${line%%=*}"
        value="${line#*=}"
        # 去掉 key/value 两侧空白
        key="${key#"${key%%[![:space:]]*}"}"
        key="${key%"${key##*[![:space:]]}"}"
        value="${value#"${value%%[![:space:]]*}"}"
        value="${value%"${value##*[![:space:]]}"}"
        case "$key" in
            [A-Za-z_]* ) ;;
            * ) continue ;;
        esac
        export "$key=$value"
    done < "$file"
}

load_env_file "$ENV_FILE"

export DJANGO_SETTINGS_MODULE="${DJANGO_SETTINGS_MODULE:-omni_desk_backend.settings.production}"
export PYTHONUNBUFFERED=1

if systemctl is-active --quiet omnidesk-backend 2>/dev/null; then
    warn "systemd 实例正在运行,端口冲突时先 systemctl stop omnidesk-backend"
fi

run_backend() {
    cd "$BACKEND_DIR" || die "无法进入后端目录: $BACKEND_DIR"
    exec "$VENV_PY" -m gunicorn omni_desk_backend.wsgi:application \
        --bind "127.0.0.1:$PORT" --reload --timeout 120
}

run_worker() {
    cd "$BACKEND_DIR" || die "无法进入后端目录: $BACKEND_DIR"
    exec "$VENV_PY" -m celery -A omni_desk_backend worker -l info --concurrency=2
}

run_beat() {
    cd "$BACKEND_DIR" || die "无法进入后端目录: $BACKEND_DIR"
    exec "$VENV_PY" -m celery -A omni_desk_backend beat -l info \
        --schedule="$RUNTIME_DIR/celerybeat-schedule"
}

CHILD_PIDS=""
cleanup() {
    local pid
    for pid in $CHILD_PIDS; do
        kill "$pid" 2>/dev/null || true
    done
}
trap cleanup INT TERM

start_bg() {
    "$@" &
    CHILD_PIDS="$CHILD_PIDS $!"
}

if [ "$BACKEND_ONLY" -eq 1 ]; then
    run_backend
elif [ "$WORKER_ONLY" -eq 1 ]; then
    run_worker
else
    start_bg run_backend
    start_bg run_worker
    start_bg run_beat
    wait
fi
