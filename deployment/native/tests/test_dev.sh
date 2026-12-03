#!/usr/bin/env bash
# test_dev.sh — dev.sh 单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

echo "== dev.sh =="

# 1. --help 可用
assert_ok "dev: --help 正常退出" bash "$NATIVE_DIR/scripts/dev.sh" --help

# 2. 干跑输出包含三条命令
out="$(bash "$NATIVE_DIR/scripts/dev.sh" --dry-run 2>&1)"
assert_contains "$out" "gunicorn" "dev: 干跑输出包含 gunicorn"
assert_contains "$out" "celery" "dev: 干跑输出包含 celery"
assert_contains "$out" "worker" "dev: 干跑输出包含 worker"
assert_contains "$out" "beat" "dev: 干跑输出包含 beat"

# 3. --backend-only 只出 gunicorn
out_be="$(bash "$NATIVE_DIR/scripts/dev.sh" --dry-run --backend-only 2>&1)"
assert_contains "$out_be" "gunicorn" "dev: backend-only 输出 gunicorn"
assert_not_contains "$out_be" "celery" "dev: backend-only 不输出 celery"

# 4. --worker-only 只出 worker
out_wo="$(bash "$NATIVE_DIR/scripts/dev.sh" --dry-run --worker-only 2>&1)"
assert_contains "$out_wo" "worker" "dev: worker-only 输出 worker"
assert_not_contains "$out_wo" "gunicorn" "dev: worker-only 不输出 gunicorn"

# 5. --port 生效
out_p="$(bash "$NATIVE_DIR/scripts/dev.sh" --dry-run --port 9123 2>&1)"
assert_contains "$out_p" "9123" "dev: --port 端口生效"

# 6. 未知参数报错
assert_fails "dev: 未知参数被拒绝" bash "$NATIVE_DIR/scripts/dev.sh" --nope

# 7. backend-only 与 worker-only 互斥
assert_fails "dev: backend-only 与 worker-only 互斥" \
    bash "$NATIVE_DIR/scripts/dev.sh" --dry-run --backend-only --worker-only

# 8. --port 缺值报错
assert_fails "dev: --port 缺值被拒绝" bash "$NATIVE_DIR/scripts/dev.sh" --dry-run --port

# 9. 路径按 OMNIDESK_ROOT 解析
mkdir -p "$SANDBOX/versions/1.0.0/backend"
ln -sfn "$SANDBOX/versions/1.0.0" "$SANDBOX/current"
out_root="$(OMNIDESK_ROOT="$SANDBOX" bash "$NATIVE_DIR/scripts/dev.sh" --dry-run 2>&1)"
assert_contains "$out_root" "$SANDBOX/current/backend" "dev: 干跑按 OMNIDESK_ROOT 解析后端目录"
assert_contains "$out_root" "$SANDBOX/shared/venv/bin/python" "dev: 干跑按 OMNIDESK_ROOT 解析解释器"

print_test_summary
