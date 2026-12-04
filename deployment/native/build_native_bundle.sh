#!/usr/bin/env bash
# build_native_bundle.sh — 构建原生部署离线包
#
# 用法:
#   bash build_native_bundle.sh [--channel stable|alpha|beta|rc] [--output-dir <目录>]
#                                [--version <版本>] [--skip-frontend-build] [--dry-run]
#
# 产物:
#   <output-dir>/omnidesk-offline-<channel>-v<version>/   (stable 渠道无 channel 前缀)
#   <output-dir>/omnidesk-offline-<channel>-v<version>.tar.gz
#   <output-dir>/omnidesk-offline-<channel>-v<version>.tar.gz.sha256
#
# 关键点:前端 build/ 产物在打包机生成,目标机不需要跑 npm run build。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

CHANNEL="stable"
OUTPUT_DIR="$REPO_ROOT/dist"
VERSION=""
SKIP_FRONTEND_BUILD=0
DRY_RUN=0

usage() {
    cat <<'USAGE'
用法: build_native_bundle.sh [选项]

  --channel <渠道>       stable / alpha / beta / rc(默认 stable)
  --output-dir <目录>    输出目录(默认 <repo>/dist)
  --version <版本>       版本号(默认读 deployment/docker/VERSION)
  --skip-frontend-build  跳过前端构建(复用已有 build/)
  --dry-run              只打印各阶段将要执行的动作,不产出任何文件
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --channel)             CHANNEL="${2:-}"; shift 2 ;;
        --output-dir)          OUTPUT_DIR="${2:-}"; shift 2 ;;
        --version)             VERSION="${2:-}"; shift 2 ;;
        --skip-frontend-build) SKIP_FRONTEND_BUILD=1; shift ;;
        --dry-run)             DRY_RUN=1; shift ;;
        -h|--help)             usage; exit 0 ;;
        *) printf '[ERROR] 未知参数: %s\n' "$1" >&2; usage >&2; exit 1 ;;
    esac
done

case "$CHANNEL" in
    stable|alpha|beta|rc) ;;
    *) printf '[ERROR] 非法渠道: %s(可选 stable/alpha/beta/rc)\n' "$CHANNEL" >&2; exit 1 ;;
esac

[ -n "$OUTPUT_DIR" ] || { printf '[ERROR] --output-dir 不能为空\n' >&2; exit 1; }

if [ -z "$VERSION" ]; then
    VERSION_FILE="$REPO_ROOT/deployment/docker/VERSION"
    [ -f "$VERSION_FILE" ] || { printf '[ERROR] 找不到版本文件: %s\n' "$VERSION_FILE" >&2; exit 1; }
    VERSION="$(tr -d '[:space:]' < "$VERSION_FILE")"
fi
[ -n "$VERSION" ] || { printf '[ERROR] 无法确定版本号\n' >&2; exit 1; }

if [ "$CHANNEL" = "stable" ]; then
    PKG_NAME="omnidesk-offline-v${VERSION}"
else
    PKG_NAME="omnidesk-offline-${CHANNEL}-v${VERSION}"
fi

STAGE_INDEX=0
STAGE_TOTAL=6

stage() {
    STAGE_INDEX=$((STAGE_INDEX + 1))
    printf '\n[STAGE %d/%d] %s\n' "$STAGE_INDEX" "$STAGE_TOTAL" "$1"
}

log()  { printf '[INFO] %s\n' "$*"; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
plan() { printf '    [DRY-RUN] %s\n' "$*"; }

BUNDLE_DIR="$OUTPUT_DIR/$PKG_NAME"

# ─── 1. 准备构建目录 ─────────────────────────────────────
stage_01_prepare() {
    stage "准备构建目录"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "构建目录: $BUNDLE_DIR"
        plan "创建子目录: app systemd nginx env compose runtime scripts"
        return 0
    fi
    rm -rf "$BUNDLE_DIR"
    mkdir -p "$BUNDLE_DIR"/{app,systemd,nginx,env,compose,runtime,scripts}
    log "构建目录: $BUNDLE_DIR"
}

# ─── 2. 收集后端源码 ─────────────────────────────────────
stage_02_backend() {
    stage "收集后端源码"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "复制 $REPO_ROOT/omni_desk_backend → $BUNDLE_DIR/app/backend"
        plan "复制 deployment/docker/VERSION → $BUNDLE_DIR/app/VERSION"
        plan "复制 deployment/docker/CHANGELOG.md → $BUNDLE_DIR/app/CHANGELOG.md"
        return 0
    fi
    mkdir -p "$BUNDLE_DIR/app/backend"
    cp -a "$REPO_ROOT/omni_desk_backend/." "$BUNDLE_DIR/app/backend/"
    # 剔除开发期产物与本地配置
    for junk in __pycache__ .pytest_cache .mypy_cache htmlcov; do
        find "$BUNDLE_DIR/app/backend" -type d -name "$junk" -prune -exec rm -rf {} + 2>/dev/null || true
    done
    rm -f "$BUNDLE_DIR/app/backend/db.sqlite3" \
          "$BUNDLE_DIR/app/backend/coverage.xml"
    cp -a "$REPO_ROOT/deployment/docker/VERSION" "$BUNDLE_DIR/app/VERSION"
    if [ -f "$REPO_ROOT/deployment/docker/CHANGELOG.md" ]; then
        cp -a "$REPO_ROOT/deployment/docker/CHANGELOG.md" "$BUNDLE_DIR/app/CHANGELOG.md"
    fi
    log "后端源码已收集"
}

# ─── 3. 构建前端 ─────────────────────────────────────────
stage_03_frontend() {
    stage "构建前端"
    if [ "$DRY_RUN" -eq 1 ]; then
        if [ "$SKIP_FRONTEND_BUILD" -eq 1 ]; then
            plan "复用已有 omni_desk_frontend/build 产物"
        else
            plan "复制 omni_desk_frontend → $BUNDLE_DIR/app/frontend"
            plan "npm ci --cache $BUNDLE_DIR/runtime/npm-cache"
            plan "npm run build"
        fi
        return 0
    fi
    mkdir -p "$BUNDLE_DIR/app/frontend"
    cp -a "$REPO_ROOT/omni_desk_frontend/." "$BUNDLE_DIR/app/frontend/"
    # node_modules 由目标机离线重装,不入包
    rm -rf "$BUNDLE_DIR/app/frontend/node_modules"

    if [ "$SKIP_FRONTEND_BUILD" -eq 1 ]; then
        if [ ! -d "$BUNDLE_DIR/app/frontend/build" ]; then
            die "--skip-frontend-build 要求已存在 omni_desk_frontend/build 产物"
        fi
        log "复用已有前端 build 产物"
    else
        rm -rf "$BUNDLE_DIR/app/frontend/build"
        log "执行 npm ci(同时预热离线缓存)"
        ( cd "$BUNDLE_DIR/app/frontend" \
          && npm ci --no-audit --no-fund --cache "$BUNDLE_DIR/runtime/npm-cache" )
        log "执行 npm run build"
        ( cd "$BUNDLE_DIR/app/frontend" && npm run build )
    fi
    [ -d "$BUNDLE_DIR/app/frontend/build" ] || die "前端构建产物缺失: app/frontend/build"
    log "前端已构建"
}

# ─── 4. 收集运行时 ───────────────────────────────────────
stage_04_runtime() {
    stage "收集运行时"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "构建便携 venv: $BUNDLE_DIR/runtime/python"
        plan "构建 wheelhouse: $BUNDLE_DIR/runtime/wheelhouse"
        plan "收集 Node 运行时: $BUNDLE_DIR/runtime/node"
        return 0
    fi
    # 便携 Python:用 venv --copies 而非拷贝整个解释器前缀,
    # 拷贝 conda /usr 前缀在目标机不可重定位。
    log "构建便携 Python venv"
    python3 -m venv --copies "$BUNDLE_DIR/runtime/python"
    PY_BIN="$BUNDLE_DIR/runtime/python/bin/python3"
    [ -x "$PY_BIN" ] || die "便携 Python 不可执行: $PY_BIN"

    log "构建 wheelhouse"
    mkdir -p "$BUNDLE_DIR/runtime/wheelhouse"
    ( cd "$BUNDLE_DIR/app/backend" \
      && "$PY_BIN" -m pip wheel --wheel-dir "$BUNDLE_DIR/runtime/wheelhouse" \
            -r requirements-prod.txt )

    # Node:只收 bin / lib / include / share,避免把整个 /usr 拷进包里
    NODE_BIN="$(command -v node || true)"
    [ -n "$NODE_BIN" ] || die "找不到 node(需要 Node 20)"
    NODE_PREFIX="$(cd "$(dirname "$NODE_BIN")/.." && pwd)"
    log "收集 Node: $NODE_PREFIX"
    mkdir -p "$BUNDLE_DIR/runtime/node"
    for d in bin lib include share; do
        if [ -d "$NODE_PREFIX/$d" ]; then
            cp -a "$NODE_PREFIX/$d" "$BUNDLE_DIR/runtime/node/"
        fi
    done
    [ -x "$BUNDLE_DIR/runtime/node/bin/node" ] \
        || die "Node 运行时收集失败: 缺少 runtime/node/bin/node"

    if [ ! -d "$BUNDLE_DIR/runtime/npm-cache" ]; then
        die "npm 离线缓存缺失: runtime/npm-cache(前端构建阶段未预热?)"
    fi
    log "运行时收集完成"
}

# ─── 5. 组装配置 ─────────────────────────────────────────
stage_05_config() {
    stage "组装配置"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "复制 systemd / nginx / env / compose / scripts 到构建目录"
        return 0
    fi
    cp -a "$SCRIPT_DIR/systemd/." "$BUNDLE_DIR/systemd/"
    cp -a "$SCRIPT_DIR/nginx/." "$BUNDLE_DIR/nginx/"
    cp -a "$SCRIPT_DIR/env/native.env.template" "$BUNDLE_DIR/env/"
    cp -a "$SCRIPT_DIR/compose/docker-compose.middleware.yml" "$BUNDLE_DIR/compose/"
    cp -a "$SCRIPT_DIR/scripts/." "$BUNDLE_DIR/scripts/"
    chmod +x "$BUNDLE_DIR/scripts/"*.sh
    log "配置与脚本已组装"
}

# ─── 6. 打包与清单 ───────────────────────────────────────
stage_06_package() {
    stage "打包与清单"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "生成 BUILD-MANIFEST.json"
        plan "打包: $OUTPUT_DIR/$PKG_NAME.tar.gz"
        plan "校验: $OUTPUT_DIR/$PKG_NAME.tar.gz.sha256"
        return 0
    fi
    GIT_COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
    BUILD_TIME="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    TOTAL_SIZE="$(du -sb "$BUNDLE_DIR" | awk '{print $1}')"

    cat > "$BUNDLE_DIR/BUILD-MANIFEST.json" <<EOF
{
  "product": "OmniDesk",
  "deployment": "native",
  "version": "$VERSION",
  "channel": "$CHANNEL",
  "build_time": "$BUILD_TIME",
  "git_commit": "$GIT_COMMIT",
  "total_size_bytes": $TOTAL_SIZE,
  "bundle_dir": "$PKG_NAME"
}
EOF

    ( cd "$OUTPUT_DIR" && tar -czf "$PKG_NAME.tar.gz" "$PKG_NAME" )
    ( cd "$OUTPUT_DIR" && sha256sum "$PKG_NAME.tar.gz" > "$PKG_NAME.tar.gz.sha256" )

    log "离线包已生成:"
    log "  目录: $BUNDLE_DIR"
    log "  压缩: $OUTPUT_DIR/$PKG_NAME.tar.gz"
    log "  校验: $OUTPUT_DIR/$PKG_NAME.tar.gz.sha256"
}

stage_01_prepare
stage_02_backend
stage_03_frontend
stage_04_runtime
stage_05_config
stage_06_package
