#!/usr/bin/env bash
# upgrade_state.sh — 升级状态机(库)
#
# 被 deploy.sh / rollback.sh / status.sh 共同 source。
# 用法:
#
#   source "$(dirname "${BASH_SOURCE[0]}")/upgrade_state.sh"
#   upgrade_begin <源版本> <目标版本> <渠道>
#   upgrade_transition <新状态> [备份目录]
#
# 注意:本文件是库,**不修改 shell 选项**(set -e / set -u),由入口脚本自行设置。

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "[ERROR] upgrade_state.sh 是库,不能直接执行" >&2
    exit 1
fi

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

# ─── 状态机定义 ─────────────────────────────────────────────
# 主体状态 14 个:
#   INIT PREFLIGHT BACKUP UNPACK MIGRATE_PRECHECK SAFE_STOP SWITCH
#   FREEZE MIGRATE RESTART HEALTH_CHECK VERIFY CLEANUP COMPLETED
# 终态 / 恢复态:
#   FAILED ROLLED_BACK RECOVERY_ROLLBACK RECOVERY_RESTORE
ALLOWED_EDGES="INIT PREFLIGHT
PREFLIGHT BACKUP
BACKUP UNPACK
UNPACK MIGRATE_PRECHECK
MIGRATE_PRECHECK SAFE_STOP
SAFE_STOP SWITCH
SWITCH FREEZE
FREEZE MIGRATE
MIGRATE RESTART
RESTART HEALTH_CHECK
HEALTH_CHECK VERIFY
VERIFY CLEANUP
CLEANUP COMPLETED
INIT FAILED
PREFLIGHT FAILED
BACKUP FAILED
UNPACK FAILED
MIGRATE_PRECHECK FAILED
SAFE_STOP FAILED
SWITCH RECOVERY_ROLLBACK
FREEZE RECOVERY_ROLLBACK
MIGRATE RECOVERY_ROLLBACK
RESTART RECOVERY_ROLLBACK
HEALTH_CHECK RECOVERY_ROLLBACK
VERIFY RECOVERY_ROLLBACK
FAILED RECOVERY_RESTORE
FAILED ROLLED_BACK
RECOVERY_ROLLBACK ROLLED_BACK
RECOVERY_RESTORE RESTART
COMPLETED ROLLED_BACK"

# 残留中间态:上次升级崩在这些状态里,必须先 rollback 或人工清理
RESIDUAL_STATES="PREFLIGHT BACKUP UNPACK MIGRATE_PRECHECK SAFE_STOP SWITCH FREEZE MIGRATE RESTART HEALTH_CHECK VERIFY RECOVERY_ROLLBACK RECOVERY_RESTORE"

# ─── 当前升级的内存态 ───────────────────────────────────────
UPGRADE_ID=""
UP_SOURCE_VERSION=""
UP_TARGET_VERSION=""
UP_CHANNEL=""
UP_BACKUP_DIR=""
UP_SOURCE_IMAGE_TAG=""
UP_TARGET_IMAGE_TAG=""
UP_COMPOSE_PROJECT_NAME=""

# ─── 路径 ───────────────────────────────────────────────────
upgrade_state_path() { echo "$(omnidesk_path runtime)/upgrade_state.json"; }
upgrade_lock_path()  { echo "$(omnidesk_path runtime)/upgrade.lock"; }

# ─── JSON 辅助 ─────────────────────────────────────────────
json_str() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '
}

build_state_json() {
    local state="$1"
    printf '{\n'
    printf '  "upgrade_id": "%s",\n' "$(json_str "$UPGRADE_ID")"
    printf '  "source_version": "%s",\n' "$(json_str "$UP_SOURCE_VERSION")"
    printf '  "target_version": "%s",\n' "$(json_str "$UP_TARGET_VERSION")"
    printf '  "channel": "%s",\n' "$(json_str "$UP_CHANNEL")"
    printf '  "state": "%s",\n' "$(json_str "$state")"
    printf '  "backup_dir": "%s",\n' "$(json_str "$UP_BACKUP_DIR")"
    printf '  "source_image_tag": "%s",\n' "$(json_str "$UP_SOURCE_IMAGE_TAG")"
    printf '  "target_image_tag": "%s",\n' "$(json_str "$UP_TARGET_IMAGE_TAG")"
    printf '  "compose_project_name": "%s",\n' "$(json_str "$UP_COMPOSE_PROJECT_NAME")"
    printf '  "updated_at": "%s"\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    printf '}\n'
}

# write_state <状态> —— 原子写状态文件(mktemp + mv)
write_state() {
    local state="$1" f tmp
    f="$(upgrade_state_path)"
    mkdir -p "$(dirname "$f")"
    tmp="$(mktemp "$f.tmp.XXXXXX")"
    build_state_json "$state" > "$tmp"
    mv -f "$tmp" "$f"
}

# upgrade_state_read —— 打印当前状态;无状态文件时打印 NONE
upgrade_state_read() {
    local f s
    f="$(upgrade_state_path)"
    if [ ! -f "$f" ]; then
        echo "NONE"
        return 0
    fi
    s="$(sed -n 's/.*"state"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$f" | head -n1)"
    if [ -z "$s" ]; then
        echo "NONE"
        return 0
    fi
    echo "$s"
}

# ─── 迁移合法性 ─────────────────────────────────────────────
is_valid_edge() {
    printf '%s\n' "$ALLOWED_EDGES" | grep -qx "$1 $2"
}

# ─── 升级锁(mkdir 原子创建 + pid 守卫) ──────────────────────
acquire_upgrade_lock() {
    local lock pid
    lock="$(upgrade_lock_path)"
    mkdir -p "$(dirname "$lock")"
    if mkdir "$lock" 2>/dev/null; then
        echo "$$" > "$lock/pid"
        return 0
    fi
    pid="$(cat "$lock/pid" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        die "已有升级在进行中(pid=$pid),拒绝并发升级"
    fi
    warn "发现上次升级遗留的锁(pid=${pid:-unknown}),已接管"
    rm -rf "$lock"
    mkdir "$lock" || die "无法获取升级锁: $lock"
    echo "$$" > "$lock/pid"
}

release_upgrade_lock() {
    local lock pid
    lock="$(upgrade_lock_path)"
    if [ ! -d "$lock" ]; then
        return 0
    fi
    pid="$(cat "$lock/pid" 2>/dev/null || true)"
    if [ "$pid" != "$$" ]; then
        warn "升级锁由其他进程持有(pid=${pid:-unknown}),不释放"
        return 0
    fi
    rm -rf "$lock"
}

# ─── 状态迁移 ───────────────────────────────────────────────
# upgrade_begin <源版本> <目标版本> <渠道>
upgrade_begin() {
    local src="$1" tgt="$2" channel="$3"
    acquire_upgrade_lock
    UPGRADE_ID="upg-$(date -u +%Y%m%dT%H%M%SZ)-$$"
    UP_SOURCE_VERSION="$src"
    UP_TARGET_VERSION="$tgt"
    UP_CHANNEL="$channel"
    UP_BACKUP_DIR=""
    UP_SOURCE_IMAGE_TAG=""
    UP_TARGET_IMAGE_TAG=""
    UP_COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-}"
    write_state "INIT"
}

# upgrade_transition <新状态> [备份目录]
upgrade_transition() {
    local to="$1"
    local backup_dir="${2:-}"
    local from
    from="$(upgrade_state_read)"
    if [ -z "$from" ] || [ "$from" = "NONE" ]; then
        die "升级状态文件不存在,无法迁移状态"
    fi
    if [ "$from" = "$to" ]; then
        return 0
    fi
    if ! is_valid_edge "$from" "$to"; then
        die "非法状态迁移: $from → $to"
    fi
    if [ -n "$backup_dir" ]; then
        UP_BACKUP_DIR="$backup_dir"
    fi
    write_state "$to"
}

# upgrade_fail —— 失败收敛:能回滚的进 RECOVERY_ROLLBACK,其余进 FAILED
upgrade_fail() {
    local st to
    st="$(upgrade_state_read)"
    case "$st" in
        INIT|PREFLIGHT|BACKUP|UNPACK|MIGRATE_PRECHECK|SAFE_STOP) to="FAILED" ;;
        SWITCH|FREEZE|MIGRATE|RESTART|HEALTH_CHECK|VERIFY)      to="RECOVERY_ROLLBACK" ;;
        *) return 0 ;;
    esac
    upgrade_transition "$to"
}

# assert_no_existing_safe_stop —— 上次升级残留在中间态时拒绝继续
assert_no_existing_safe_stop() {
    local st
    st="$(upgrade_state_read)"
    case " $RESIDUAL_STATES " in
        *" $st "*)
            die "上次升级残留在中间态($st),拒绝继续。请先执行 rollback.sh 确认现场,或人工删除 $(upgrade_state_path)"
            ;;
    esac
    return 0
}

# ─── 安全停服 ───────────────────────────────────────────────
# enter_safe_stop / leave_safe_stop 只管服务开关,状态迁移由调用方显式执行
# (upgrade_transition "SAFE_STOP"),避免把状态机的边藏在服务操作里。
enter_safe_stop() {
    log "进入安全停服:停止 $OMNIDESK_SERVICES"
    systemctl stop $OMNIDESK_SERVICES
}

leave_safe_stop() {
    log "退出安全停服:启动 $OMNIDESK_SERVICES"
    systemctl start $OMNIDESK_SERVICES
}
