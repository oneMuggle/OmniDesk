#!/usr/bin/env bash
# test_deploy.sh — deploy.sh 升级流程单元测试(干跑模式)
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"

# 造一个最小离线包骨架(含 manifest)
BUNDLE="$SANDBOX/bundle"
mkdir -p "$BUNDLE"/app/backend "$BUNDLE"/app/frontend "$BUNDLE"/systemd \
         "$BUNDLE"/nginx "$BUNDLE"/env "$BUNDLE"/compose "$BUNDLE"/runtime
printf '1.1.0\n' > "$BUNDLE/app/VERSION"
cat > "$BUNDLE/app/MANIFEST.json" <<'JSON'
{
  "version": "1.1.0",
  "build_time": "2026-12-03T12:00:00Z",
  "backend_hash": "deadbeef",
  "frontend_hash": "cafebabe",
  "requires_migration": false
}
JSON

echo "== deploy.sh =="

# 1. 干跑模式成功
assert_ok "deploy: 干跑模式成功" \
    bash "$NATIVE_DIR/scripts/deploy.sh" \
        --version 1.1.0 --bundle-dir "$BUNDLE" --dry-run

out="$(bash "$NATIVE_DIR/scripts/deploy.sh" \
    --version 1.1.0 --bundle-dir "$BUNDLE" --dry-run 2>&1)"

# 2. 14 个步骤标题齐全
assert_contains "$out" "[STEP 1/14] 升级前预检"     "deploy: 步骤 1"
assert_contains "$out" "[STEP 2/14] 校验离线包"     "deploy: 步骤 2"
assert_contains "$out" "[STEP 3/14] 数据库备份"     "deploy: 步骤 3"
assert_contains "$out" "[STEP 4/14] 解包新版本"     "deploy: 步骤 4"
assert_contains "$out" "[STEP 5/14] 迁移预检查"    "deploy: 步骤 5"
assert_contains "$out" "[STEP 6/14] 安全停服"       "deploy: 步骤 6"
assert_contains "$out" "[STEP 7/14] 切换 current 软链" "deploy: 步骤 7"
assert_contains "$out" "[STEP 8/14] 冻结旧版本目录" "deploy: 步骤 8"
assert_contains "$out" "[STEP 9/14] 执行数据库迁移" "deploy: 步骤 9"
assert_contains "$out" "[STEP 10/14] 启动服务"     "deploy: 步骤 10"
assert_contains "$out" "[STEP 11/14] 健康检查"     "deploy: 步骤 11"
assert_contains "$out" "[STEP 12/14] 冒烟验证"     "deploy: 步骤 12"
assert_contains "$out" "[STEP 13/14] 清理旧版本"   "deploy: 步骤 13"
assert_contains "$out" "[STEP 14/14] 完成"         "deploy: 步骤 14"

# 3. 步骤序号严格递增
prev=0
ok=1
while IFS= read -r line; do
    idx="$(printf '%s' "$line" | sed -n 's/^\[STEP \([0-9]\+\)\/14\].*/\1/p')"
    if [ -n "$idx" ]; then
        if [ "$idx" -le "$prev" ]; then ok=0; fi
        prev="$idx"
    fi
done <<< "$out"
assert_equals "1" "$ok" "deploy: 步骤序号严格递增"

# 4. 干跑不创建版本目录
if [ -d "$OMNIDESK_ROOT/versions/1.1.0" ]; then
    _assert_fail "deploy: 干跑不创建版本目录"
else
    _assert_pass "deploy: 干跑不创建版本目录"
fi

# 5. 缺 --version 失败
assert_fails "deploy: 缺 --version 时失败" \
    bash "$NATIVE_DIR/scripts/deploy.sh" --bundle-dir "$BUNDLE" --dry-run

# 6. 离线包结构非法时报错
BAD_BUNDLE="$SANDBOX/bad-bundle"
mkdir -p "$BAD_BUNDLE"
assert_fails "deploy: 离线包缺少 app/backend 时失败" \
    bash "$NATIVE_DIR/scripts/deploy.sh" \
        --version 1.1.0 --bundle-dir "$BAD_BUNDLE" --dry-run

print_test_summary
