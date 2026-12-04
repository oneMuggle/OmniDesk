#!/usr/bin/env bash
# rollback.sh — 回滚到上一个版本
#
# 用法:
#   sudo bash rollback.sh [--restore-db] [--yes] [--dry-run]
#
# 回滚顺序(与 deploy 的切换顺序相反):
#   停服 → 切回旧版本软链 → 启动服务 → 健康检查
#   --restore-db 时额外执行数据库恢复(危险操作,需显式确认)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
# shellcheck source=upgrade_state.sh
source "$SCRIPT_DIR/upgrade_state.sh"

RESTORE_DB=0
ASSUME_YES=0
DRY_RUN=0

usage() {
    cat <<'USAGE'
用法: rollback.sh [选项]

  --restore-db   同时用备份恢复数据库(会覆盖当前数据)
  --yes          跳过交互确认
  --dry-run      只打印计划
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --restore-db) RESTORE_DB=1; shift ;;
        --yes|-y)    ASSUME_YES=1; shift ;;
        --dry-run)   DRY_RUN=1; shift ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

STATE_FILE="$(upgrade_state_path)"
if [ ! -f "$STATE_FILE" ]; then
    die "找不到升级状态文件: $STATE_FILE(没有可回滚的升级记录)"
fi

SOURCE_VERSION="$(sed -n 's/.*"source_version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$STATE_FILE" | head -n1)"
BACKUP_DIR="$(sed -n 's/.*"backup_dir"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$STATE_FILE" | head -n1)"

if [ -z "$SOURCE_VERSION" ]; then
    die "状态文件里没有 source_version,无法确定回滚目标"
fi
local_versions="$(omnidesk_path versions)"
if [ ! -d "$local_versions/$SOURCE_VERSION" ]; then
    die "旧版本目录不存在: $local_versions/$SOURCE_VERSION"
fi

CURRENT_VERSION_NOW="$(current_version)"
if [ "$CURRENT_VERSION_NOW" = "$SOURCE_VERSION" ]; then
    die "当前已经是版本 $SOURCE_VERSION,无需回滚"
fi

log "回滚目标版本: ${SOURCE_VERSION}(当前 ${CURRENT_VERSION_NOW})"

if [ "$RESTORE_DB" -eq 1 ]; then
    log "警告: 将同时恢复数据库,数据会回退到备份时点"
fi

if [ "$ASSUME_YES" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    printf '确认回滚到 %s ?[y/N] ' "$SOURCE_VERSION"
    read -r answer
    if [ "$answer" != "y" ] && [ "$answer" != "Y" ]; then
        die "已取消"
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    printf '[DRY-RUN] systemctl stop %s\n' "$OMNIDESK_SERVICES"
    printf '[DRY-RUN] switch_current %s\n' "$SOURCE_VERSION"
    printf '[DRY-RUN] systemctl start %s\n' "$OMNIDESK_SERVICES"
    if [ "$RESTORE_DB" -eq 1 ]; then
        printf '[DRY-RUN] 从 %s 恢复数据库\n' "${BACKUP_DIR:-<无备份>}"
    fi
    exit 0
fi

systemctl stop $OMNIDESK_SERVICES
switch_current "$SOURCE_VERSION"
log "current → versions/$SOURCE_VERSION"

if [ "$RESTORE_DB" -eq 1 ]; then
    if [ -z "$BACKUP_DIR" ] || [ ! -d "$BACKUP_DIR" ]; then
        die "备份目录不可用: ${BACKUP_DIR:-<空>}"
    fi
    latest="$(ls -1t "$BACKUP_DIR"/omnidesk-*.sql.gz 2>/dev/null | head -n1)"
    if [ -z "$latest" ]; then
        die "备份目录内没有 .sql.gz 备份: $BACKUP_DIR"
    fi
    log "恢复数据库: $latest"
    db_user="$(grep -m1 '^POSTGRES_USER=' "$OMNIDESK_ROOT/compose/.env.production" | cut -d= -f2-)"
    db_name="$(grep -m1 '^POSTGRES_DB=' "$OMNIDESK_ROOT/compose/.env.production" | cut -d= -f2-)"
    gunzip -c "$latest" | docker compose \
        -f "$OMNIDESK_ROOT/compose/docker-compose.middleware.yml" \
        --env-file "$OMNIDESK_ROOT/compose/.env.production" \
        exec -T db psql -U "$db_user" -d "$db_name"
    log "数据库恢复完成"
fi

systemctl start $OMNIDESK_SERVICES
log "回滚完成,请执行 smoke_native.sh 验证"
