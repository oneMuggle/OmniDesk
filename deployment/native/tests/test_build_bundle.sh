#!/usr/bin/env bash
# test_build_bundle.sh — build_native_bundle.sh 单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

echo "== build_native_bundle.sh =="

# 1. --help 可用
assert_ok "build: --help 正常退出" bash "$NATIVE_DIR/build_native_bundle.sh" --help

# 2. 阶段标题在 --dry-run 中完整出现
out="$(bash "$NATIVE_DIR/build_native_bundle.sh" --dry-run --output-dir "$SANDBOX/dist" 2>&1)"
assert_contains "$out" "[STAGE 1/6] 准备构建目录" "build: 阶段 1"
assert_contains "$out" "[STAGE 2/6] 收集后端源码" "build: 阶段 2"
assert_contains "$out" "[STAGE 3/6] 构建前端" "build: 阶段 3"
assert_contains "$out" "[STAGE 4/6] 收集运行时" "build: 阶段 4"
assert_contains "$out" "[STAGE 5/6] 组装配置" "build: 阶段 5"
assert_contains "$out" "[STAGE 6/6] 打包与清单" "build: 阶段 6"

# 3. 干跑不产出任何文件
if [ -d "$SANDBOX/dist" ]; then
    _assert_fail "build: 干跑不产生产物目录"
else
    _assert_pass "build: 干跑不产生产物目录"
fi

# 4. 渠道名非法时报错
assert_fails "build: 非法渠道被拒绝" \
    bash "$NATIVE_DIR/build_native_bundle.sh" --dry-run --channel bogus --output-dir "$SANDBOX/dist"

# 5. stable 渠道产物名不带 channel 前缀
assert_contains "$out" "/omnidesk-offline-v" "build: stable 渠道包名无 channel 前缀"

# 6. 非 stable 渠道产物名带 channel 前缀
out_rc="$(bash "$NATIVE_DIR/build_native_bundle.sh" --dry-run --channel rc \
          --output-dir "$SANDBOX/dist" 2>&1)"
assert_contains "$out_rc" "/omnidesk-offline-rc-v" "build: rc 渠道包名带 channel 前缀"

print_test_summary
