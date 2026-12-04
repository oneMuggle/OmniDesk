#!/usr/bin/env bash
# test_smoke.sh — smoke_native.sh 单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT/versions/1.0.0"
ln -sfn "$OMNIDESK_ROOT/versions/1.0.0" "$OMNIDESK_ROOT/current"

echo "== smoke_native.sh =="

# 1. --json 时输出合法 JSON,且检查项数量固定为 8
out="$(bash "$NATIVE_DIR/scripts/smoke_native.sh" --json 2>/dev/null || true)"
assert_ok "smoke: --json 输出合法 JSON" \
    python3 -c "import json,sys; json.load(sys.stdin)" <<< "$out"

assert_ok "smoke: 8 项检查" python3 -c "
import json, sys
d = json.load(sys.stdin)
assert len(d['checks']) == 8, len(d['checks'])
for c in d['checks']:
    assert c['id'] and c['name'] and c['message'], c
    assert c['state'] in ('pass', 'warn', 'fail'), c
assert d['summary']['total'] == 8, d['summary']
" <<< "$out"

# 2. 检查项 ID 齐全
for id in S01 S02 S03 S04 S05 S06 S07 S08; do
    assert_ok "smoke: 含检查项 $id" python3 -c "
import json, sys
d = json.load(sys.stdin)
assert any(c['id'] == sys.argv[1] for c in d['checks']), sys.argv[1]
" <<< "$out" "$id"
done

# 3. current 软链正常时 S01 必须 pass
assert_ok "smoke: S01 通过" python3 -c "
import json, sys
d = json.load(sys.stdin)
s01 = [c for c in d['checks'] if c['id'] == 'S01'][0]
assert s01['state'] == 'pass', s01
" <<< "$out"

print_test_summary
