#!/usr/bin/env bash
# test_helpers.sh — 原生部署脚本的极简 bash 测试框架
#
# 用法:
#   source "$(dirname "$0")/test_helpers.sh"
#   assert_equals "期望" "实际" "描述"
#   assert_symlink_to "/opt/omnidesk/current" "versions/1.0.0" "描述"
#   print_test_summary          # 有失败时退出码 1

TESTS_TOTAL=0
TESTS_FAILED=0

_assert_pass() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    printf '    ✓ %s\n' "$1"
}

_assert_fail() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf '    ✗ %s\n' "$1" >&2
}

assert_equals() {
    local expected="$1" actual="$2" desc="${3:-assert_equals}"
    if [ "$expected" = "$actual" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 期望 [$expected],实际 [$actual]"
    fi
}

assert_not_equals() {
    local unexpected="$1" actual="$2" desc="${3:-assert_not_equals}"
    if [ "$unexpected" != "$actual" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 不应等于 [$unexpected]"
    fi
}

assert_contains() {
    local haystack="$1" needle="$2" desc="${3:-assert_contains}"
    case "$haystack" in
        *"$needle"*) _assert_pass "$desc" ;;
        *)           _assert_fail "$desc — 未找到子串 [$needle]" ;;
    esac
}

assert_not_contains() {
    local haystack="$1" needle="$2" desc="${3:-assert_not_contains}"
    case "$haystack" in
        *"$needle"*) _assert_fail "$desc — 不应包含子串 [$needle]" ;;
        *)           _assert_pass "$desc" ;;
    esac
}

assert_file_exists() {
    local path="$1" desc="${2:-文件存在}"
    if [ -f "$path" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 文件不存在 [$path]"
    fi
}

assert_dir_exists() {
    local path="$1" desc="${2:-目录存在}"
    if [ -d "$path" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 目录不存在 [$path]"
    fi
}

assert_symlink_to() {
    local link="$1" expected_target="$2" desc="${3:-软链指向}"
    if [ ! -L "$link" ]; then
        _assert_fail "$desc — [$link] 不是软链"
        return
    fi
    local actual
    actual="$(readlink "$link")"
    if [ "$actual" = "$expected_target" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 期望 [$expected_target],实际 [$actual]"
    fi
}

# 命令在子 shell 中执行:被测脚本里的 exit 不会终止整个测试脚本
assert_ok() {
    local desc="$1"; shift
    if ( "$@" ) >/dev/null 2>&1; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 命令本应成功却失败: $*"
    fi
}

assert_fails() {
    local desc="$1"; shift
    if ( "$@" ) >/dev/null 2>&1; then
        _assert_fail "$desc — 命令本应失败却成功: $*"
    else
        _assert_pass "$desc"
    fi
}

print_test_summary() {
    echo ""
    echo "----------------------------------------"
    if [ "$TESTS_FAILED" -eq 0 ]; then
        printf '✅ 全部通过 (%d 项断言)\n' "$TESTS_TOTAL"
        return 0
    fi
    printf '❌ 失败 %d / %d 项断言\n' "$TESTS_FAILED" "$TESTS_TOTAL"
    return 1
}
