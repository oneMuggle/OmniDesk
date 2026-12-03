#!/usr/bin/env bash
# install.sh — 原生部署首次安装(12 步)
#
# 用法:
#   sudo bash install.sh --version <版本> [--bundle-dir <离线包根目录>] [--dry-run]
#
# 离线包根目录默认是本脚本所在目录的父目录(即解包后的 omnidesk-native-*/)。
# --dry-run 只打印步骤标题与将要执行的命令,不做任何系统改动。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

BUNDLE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET_VERSION=""
DRY_RUN=0
SKIP_RUNTIME=0
SKIP_SMOKE=0
STEP_INDEX=0
STEP_TOTAL=12

usage() {
    cat <<'USAGE'
用法: install.sh --version <版本> [选项]

  --version <版本>     要安装的版本号(必填)
  --bundle-dir <目录>  离线包根目录(默认: 本脚本父目录)
  --dry-run            只打印步骤与将要执行的命令,不执行
  --skip-runtime       跳过共享运行时安装(venv / node_modules)
  --skip-smoke         跳过冒烟测试
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version)      TARGET_VERSION="${2:-}"; shift 2 ;;
        --bundle-dir)   BUNDLE_DIR="${2:-}"; shift 2 ;;
        --dry-run)      DRY_RUN=1; shift ;;
        --skip-runtime) SKIP_RUNTIME=1; shift ;;
        --skip-smoke)   SKIP_SMOKE=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

[ -n "$TARGET_VERSION" ] || { echo "[ERROR] 缺少 --version" >&2; usage >&2; exit 1; }

# ─── 离线包结构校验(必须在任何系统改动之前) ────────────────
require_bundle() {
    local rel
    for rel in app/backend app/frontend systemd nginx env compose runtime; do
        if [ ! -e "$BUNDLE_DIR/$rel" ]; then
            echo "[ERROR] 离线包结构非法: 缺少 $BUNDLE_DIR/$rel" >&2
            exit 1
        fi
    done
}

step() {
    STEP_INDEX=$((STEP_INDEX + 1))
    printf '\n[STEP %d/%d] %s\n' "$STEP_INDEX" "$STEP_TOTAL" "$1"
}

# run_cmd —— 干跑时只打印,实际执行时打日志再跑
run_cmd() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "$*"
        return 0
    fi
    log "执行: $*"
    "$@"
}

# run_fs —— 同 run_cmd,但用于 mkdir/cp/chown 这类文件系统操作
run_fs() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "$*"
        return 0
    fi
    "$@"
}

# env_get <key> —— 从已渲染的 systemd env 里取单个值(不 source,避免值含空格被误解析)
env_get() {
    local file
    file="$(omnidesk_path env)"
    [ -f "$file" ] || return 0
    grep -m1 "^${1}=" "$file" 2>/dev/null | cut -d= -f2- || true
}

compose_cmd() {
    docker compose \
        -f "$OMNIDESK_ROOT/compose/docker-compose.middleware.yml" \
        --env-file "$OMNIDESK_ROOT/compose/.env.production" "$@"
}

# ─── 步骤 1:环境预检 ──────────────────────────────────────
step_01_preflight() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "bash $SCRIPT_DIR/doctor.sh"
        return 0
    fi
    local rc=0
    bash "$SCRIPT_DIR/doctor.sh" || rc=$?
    [ "$rc" -eq 0 ] || die "环境预检未通过,请修复上述问题后重新执行 install.sh"
}

# ─── 步骤 2:创建服务账号与目录骨架 ────────────────────────
step_02_skeleton() {
    if ! id omnidesk >/dev/null 2>&1; then
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '    [DRY-RUN] %s\n' \
                "useradd --system --home-dir $OMNIDESK_ROOT --shell /usr/sbin/nologin omnidesk"
        else
            useradd --system --home-dir "$OMNIDESK_ROOT" --shell /usr/sbin/nologin omnidesk
            log "已创建系统用户 omnidesk"
        fi
    fi
    run_fs mkdir -p "$OMNIDESK_ROOT/versions" "$OMNIDESK_ROOT/shared" \
                   "$OMNIDESK_ROOT/bin" "$OMNIDESK_ROOT/compose" "$OMNIDESK_ROOT/env"
    run_fs mkdir -p "$OMNIDESK_ROOT/shared/media" "$OMNIDESK_ROOT/shared/env" \
                   "$OMNIDESK_ROOT/shared/backups" "$OMNIDESK_ROOT/shared/runtime"
    run_fs chown -R omnidesk:omnidesk "$OMNIDESK_ROOT"
}

# ─── 步骤 3:解包版本到 versions 目录 ──────────────────────
step_03_unpack() {
    local dst="$OMNIDESK_ROOT/versions/$TARGET_VERSION"
    if [ -e "$dst" ]; then
        die "版本目录已存在: $dst(请先卸载或换一个版本号)"
    fi
    run_fs mkdir -p "$dst"
    run_fs cp -a "$BUNDLE_DIR/app/backend" "$dst/backend"
    run_fs cp -a "$BUNDLE_DIR/app/frontend" "$dst/frontend"
    if [ -f "$BUNDLE_DIR/app/VERSION" ]; then
        run_fs cp -a "$BUNDLE_DIR/app/VERSION" "$dst/VERSION"
    fi
    if [ -f "$BUNDLE_DIR/app/CHANGELOG.md" ]; then
        run_fs cp -a "$BUNDLE_DIR/app/CHANGELOG.md" "$dst/CHANGELOG.md"
    fi
    run_fs chown -R omnidesk:omnidesk "$dst"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "switch_current $TARGET_VERSION"
    else
        switch_current "$TARGET_VERSION"
        log "current → versions/$TARGET_VERSION"
    fi
}

# ─── 步骤 4:安装共享运行时 ────────────────────────────────
step_04_runtime() {
    if [ "$SKIP_RUNTIME" -eq 1 ]; then
        log "跳过共享运行时安装(--skip-runtime)"
        return 0
    fi
    local py="$BUNDLE_DIR/runtime/python/bin/python3"
    if [ "$DRY_RUN" -eq 0 ] && [ ! -x "$py" ]; then
        die "便携 Python 不可执行: $py"
    fi
    run_fs "$py" -m venv "$OMNIDESK_ROOT/shared/venv"
    run_cmd "$OMNIDESK_ROOT/shared/venv/bin/pip" install --no-index \
        --find-links="$BUNDLE_DIR/runtime/wheelhouse" \
        -r "$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend/requirements-prod.txt"

    run_fs rm -rf "$OMNIDESK_ROOT/shared/node"
    run_fs cp -a "$BUNDLE_DIR/runtime/node" "$OMNIDESK_ROOT/shared/node"

    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' \
            "cd $OMNIDESK_ROOT/versions/$TARGET_VERSION/frontend && npm ci --offline --cache $BUNDLE_DIR/runtime/npm-cache"
    else
        ( cd "$OMNIDESK_ROOT/versions/$TARGET_VERSION/frontend" \
          && "$OMNIDESK_ROOT/shared/node/bin/npm" ci --offline --cache "$BUNDLE_DIR/runtime/npm-cache" )
    fi

    run_fs chown -R omnidesk:omnidesk "$OMNIDESK_ROOT/shared"
}

# ─── 步骤 5:渲染两份 env ──────────────────────────────────
step_05_env() {
    run_fs mkdir -p "$OMNIDESK_ROOT/env" "$OMNIDESK_ROOT/compose" "$OMNIDESK_ROOT/shared/env"
    run_fs cp -a "$BUNDLE_DIR/env/native.env.template" "$OMNIDESK_ROOT/env/native.env.template"
    run_fs cp -a "$BUNDLE_DIR/compose/docker-compose.middleware.yml" \
                "$OMNIDESK_ROOT/compose/docker-compose.middleware.yml"
    run_cmd bash "$SCRIPT_DIR/render_env.sh" \
        --template "$OMNIDESK_ROOT/env/native.env.template" \
        --systemd-out "$OMNIDESK_ROOT/shared/env/omnidesk.env" \
        --compose-out "$OMNIDESK_ROOT/compose/.env.production"
    run_fs chmod 640 "$OMNIDESK_ROOT/shared/env/omnidesk.env"
    run_fs chmod 600 "$OMNIDESK_ROOT/compose/.env.production"
    run_fs chown omnidesk:omnidesk "$OMNIDESK_ROOT/shared/env/omnidesk.env"
    run_fs chown omnidesk:omnidesk "$OMNIDESK_ROOT/compose/.env.production"
}

# ─── 步骤 6:准备共享数据目录 ──────────────────────────────
step_06_data_dirs() {
    run_fs mkdir -p "$OMNIDESK_ROOT/shared/media" "$OMNIDESK_ROOT/shared/runtime" \
                   "$OMNIDESK_ROOT/shared/backups"
    run_fs chown -R omnidesk:omnidesk "$OMNIDESK_ROOT/shared"
    run_fs chmod 750 "$OMNIDESK_ROOT/shared/media"
}

# ─── 步骤 7:安装 systemd unit ─────────────────────────────
step_07_systemd() {
    local unit out
    for unit in omnidesk-backend omnidesk-worker omnidesk-beat; do
        out="/etc/systemd/system/$unit.service"
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '    [DRY-RUN] %s\n' \
                "sed s|@OMNIDESK_ROOT@|$OMNIDESK_ROOT|g $BUNDLE_DIR/systemd/$unit.service > $out"
        else
            sed "s|@OMNIDESK_ROOT@|$OMNIDESK_ROOT|g" \
                "$BUNDLE_DIR/systemd/$unit.service" > "$out"
        fi
    done
    run_cmd systemctl daemon-reload
    run_cmd systemctl enable omnidesk-backend omnidesk-worker omnidesk-beat
}

# ─── 步骤 8:安装 nginx 站点配置 ───────────────────────────
step_08_nginx() {
    local out="/etc/nginx/conf.d/omnidesk.conf"
    local server_name http_port https_port cert_path key_path
    server_name="$(env_get NGINX_SERVER_NAME)"; server_name="${server_name:-_}"
    http_port="$(env_get NGINX_HTTP_PORT)";       http_port="${http_port:-80}"
    https_port="$(env_get NGINX_HTTPS_PORT)";     https_port="${https_port:-443}"
    cert_path="$(env_get SSL_CERT_PATH)";          cert_path="${cert_path:-/etc/nginx/ssl/server.crt}"
    key_path="$(env_get SSL_KEY_PATH)";            key_path="${key_path:-/etc/nginx/ssl/server.key}"

    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "渲染 nginx 模板 → $out (server_name=$server_name http=$http_port)"
        return 0
    fi
    sed -e "s|@OMNIDESK_ROOT@|$OMNIDESK_ROOT|g" \
        -e "s|@NGINX_SERVER_NAME@|$server_name|g" \
        -e "s|@NGINX_HTTP_PORT@|$http_port|g" \
        -e "s|@NGINX_HTTPS_PORT@|$https_port|g" \
        -e "s|@SSL_CERT_PATH@|$cert_path|g" \
        -e "s|@SSL_KEY_PATH@|$key_path|g" \
        "$BUNDLE_DIR/nginx/omnidesk.conf.template" > "$out"
    nginx -t || die "nginx 配置校验失败,请检查 $out"
    systemctl reload nginx
}

# ─── 步骤 9:启动中间件 ────────────────────────────────────
step_09_middleware() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' \
            "docker compose -f $OMNIDESK_ROOT/compose/docker-compose.middleware.yml --env-file $OMNIDESK_ROOT/compose/.env.production up -d"
        return 0
    fi
    compose_cmd up -d
    local db_user db_name i
    db_user="$(grep -m1 '^POSTGRES_USER=' "$OMNIDESK_ROOT/compose/.env.production" | cut -d= -f2-)"
    db_name="$(grep -m1 '^POSTGRES_DB=' "$OMNIDESK_ROOT/compose/.env.production" | cut -d= -f2-)"
    for i in $(seq 1 30); do
        if compose_cmd exec -T db pg_isready -U "$db_user" -d "$db_name" >/dev/null 2>&1; then
            log "Postgres 已就绪"
            return 0
        fi
        sleep 2
    done
    die "Postgres 未在 60 秒内就绪"
}

# ─── 步骤 10:数据库迁移与静态收集 ──────────────────────────
step_10_migrate() {
    local py="$OMNIDESK_ROOT/shared/venv/bin/python"
    local backend="$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py migrate --noinput"
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py collectstatic --noinput"
        return 0
    fi
    ( cd "$backend" && "$py" manage.py migrate --noinput )
    ( cd "$backend" && "$py" manage.py collectstatic --noinput )
}

# ─── 步骤 11:启动三个服务 ─────────────────────────────────
step_11_start() {
    run_cmd systemctl start omnidesk-backend omnidesk-worker omnidesk-beat
    run_cmd systemctl restart omnidesk-backend omnidesk-worker omnidesk-beat
}

# ─── 步骤 12:冒烟测试 ─────────────────────────────────────
step_12_smoke() {
    if [ "$SKIP_SMOKE" -eq 1 ]; then
        log "跳过冒烟测试(--skip-smoke)"
        return 0
    fi
    if [ ! -f "$SCRIPT_DIR/smoke_native.sh" ]; then
        warn "冒烟脚本 smoke_native.sh 尚不存在,跳过冒烟测试"
        return 0
    fi
    run_cmd bash "$SCRIPT_DIR/smoke_native.sh"
}

# ─── 主流程 ────────────────────────────────────────────────
require_bundle

step "环境预检";                  step_01_preflight
step "创建服务账号与目录骨架";    step_02_skeleton
step "解包版本到 versions 目录";  step_03_unpack
step "安装共享运行时";            step_04_runtime
step "渲染两份 env";              step_05_env
step "准备共享数据目录";          step_06_data_dirs
step "安装 systemd unit";         step_07_systemd
step "安装 nginx 站点配置";       step_08_nginx
step "启动中间件";                step_09_middleware
step "执行数据库迁移与静态收集";  step_10_migrate
step "启动三个服务";              step_11_start
step "冒烟测试";                  step_12_smoke

log "安装完成。current → $(omnidesk_path current)"
