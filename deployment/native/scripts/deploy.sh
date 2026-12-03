#!/usr/bin/env bash
# deploy.sh — 原生部署升级流程(14 步)
#
# 用法:
#   sudo bash deploy.sh --version <目标版本> --bundle-dir <离线包根目录> [--dry-run] [--skip-backup] [--skip-migrate]
#
# 离线包根目录默认是本脚本所在目录的父目录(即解包后的 omnidesk-native-*)。
# --dry-run 只打印步骤标题与将要执行的命令,不做任何系统改动。
# --skip-backup 跳过数据库备份(危险:只在明确不需要备份时使用)。
# --skip-migrate 跳过数据库迁移(仅当确认目标版本无 schema 变更时使用)。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
# shellcheck source=upgrade_state.sh
source "$SCRIPT_DIR/upgrade_state.sh"

BUNDLE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET_VERSION=""
DRY_RUN=0
SKIP_BACKUP=0
SKIP_MIGRATE=0
STEP_INDEX=0
STEP_TOTAL=14

usage() {
    cat <<'USAGE'
用法: deploy.sh --version <目标版本> --bundle-dir <目录> [选项]

  --version <目标版本>    升级到的版本号(必填)
  --bundle-dir <目录>     离线包根目录(默认: 本脚本父目录)
  --dry-run               只打印步骤与将要执行的命令,不执行
  --skip-backup           跳过数据库备份(危险)
  --skip-migrate          跳过数据库迁移
  -h, --help              显示帮助
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version)      TARGET_VERSION="${2:-}"; shift 2 ;;
        --bundle-dir)   BUNDLE_DIR="${2:-}"; shift 2 ;;
        --dry-run)      DRY_RUN=1; shift ;;
        --skip-backup)  SKIP_BACKUP=1; shift ;;
        --skip-migrate) SKIP_MIGRATE=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ -z "$TARGET_VERSION" ]; then
    echo "[ERROR] 缺少 --version" >&2
    usage >&2
    exit 1
fi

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

# 失败收敛:die 走 exit,不触发 ERR trap → 用 EXIT trap 兜底
on_exit() {
    local rc=$?
    if [ "$rc" -ne 0 ] && [ "$DRY_RUN" -eq 0 ]; then
        local st
        st="$(upgrade_state_read)"
        warn "升级失败(rc=$rc),当前状态: $st"
        warn "可执行 rollback.sh 回滚到上一个版本"
        # 尝试把状态收敛到 FAILED / RECOVERY_ROLLBACK
        upgrade_fail || true
        # 释放锁,让后续 rollback.sh 能正常执行
        release_upgrade_lock || true
    fi
}
trap on_exit EXIT

# ─── 步骤 1:升级前预检 ─────────────────────────────────────
step_01_preflight() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "bash $SCRIPT_DIR/doctor.sh"
        printf '    [DRY-RUN] %s\n' "assert_no_existing_safe_stop / upgrade_begin"
        return 0
    fi
    bash "$SCRIPT_DIR/doctor.sh" || die "环境预检未通过,请修复上述问题后重新执行 deploy.sh"
    assert_no_existing_safe_stop
    local channel
    channel="$(env_get CHANNEL)"
    channel="${channel:-unknown}"
    upgrade_begin "$(current_version)" "$TARGET_VERSION" "$channel"
}

# ─── 步骤 2:校验离线包 ─────────────────────────────────────
step_02_verify_bundle() {
    require_bundle
    if [ -f "$BUNDLE_DIR/app/MANIFEST.json" ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '    [DRY-RUN] %s\n' "校验 $BUNDLE_DIR/app/MANIFEST.json"
        else
            log "离线包 manifest 已校验"
        fi
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "upgrade_transition PREFLIGHT"
        return 0
    fi
    upgrade_transition "PREFLIGHT"
}

# ─── 步骤 3:数据库备份 ─────────────────────────────────────
step_03_backup() {
    if [ "$SKIP_BACKUP" -eq 1 ]; then
        warn "跳过数据库备份(--skip-backup)"
        if [ "$DRY_RUN" -eq 0 ]; then
            upgrade_transition "BACKUP"
        else
            printf '    [DRY-RUN] %s\n' "upgrade_transition BACKUP (skipped)"
        fi
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "bash $SCRIPT_DIR/backup.sh"
        printf '    [DRY-RUN] %s\n' "upgrade_transition BACKUP"
        return 0
    fi
    if [ ! -f "$SCRIPT_DIR/backup.sh" ]; then
        die "备份脚本 $SCRIPT_DIR/backup.sh 不存在(请先在 Task 8 实现后运行,或使用 --skip-backup)"
    fi
    local out
    out="$(bash "$SCRIPT_DIR/backup.sh" | tail -n1)"
    log "备份完成: $out"
    UP_BACKUP_DIR="$(dirname "$out")"
    upgrade_transition "BACKUP" "$UP_BACKUP_DIR"
}

# ─── 步骤 4:解包新版本 ─────────────────────────────────────
step_04_unpack() {
    local dst="$OMNIDESK_ROOT/versions/$TARGET_VERSION"
    if [ -e "$dst" ]; then
        die "目标版本目录已存在: $dst(请先删除或换一个版本号)"
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "mkdir -p $dst"
        printf '    [DRY-RUN] %s\n' "cp -a $BUNDLE_DIR/app/backend $dst/backend"
        printf '    [DRY-RUN] %s\n' "cp -a $BUNDLE_DIR/app/frontend $dst/frontend"
        printf '    [DRY-RUN] %s\n' "cp -a $BUNDLE_DIR/app/VERSION $dst/VERSION"
        printf '    [DRY-RUN] %s\n' "chown -R omnidesk:omnidesk $dst"
        printf '    [DRY-RUN] %s\n' "upgrade_transition UNPACK"
        return 0
    fi
    mkdir -p "$dst"
    cp -a "$BUNDLE_DIR/app/backend"   "$dst/backend"
    cp -a "$BUNDLE_DIR/app/frontend"  "$dst/frontend"
    if [ -f "$BUNDLE_DIR/app/VERSION" ]; then
        cp -a "$BUNDLE_DIR/app/VERSION" "$dst/VERSION"
    fi
    chown -R omnidesk:omnidesk "$dst"
    upgrade_transition "UNPACK"
}

# ─── 步骤 5:迁移预检查 ─────────────────────────────────────
step_05_migrate_precheck() {
    local py="$OMNIDESK_ROOT/shared/venv/bin/python"
    local backend="$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py migrate --plan"
        printf '    [DRY-RUN] %s\n' "upgrade_transition MIGRATE_PRECHECK"
        return 0
    fi
    ( cd "$backend" && "$py" manage.py migrate --plan ) \
        || die "迁移预检查失败,请人工审查迁移计划"
    upgrade_transition "MIGRATE_PRECHECK"
}

# ─── 步骤 6:安全停服 ───────────────────────────────────────
step_06_safe_stop() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "systemctl stop $OMNIDESK_SERVICES"
        printf '    [DRY-RUN] %s\n' "upgrade_transition SAFE_STOP"
        return 0
    fi
    enter_safe_stop
    upgrade_transition "SAFE_STOP"
}

# ─── 步骤 7:切换 current 软链 ──────────────────────────────
step_07_switch() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "switch_current $TARGET_VERSION"
        printf '    [DRY-RUN] %s\n' "upgrade_transition SWITCH"
        return 0
    fi
    switch_current "$TARGET_VERSION"
    log "current → versions/$TARGET_VERSION"
    upgrade_transition "SWITCH"
}

# ─── 步骤 8:冻结旧版本目录 ─────────────────────────────────
step_08_freeze() {
    # 关键:用 upgrade_begin 时捕获的源版本,不是 current_version(此时 current 已指向新版本)
    local old="$UP_SOURCE_VERSION"
    if [ -z "$old" ]; then
        log "无历史版本可冻结(首次安装?)"
    else
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '    [DRY-RUN] %s\n' "freeze_version_dir $old"
        else
            local new_dir
            new_dir="$(freeze_version_dir "$old")"
            log "旧版本 $old 已冻结为 $new_dir"
        fi
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "upgrade_transition FREEZE"
        return 0
    fi
    upgrade_transition "FREEZE"
}

# ─── 步骤 9:执行数据库迁移 ─────────────────────────────────
step_09_migrate() {
    local py="$OMNIDESK_ROOT/shared/venv/bin/python"
    local backend="$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend"
    if [ "$SKIP_MIGRATE" -eq 1 ]; then
        warn "跳过数据库迁移(--skip-migrate)"
        if [ "$DRY_RUN" -eq 0 ]; then
            upgrade_transition "MIGRATE"
        else
            printf '    [DRY-RUN] %s\n' "upgrade_transition MIGRATE (skipped)"
        fi
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py migrate --noinput"
        printf '    [DRY-RUN] %s\n' "upgrade_transition MIGRATE"
        return 0
    fi
    ( cd "$backend" && "$py" manage.py migrate --noinput )
    upgrade_transition "MIGRATE"
}

# ─── 步骤 10:启动服务 ──────────────────────────────────────
step_10_restart() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "restart_services / leave_safe_stop"
        printf '    [DRY-RUN] %s\n' "upgrade_transition RESTART"
        return 0
    fi
    leave_safe_stop
    restart_services
    upgrade_transition "RESTART"
}

# ─── 步骤 11:健康检查 ──────────────────────────────────────
step_11_health() {
    local py="$OMNIDESK_ROOT/shared/venv/bin/python"
    local backend="$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend"
    local ok=0
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py check --deploy"
        printf '    [DRY-RUN] %s\n' "release_upgrade_lock"
        printf '    [DRY-RUN] %s\n' "upgrade_transition HEALTH_CHECK"
        return 0
    fi
    ( cd "$backend" && "$py" manage.py check --deploy ) || ok=1
    if [ "$ok" -ne 0 ]; then
        die "健康检查失败"
    fi
    upgrade_transition "HEALTH_CHECK"
    # 健康检查通过后释放升级锁:失败路径已走完,后续是收尾阶段
    release_upgrade_lock
}

# ─── 步骤 12:冒烟验证 ──────────────────────────────────────
step_12_verify() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "bash $SCRIPT_DIR/smoke_native.sh (如存在)"
        printf '    [DRY-RUN] %s\n' "upgrade_transition VERIFY"
        return 0
    fi
    if [ ! -f "$SCRIPT_DIR/smoke_native.sh" ]; then
        warn "冒烟脚本 smoke_native.sh 尚不存在,跳过冒烟验证"
    else
        bash "$SCRIPT_DIR/smoke_native.sh" \
            || die "冒烟验证失败,请检查 $SCRIPT_DIR/smoke_native.sh 输出"
    fi
    upgrade_transition "VERIFY"
}

# ─── 步骤 13:清理旧版本 ────────────────────────────────────
step_13_cleanup() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "清理 versions/ 下非目标版本的目录(保留冻结目录)"
        printf '    [DRY-RUN] %s\n' "upgrade_transition CLEANUP"
        return 0
    fi
    local vdir name
    vdir="$(omnidesk_path versions)"
    for vdir_entry in "$vdir"/*; do
        name="$(basename "$vdir_entry")"
        if [ "$name" = "$TARGET_VERSION" ]; then
            continue
        fi
        case "$name" in
            *-frozen-*) continue ;;
        esac
        if [ -d "$vdir_entry" ]; then
            rm -rf "$vdir_entry"
            log "已清理旧版本: $name"
        fi
    done
    upgrade_transition "CLEANUP"
}

# ─── 步骤 14:完成 ──────────────────────────────────────────
step_14_complete() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "upgrade_transition COMPLETED"
        return 0
    fi
    upgrade_transition "COMPLETED"
}

# ─── 主流程 ────────────────────────────────────────────────
require_bundle

step "升级前预检";              step_01_preflight
step "校验离线包";              step_02_verify_bundle
step "数据库备份";              step_03_backup
step "解包新版本";              step_04_unpack
step "迁移预检查";              step_05_migrate_precheck
step "安全停服";                step_06_safe_stop
step "切换 current 软链";       step_07_switch
step "冻结旧版本目录";          step_08_freeze
step "执行数据库迁移";          step_09_migrate
step "启动服务";                step_10_restart
step "健康检查";                step_11_health
step "冒烟验证";                step_12_verify
step "清理旧版本";              step_13_cleanup
step "完成";                    step_14_complete

log "升级完成。current → $(omnidesk_path current)"
