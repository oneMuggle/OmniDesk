#!/usr/bin/env bash
# test_upgrade_state.sh — 升级状态机单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT/shared/runtime"

# upgrade_state.sh 是库:被 source 后不修改 shell 选项
source "$NATIVE_DIR/scripts/upgrade_state.sh"

echo "== upgrade_state.sh =="

# 1. begin 写入初始状态与状态文件
upgrade_begin "1.0.0" "1.1.0" "rc" >/dev/null 2>&1
assert_equals "INIT" "$(upgrade_state_read)" "state: 初始状态为 INIT"
assert_file_exists "$(upgrade_state_path)" "state: 状态文件已创建"

# 2. 状态文件含全部必需字段
assert_ok "state: 状态文件字段完整" python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
for k in ('upgrade_id', 'source_version', 'target_version', 'channel',
          'state', 'backup_dir', 'updated_at'):
    assert k in d, k
assert d['source_version'] == '1.0.0', d
assert d['target_version'] == '1.1.0', d
assert d['channel'] == 'rc', d
" "$(upgrade_state_path)"

# 3. 合法迁移
upgrade_transition "PREFLIGHT" >/dev/null 2>&1
assert_equals "PREFLIGHT" "$(upgrade_state_read)" "state: 合法迁移成功"

# 4. 非法迁移被拒绝,且状态不变
assert_fails "state: 非法迁移被拒绝" upgrade_transition "COMPLETED"
assert_equals "PREFLIGHT" "$(upgrade_state_read)" "state: 非法迁移后状态不变"

# 5. 并发升级被锁挡住
assert_fails "state: 并发升级被拒绝" acquire_upgrade_lock

# 6. 释放锁
release_upgrade_lock >/dev/null 2>&1
if [ -d "$OMNIDESK_ROOT/shared/runtime/upgrade.lock" ]; then
    _assert_fail "state: 释放后锁目录消失"
else
    _assert_pass "state: 释放后锁目录消失"
fi

# 7. 释放锁有 pid 守卫:别人的锁不能被误删
mkdir -p "$OMNIDESK_ROOT/shared/runtime/upgrade.lock"
echo 999999 > "$OMNIDESK_ROOT/shared/runtime/upgrade.lock/pid"
release_upgrade_lock >/dev/null 2>&1
if [ -d "$OMNIDESK_ROOT/shared/runtime/upgrade.lock" ]; then
    _assert_pass "state: 不释放他人持有的锁"
else
    _assert_fail "state: 不释放他人持有的锁"
fi
rm -rf "$OMNIDESK_ROOT/shared/runtime/upgrade.lock"

# 8. 中间态残留检测
upgrade_transition "BACKUP" >/dev/null 2>&1
upgrade_transition "UNPACK" >/dev/null 2>&1
assert_fails "state: 中间态残留时拒绝继续" assert_no_existing_safe_stop

print_test_summary
