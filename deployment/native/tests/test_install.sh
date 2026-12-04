#!/usr/bin/env bash
# test_install.sh — install.sh 单元测试(干跑模式)
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"

# 造一个最小离线包骨架
BUNDLE="$SANDBOX/bundle"
mkdir -p "$BUNDLE"/app/backend "$BUNDLE"/app/frontend "$BUNDLE"/systemd \
         "$BUNDLE"/nginx "$BUNDLE"/env "$BUNDLE"/compose "$BUNDLE"/runtime
printf '1.0.0\n' > "$BUNDLE/app/VERSION"

echo "== install.sh =="

# 1. 干跑模式成功
assert_ok "install: 干跑模式成功" \
    bash "$NATIVE_DIR/scripts/install.sh" --dry-run --bundle-dir "$BUNDLE" --version 1.0.0

out="$(bash "$NATIVE_DIR/scripts/install.sh" --dry-run --bundle-dir "$BUNDLE" --version 1.0.0 2>&1)"

# 2. 12 个步骤标题齐全且有序
assert_contains "$out" "[STEP 1/12] 环境预检" "install: 步骤 1"
assert_contains "$out" "[STEP 2/12] 创建服务账号与目录骨架" "install: 步骤 2"
assert_contains "$out" "[STEP 3/12] 解包版本到 versions 目录" "install: 步骤 3"
assert_contains "$out" "[STEP 4/12] 安装共享运行时" "install: 步骤 4"
assert_contains "$out" "[STEP 5/12] 渲染两份 env" "install: 步骤 5"
assert_contains "$out" "[STEP 6/12] 准备共享数据目录" "install: 步骤 6"
assert_contains "$out" "[STEP 7/12] 安装 systemd unit" "install: 步骤 7"
assert_contains "$out" "[STEP 8/12] 安装 nginx 站点配置" "install: 步骤 8"
assert_contains "$out" "[STEP 9/12] 启动中间件" "install: 步骤 9"
assert_contains "$out" "[STEP 10/12] 执行数据库迁移与静态收集" "install: 步骤 10"
assert_contains "$out" "[STEP 11/12] 启动三个服务" "install: 步骤 11"
assert_contains "$out" "[STEP 12/12] 冒烟测试" "install: 步骤 12"

# 3. 步骤顺序递增
prev=0
ok=1
while IFS= read -r line; do
    idx="$(printf '%s' "$line" | sed -n 's/^\[STEP \([0-9]\+\)\/12\].*/\1/p')"
    if [ -n "$idx" ]; then
        if [ "$idx" -le "$prev" ]; then ok=0; fi
        prev="$idx"
    fi
done <<< "$out"
assert_equals "1" "$ok" "install: 步骤序号严格递增"

# 4. 干跑模式不改系统
assert_not_contains "$out" "已创建系统用户" "install: 干跑不执行实际动作"
if [ -d "$OMNIDESK_ROOT/versions" ]; then
    _assert_fail "install: 干跑不创建版本目录"
else
    _assert_pass "install: 干跑不创建版本目录"
fi

# 5. 缺 --version 报错
assert_fails "install: 缺 --version 时失败" \
    bash "$NATIVE_DIR/scripts/install.sh" --dry-run --bundle-dir "$BUNDLE"

# 6. 离线包结构非法时报错
BAD_BUNDLE="$SANDBOX/bad-bundle"
mkdir -p "$BAD_BUNDLE"
assert_fails "install: 离线包缺少 app/backend 时失败" \
    bash "$NATIVE_DIR/scripts/install.sh" --dry-run --bundle-dir "$BAD_BUNDLE" --version 1.0.0

print_test_summary
