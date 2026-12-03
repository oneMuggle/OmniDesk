#!/usr/bin/env bash
# doctor.sh — 原生部署环境预检
#
# 输出人类可读的检查表;--report 可额外导出 JSON 报告。
# 退出码:有 fail 项 → 1;只有 warn 项 → 0。
#
# 注意:本脚本刻意不使用 `set -e` —— 单项检查失败必须继续跑完其余检查,
#       一次性把所有问题报给用户。

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

JSON_ONLY=0
REPORT_PATH=""

usage() {
    cat <<'USAGE'
用法: doctor.sh [--json] [--report <路径>]

  --json          stdout 只输出 JSON(默认输出人类可读检查表)
  --report <路径> 把 JSON 报告写到指定文件
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --json)   JSON_ONLY=1; shift ;;
        --report) REPORT_PATH="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

# ─── 检查结果收集 ─────────────────────────────────────────
CHECK_IDS=()
CHECK_NAMES=()
CHECK_STATES=()
CHECK_MESSAGES=()
CHECK_TOTAL=0
CHECK_PASSED=0
CHECK_WARNED=0
CHECK_FAILED=0

record() {
    local id="$1" name="$2" state="$3" message="$4"
    CHECK_IDS+=("$id")
    CHECK_NAMES+=("$name")
    CHECK_STATES+=("$state")
    CHECK_MESSAGES+=("$message")
    CHECK_TOTAL=$((CHECK_TOTAL + 1))
    case "$state" in
        pass) CHECK_PASSED=$((CHECK_PASSED + 1)) ;;
        warn) CHECK_WARNED=$((CHECK_WARNED + 1)) ;;
        fail) CHECK_FAILED=$((CHECK_FAILED + 1)) ;;
    esac
}

json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '
}

# ─── C01 安装根目录可写 ───────────────────────────────────
root="$(omnidesk_path root)"
if mkdir -p "$root" 2>/dev/null && [ -w "$root" ]; then
    record C01 "安装根目录可写" pass "$root 可写"
else
    record C01 "安装根目录可写" fail "$root 不可写(请用 root 执行 install.sh)"
fi

# ─── C02 systemd ──────────────────────────────────────────
if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then
    record C02 "systemd 可用" pass "systemctl 可用"
else
    record C02 "systemd 可用" fail "非 systemd 主机不受支持"
fi

# ─── C03 docker 可执行 ────────────────────────────────────
if command -v docker >/dev/null 2>&1; then
    record C03 "docker 可执行" pass "$(command -v docker)"
else
    record C03 "docker 可执行" fail "未找到 docker(中间件依赖 Docker)"
fi

# ─── C04 docker compose 插件 ──────────────────────────────
if docker compose version >/dev/null 2>&1; then
    record C04 "docker compose 插件" pass "$(docker compose version --short 2>/dev/null || echo 可用)"
else
    record C04 "docker compose 插件" fail "docker compose 插件不可用(需 Compose V2)"
fi

# ─── C05 docker daemon 运行中 ────────────────────────────
if docker info >/dev/null 2>&1; then
    record C05 "docker daemon 运行中" pass "daemon 可访问"
else
    record C05 "docker daemon 运行中" fail "daemon 未运行(试试 systemctl start docker)"
fi

# ─── C06 glibc >= 2.28 ───────────────────────────────────
glibc_ver="$(ldd --version 2>/dev/null | head -n1 | grep -oE '[0-9]+\.[0-9]+$' | head -n1)"
if [ -z "$glibc_ver" ]; then
    record C06 "glibc 版本" warn "无法探测 glibc 版本,请人工确认 ≥ 2.28"
elif [ "$(printf '2.28\n%s\n' "$glibc_ver" | sort -V | head -n1)" = "2.28" ]; then
    record C06 "glibc 版本" pass "glibc $glibc_ver ≥ 2.28"
else
    record C06 "glibc 版本" fail "glibc $glibc_ver < 2.28(Node 20 无法运行;CentOS 7 不受支持)"
fi

# ─── C07 nginx ────────────────────────────────────────────
if command -v nginx >/dev/null 2>&1; then
    record C07 "nginx 可执行" pass "$(command -v nginx)"
else
    record C07 "nginx 可执行" fail "未找到 nginx(宿主机反向代理)"
fi

# ─── C08 可用磁盘 ≥ 6GB ───────────────────────────────────
disk_probe="$(dirname "$root")"
while [ ! -d "$disk_probe" ] && [ "$disk_probe" != "/" ]; do
    disk_probe="$(dirname "$disk_probe")"
done
avail_kb="$(df -Pk "$disk_probe" 2>/dev/null | awk 'NR==2 {print $4}')"
if [ -z "$avail_kb" ]; then
    record C08 "可用磁盘" warn "无法探测磁盘空间,请人工确认 ≥ 6 GB"
elif [ "$avail_kb" -ge 6291456 ]; then
    record C08 "可用磁盘" pass "$((avail_kb / 1024 / 1024)) GB 可用"
else
    record C08 "可用磁盘" fail "仅 $((avail_kb / 1024 / 1024)) GB 可用,需 ≥ 6 GB(解包/venv/node_modules/build)"
fi

# ─── C09 pg_dump >= 14 ────────────────────────────────────
pgver="$(pg_dump --version 2>/dev/null | grep -oE '[0-9]+' | head -n1)"
if [ -z "$pgver" ]; then
    record C09 "pg_dump 版本" fail "未找到 pg_dump(备份命令依赖 postgresql-client)"
elif [ "$pgver" -ge 14 ]; then
    record C09 "pg_dump 版本" pass "pg_dump $pgver ≥ 14"
else
    record C09 "pg_dump 版本" fail "pg_dump $pgver < 14,需 postgresql-client-14 及以上"
fi

# ─── C10 端口空闲 ─────────────────────────────────────────
port_busy() {
    local p="$1"
    if command -v ss >/dev/null 2>&1; then
        ss -ltn "sport = :$p" 2>/dev/null | tail -n +2 | grep -q .
    elif command -v netstat >/dev/null 2>&1; then
        netstat -ltn 2>/dev/null | awk -v p=":$p\$" '$4 ~ p {found=1} END {exit found?0:1}'
    else
        return 1
    fi
}

http_port="${NGINX_HTTP_PORT:-80}"
busy_ports=""
for p in 5432 6379 "$http_port"; do
    if port_busy "$p"; then
        busy_ports="$busy_ports $p"
    fi
done
if [ -z "$busy_ports" ]; then
    record C10 "端口空闲" pass "5432 / 6379 / $http_port 均空闲"
else
    record C10 "端口空闲" fail "端口被占用:$busy_ports"
fi

# ─── C11 服务账号存在 ─────────────────────────────────────
if id omnidesk >/dev/null 2>&1; then
    record C11 "服务账号存在" pass "用户 omnidesk 已存在"
else
    record C11 "服务账号存在" warn "用户 omnidesk 不存在(install.sh 会创建)"
fi

# ─── C12 env 完整性 ───────────────────────────────────────
env_file="$(omnidesk_path env)"
compose_file="$OMNIDESK_ROOT/compose/.env.production"
env_read() {
    local file="$1" key="$2"
    [ -f "$file" ] || return 0
    grep -m1 "^${key}=" "$file" 2>/dev/null | cut -d= -f2- || true
}

if [ ! -f "$env_file" ]; then
    record C12 "env 完整性" warn "尚未生成 systemd env($env_file),install.sh 会自动渲染"
elif grep -qE '<CHANGE-TO-|<GENERATE-|<YOUR-' "$env_file" 2>/dev/null; then
    record C12 "env 完整性" fail "env 文件仍含占位符,请填写真实值后重试"
elif [ ! -f "$compose_file" ]; then
    record C12 "env 完整性" warn "compose env 不存在,跳过两份一致性比对"
else
    sys_pg="$(env_read "$env_file" POSTGRES_PASSWORD)"
    cmp_pg="$(env_read "$compose_file" POSTGRES_PASSWORD)"
    sys_rd="$(env_read "$env_file" REDIS_PASSWORD)"
    cmp_rd="$(env_read "$compose_file" REDIS_PASSWORD)"
    if [ "$sys_pg" != "$cmp_pg" ] || [ "$sys_rd" != "$cmp_rd" ]; then
        record C12 "env 完整性" fail "两份 env 的 POSTGRES_PASSWORD / REDIS_PASSWORD 不一致"
    else
        record C12 "env 完整性" pass "两份 env 密码一致"
    fi
fi

# ─── 输出 ─────────────────────────────────────────────────
json_report() {
    local i
    printf '{\n'
    printf '  "checked_at": "%s",\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    printf '  "omnidesk_root": "%s",\n' "$(json_escape "$(omnidesk_path root)")"
    printf '  "summary": {"total": %d, "passed": %d, "warned": %d, "failed": %d},\n' \
        "$CHECK_TOTAL" "$CHECK_PASSED" "$CHECK_WARNED" "$CHECK_FAILED"
    printf '  "checks": [\n'
    for i in $(seq 0 $((CHECK_TOTAL - 1))); do
        printf '    {"id": "%s", "name": "%s", "state": "%s", "message": "%s"}' \
            "$(json_escape "${CHECK_IDS[$i]}")" \
            "$(json_escape "${CHECK_NAMES[$i]}")" \
            "${CHECK_STATES[$i]}" \
            "$(json_escape "${CHECK_MESSAGES[$i]}")"
        if [ "$i" -lt $((CHECK_TOTAL - 1)) ]; then
            printf ',\n'
        else
            printf '\n'
        fi
    done
    printf '  ]\n}\n'
}

if [ -n "$REPORT_PATH" ]; then
    mkdir -p "$(dirname "$REPORT_PATH")"
    json_report > "$REPORT_PATH"
fi

if [ "$JSON_ONLY" -eq 1 ]; then
    json_report
else
    echo "=========================================="
    echo "  OmniDesk 原生部署环境预检"
    echo "  检查时间: $(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    echo "  安装根目录: $(omnidesk_path root)"
    echo "=========================================="
    echo ""
    i=0
    while [ "$i" -lt "$CHECK_TOTAL" ]; do
        state="${CHECK_STATES[$i]}"
        case "$state" in
            pass) label="PASS" ;;
            warn) label="WARN" ;;
            *)    label="FAIL" ;;
        esac
        printf '  [%-4s] %s %s\n' "$label" "${CHECK_IDS[$i]}" "${CHECK_NAMES[$i]}"
        printf '         %s\n' "${CHECK_MESSAGES[$i]}"
        i=$((i + 1))
    done
    echo ""
    echo "=========================================="
    printf '  汇总: %d 项检查 — 通过 %d / 警告 %d / 失败 %d\n' \
        "$CHECK_TOTAL" "$CHECK_PASSED" "$CHECK_WARNED" "$CHECK_FAILED"
    echo "=========================================="
fi

if [ "$CHECK_FAILED" -gt 0 ]; then
    exit 1
fi
exit 0
