#!/usr/bin/env bash
# test_backup.sh — backup.sh 单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT/shared/backups"

echo "== backup.sh =="

# 1. --help 可用
assert_ok "backup: --help 正常退出" bash "$NATIVE_DIR/scripts/backup.sh" --help

# 2. 干跑模式不需要 compose 文件,但必须能打印计划
out="$(bash "$NATIVE_DIR/scripts/backup.sh" --dry-run --output-dir "$SANDBOX/out" --label test 2>&1)"
assert_contains "$out" "test" "backup: 输出包含标签"
assert_contains "$out" "$SANDBOX/out" "backup: 输出包含目标目录"

# 3. 非干跑模式缺中间件 compose 文件时明确报错
assert_fails "backup: 缺少 compose 文件时失败" \
    bash "$NATIVE_DIR/scripts/backup.sh" --output-dir "$SANDBOX/out"

print_test_summary
