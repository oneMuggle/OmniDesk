#!/usr/bin/env bash
# test_status.sh — status.sh 单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT/versions/1.0.0"
ln -sfn "$OMNIDESK_ROOT/versions/1.0.0" "$OMNIDESK_ROOT/current"

echo "== status.sh =="

# 1. --json 输出合法 JSON
out="$(bash "$NATIVE_DIR/scripts/status.sh" --json 2>/dev/null || true)"
assert_ok "status: --json 输出合法 JSON" \
    python3 -c "import json,sys; json.load(sys.stdin)" <<< "$out"

# 2. JSON 必需字段齐全
assert_ok "status: JSON 字段齐全" python3 -c "
import json, sys
d = json.load(sys.stdin)
for k in ('current_version', 'omnidesk_root', 'upgrade_state', 'services', 'http_code'):
    assert k in d, k
assert set(d['services']) == {'omnidesk-backend', 'omnidesk-worker', 'omnidesk-beat'}, d['services']
" <<< "$out"

# 3. 服务状态值不含换行(systemctl is-active 自己会打印,不能再兜底打印一次)
assert_ok "status: 服务状态值无重复换行" python3 -c "
import json, sys
d = json.load(sys.stdin)
for name, st in d['services'].items():
    assert '\n' not in st, (name, repr(st))
" <<< "$out"

# 4. 读到 current 软链指向的版本
assert_ok "status: current_version 正确" python3 -c "
import json, sys
d = json.load(sys.stdin)
assert d['current_version'] == '1.0.0', d['current_version']
" <<< "$out"

# 5. 人类可读输出包含关键段落
text="$(bash "$NATIVE_DIR/scripts/status.sh" 2>/dev/null || true)"
assert_contains "$text" "OmniDesk 原生部署状态" "status: 人类可读标题"
assert_contains "$text" "1.0.0"                 "status: 人类可读含当前版本"

print_test_summary
