#!/usr/bin/env bash
# test_rollback.sh — rollback.sh 单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT/versions/1.0.0" "$OMNIDESK_ROOT/versions/1.1.0"
mkdir -p "$OMNIDESK_ROOT/shared/runtime"
ln -sfn "$OMNIDESK_ROOT/versions/1.1.0" "$OMNIDESK_ROOT/current"

echo "== rollback.sh =="

# 1. 没有状态文件时拒绝回滚(不知道回滚到哪)
assert_fails "rollback: 无状态文件时失败" \
    bash "$NATIVE_DIR/scripts/rollback.sh" --dry-run

# 2. 状态文件存在时切回 source_version
cat > "$OMNIDESK_ROOT/shared/runtime/upgrade_state.json" <<'JSON'
{
  "upgrade_id": "test-001",
  "source_version": "1.0.0",
  "target_version": "1.1.0",
  "channel": "rc",
  "state": "HEALTH_CHECK",
  "backup_dir": "/opt/omnidesk/shared/backups",
  "updated_at": "2026-12-03T00:00:00Z"
}
JSON

out="$(bash "$NATIVE_DIR/scripts/rollback.sh" --dry-run 2>&1)"
assert_contains "$out" "1.0.0" "rollback: 目标为 source_version"

# 3. 干跑不真正切换软链
assert_symlink_to "$OMNIDESK_ROOT/current" "$OMNIDESK_ROOT/versions/1.1.0" \
    "rollback: 干跑不切换软链"

print_test_summary
