#!/usr/bin/env bash
# backup.sh — 数据库与共享数据备份
#
# 用法:
#   sudo bash backup.sh [--label <标签>] [--output-dir <目录>] [--dry-run]
#
# 输出:备份文件的绝对路径(供 deploy.sh 记录进状态文件)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

LABEL=""
OUTPUT_DIR=""
DRY_RUN=0
KEEP=10

usage() {
    cat <<'USAGE'
用法: backup.sh [选项]

  --label <标签>       备份标签(默认用时间戳)
  --output-dir <目录>  输出目录(默认: $OMNIDESK_ROOT/shared/backups)
  --keep <数量>        保留的历史备份数(默认 10)
  --dry-run            只打印计划
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --label)      LABEL="$2"; shift 2 ;;
        --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
        --keep)       KEEP="$2"; shift 2 ;;
        --dry-run)    DRY_RUN=1; shift ;;
        -h|--help)    usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ -z "$LABEL" ]; then
    LABEL="manual-$(date -u +'%Y%m%dT%H%M%SZ')"
fi
if [ -z "$OUTPUT_DIR" ]; then
    OUTPUT_DIR="$(omnidesk_path backups)"
fi

COMPOSE_FILE="$OMNIDESK_ROOT/compose/docker-compose.middleware.yml"
COMPOSE_ENV="$OMNIDESK_ROOT/compose/.env.production"

STAMP="$(date -u +'%Y%m%dT%H%M%SZ')"
OUT_FILE="$OUTPUT_DIR/omnidesk-${LABEL}-${STAMP}.sql.gz"

if [ "$DRY_RUN" -eq 1 ]; then
    printf '[DRY-RUN] 标签: %s\n' "$LABEL"
    printf '[DRY-RUN] 目标: %s\n' "$OUT_FILE"
    if [ -f "$COMPOSE_FILE" ]; then
        DB_USER="$(grep -m1 '^POSTGRES_USER=' "$COMPOSE_ENV" | cut -d= -f2-)"
        DB_NAME="$(grep -m1 '^POSTGRES_DB=' "$COMPOSE_ENV" | cut -d= -f2-)"
        printf '[DRY-RUN] 命令: docker compose -f %s --env-file %s exec -T db pg_dump -U %s -d %s | gzip > %s\n' \
            "$COMPOSE_FILE" "$COMPOSE_ENV" "$DB_USER" "$DB_NAME" "$OUT_FILE"
    fi
    exit 0
fi

[ -f "$COMPOSE_FILE" ] || die "找不到中间件 compose 文件: $COMPOSE_FILE(请先执行 install.sh)"

DB_USER="$(grep -m1 '^POSTGRES_USER=' "$COMPOSE_ENV" | cut -d= -f2-)"
DB_NAME="$(grep -m1 '^POSTGRES_DB=' "$COMPOSE_ENV" | cut -d= -f2-)"

mkdir -p "$OUTPUT_DIR"

log "开始备份数据库 → $OUT_FILE"
docker compose -f "$COMPOSE_FILE" --env-file "$COMPOSE_ENV" \
    exec -T db pg_dump -U "$DB_USER" -d "$DB_NAME" | gzip -9 > "$OUT_FILE"

size="$(stat -c %s "$OUT_FILE" 2>/dev/null || echo 0)"
if [ "$size" -le 1024 ]; then
    die "备份文件异常(仅 ${size} 字节),备份失败"
fi
gzip -t "$OUT_FILE" || die "备份文件 gzip 校验失败"

log "备份完成: $OUT_FILE($size 字节)"

mapfile -t old_files < <(ls -1t "$OUTPUT_DIR"/omnidesk-*.sql.gz 2>/dev/null | tail -n +$((KEEP + 1)))
for f in "${old_files[@]}"; do
    if [ -n "$f" ]; then
        rm -f "$f"
        log "清理旧备份: $(basename "$f")"
    fi
done

printf '%s\n' "$OUT_FILE"
