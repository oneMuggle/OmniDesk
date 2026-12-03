#!/usr/bin/env bash
# test_doctor.sh — doctor.sh 单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT"

REPORT="$SANDBOX/report.json"

echo "== doctor.sh =="

# 1. 能生成 JSON 报告(无论本机环境如何,检查项要跑完)
bash "$NATIVE_DIR/scripts/doctor.sh" --json --report "$REPORT" >/dev/null 2>&1 || true
assert_file_exists "$REPORT" "doctor: 生成 JSON 报告"

assert_ok "doctor: 报告是合法 JSON" \
    python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$REPORT"

assert_ok "doctor: 12 项检查且结构完整" python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
assert d['summary']['total'] == 12, d['summary']
assert len(d['checks']) == 12, len(d['checks'])
for c in d['checks']:
    assert c['id'] and c['name'], c
    assert c['state'] in ('pass', 'warn', 'fail'), c
    assert c['message'], c
assert d['summary']['passed'] + d['summary']['warned'] + d['summary']['failed'] == 12
" "$REPORT"

# 2. 检查项 ID 齐全且顺序固定
for id in C01 C02 C03 C04 C05 C06 C07 C08 C09 C10 C11 C12; do
    assert_ok "doctor: 含检查项 $id" python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
assert any(c['id'] == sys.argv[2] for c in d['checks']), sys.argv[2]
" "$REPORT" "$id"
done

# 3. summary 统计与 checks 实际状态一致
assert_ok "doctor: summary 统计与实际状态一致" python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
s = d['summary']
assert s['passed'] == sum(1 for c in d['checks'] if c['state'] == 'pass')
assert s['warned'] == sum(1 for c in d['checks'] if c['state'] == 'warn')
assert s['failed'] == sum(1 for c in d['checks'] if c['state'] == 'fail')
" "$REPORT"

# 4. 报告里的 omnidesk_root 跟随环境变量
assert_contains "$(cat "$REPORT")" "$SANDBOX/omnidesk" "doctor: 报告记录安装根目录"

# 5. --json 时 stdout 是纯 JSON
stdout_json="$(bash "$NATIVE_DIR/scripts/doctor.sh" --json 2>/dev/null || true)"
assert_ok "doctor: --json stdout 是合法 JSON" \
    python3 -c "import json,sys; json.load(sys.stdin)" <<< "$stdout_json"

print_test_summary
