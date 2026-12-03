#!/usr/bin/env bash
# test_common.sh — common.sh 公共函数单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

# shellcheck source=../test_helpers.sh
source "$NATIVE_DIR/test_helpers.sh"
# shellcheck source=../scripts/common.sh
source "$NATIVE_DIR/scripts/common.sh"

# 用临时目录当沙箱,避免污染真实 /opt/omnidesk
SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT
export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT/versions"

echo "== common.sh =="

# 1. 路径解析:OMNIDESK_ROOT 改动后立即生效(惰性求值)
assert_equals "$SANDBOX/omnidesk/versions" "$(omnidesk_path versions)" "omnidesk_path: versions"
assert_equals "$SANDBOX/omnidesk/shared/venv" "$(omnidesk_path venv)" "omnidesk_path: venv"
assert_equals "$SANDBOX/omnidesk/shared/env/omnidesk.env" "$(omnidesk_path env)" "omnidesk_path: env"

# 2. 无 current 软链时 current_version 返回空
assert_equals "" "$(current_version)" "current_version: 无软链返回空串"

# 3. switch_current 建立软链
mkdir -p "$OMNIDESK_ROOT/versions/1.0.0"
switch_current "1.0.0"
assert_symlink_to "$OMNIDESK_ROOT/current" "versions/1.0.0" "switch_current: 软链指向新版本"
assert_equals "1.0.0" "$(current_version)" "current_version: 读到版本号"

# 4. 二次切换
mkdir -p "$OMNIDESK_ROOT/versions/1.1.0"
switch_current "1.1.0"
assert_symlink_to "$OMNIDESK_ROOT/current" "versions/1.1.0" "switch_current: 二次切换生效"
assert_equals "1.1.0" "$(current_version)" "current_version: 读到新版本号"

# 5. 目标目录不存在 → 报错退出(子 shell 内执行,exit 不影响主脚本)
assert_fails "switch_current: 目标目录不存在时失败" switch_current "9.9.9"

# 6. 冻结目录:改名成功且带 frozen-时间戳后缀
frozen="$(freeze_version_dir "1.0.0")"
assert_dir_exists "$frozen" "freeze_version_dir: 冻结目录存在"
assert_not_equals "" "$frozen" "freeze_version_dir: 返回新目录名"
case "$frozen" in
    *"-frozen-"*) _assert_pass "freeze_version_dir: 目录名含 frozen- 后缀" ;;
    *)            _assert_fail "freeze_version_dir: 目录名格式不符 [$frozen]" ;;
esac
if [ -d "$OMNIDESK_ROOT/versions/1.0.0" ]; then
    _assert_fail "freeze_version_dir: 原目录应已被移走"
else
    _assert_pass "freeze_version_dir: 原目录已被移走"
fi

# 7. 冻结目录不存在 → 失败
assert_fails "freeze_version_dir: 目录不存在时失败" freeze_version_dir "8.8.8"

print_test_summary
