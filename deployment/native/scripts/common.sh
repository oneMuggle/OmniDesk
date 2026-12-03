#!/usr/bin/env bash
# common.sh — 原生部署链路公共函数库
#
# 被 deploy.sh / rollback.sh / status.sh / doctor.sh / install.sh / backup.sh
# 共同 source。用法:
#
#   set -euo pipefail
#   source "$(dirname "${BASH_SOURCE[0]}")/common.sh"
#
# 注意:本文件是库,**不修改 shell 选项**(set -e / set -u),由入口脚本自行设置。
# 注意:所有路径惰性求值(omnidesk_path),因为入口脚本可能在 source 之后
#       才设置 OMNIDESK_ROOT(测试用沙箱目录时尤其重要)。

# 允许在 source 前后设置;缺省 /opt/omnidesk
: "${OMNIDESK_ROOT:=/opt/omnidesk}"

# 需要管理的 systemd 服务(空格分隔)
: "${OMNIDESK_SERVICES:=omnidesk-backend omnidesk-worker omnidesk-beat}"

# ─── 路径解析(惰性) ───────────────────────────────────────
# omnidesk_path <key>
#   root|versions|current|shared|venv|node|env|media|runtime|backups
omnidesk_path() {
    case "$1" in
        root)     echo "$OMNIDESK_ROOT" ;;
        versions) echo "$OMNIDESK_ROOT/versions" ;;
        current)  echo "$OMNIDESK_ROOT/current" ;;
        shared)   echo "$OMNIDESK_ROOT/shared" ;;
        venv)     echo "$OMNIDESK_ROOT/shared/venv" ;;
        node)     echo "$OMNIDESK_ROOT/shared/node" ;;
        env)      echo "$OMNIDESK_ROOT/shared/env/omnidesk.env" ;;
        media)    echo "$OMNIDESK_ROOT/shared/media" ;;
        runtime)  echo "$OMNIDESK_ROOT/shared/runtime" ;;
        backups)  echo "$OMNIDESK_ROOT/shared/backups" ;;
        *)        echo "[ERROR] 未知路径键: $1" >&2; return 1 ;;
    esac
}

# ─── 日志 ─────────────────────────────────────────────────
log()  { printf '[%s] %s\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')" "$*"; }
warn() { printf '[WARN] %s\n' "$*" >&2; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }

# ─── 版本 / 软链 ───────────────────────────────────────────
# current_version — 打印 current 软链指向的版本目录名;不存在时打印空串
current_version() {
    local link
    link="$(omnidesk_path current)"
    [ -L "$link" ] || return 0
    local target
    target="$(readlink -f "$link" 2>/dev/null || true)"
    [ -n "$target" ] || return 0
    basename "$target"
}

# switch_current <version> — 原子替换 current 软链
# 必须先写临时软链再 mv -T 覆盖:直接 ln -sfn 到已存在的软链会先 unlink
# 再 symlink,中间存在软链悬空窗口。
switch_current() {
    local version="$1"
    local target
    target="$(omnidesk_path versions)/$version"
    [ -d "$target" ] || die "版本目录不存在: $target"

    local root tmp
    root="$(omnidesk_path root)"
    tmp="$root/current.tmp.$$"
    ln -sfn "versions/$version" "$tmp"
    mv -Tf "$tmp" "$root/current"
}

# freeze_version_dir <version> — 冻结旧版本目录,打印新目录名
# 现场改动留在冻结目录里,不会被下次升级删掉。
freeze_version_dir() {
    local version="$1"
    local src dst stamp
    src="$(omnidesk_path versions)/$version"
    [ -d "$src" ] || die "版本目录不存在: $src"
    stamp="$(date -u +%Y%m%dT%H%M%SZ)"
    dst="$(omnidesk_path versions)/${version}-frozen-${stamp}"
    mv "$src" "$dst"
    echo "$dst"
}

# ─── systemd 服务 ──────────────────────────────────────────
services_active() {
    local svc
    for svc in $OMNIDESK_SERVICES; do
        systemctl is-active --quiet "$svc" || return 1
    done
    return 0
}

restart_services() {
    systemctl restart $OMNIDESK_SERVICES
}

# ─── env 单键读取 ───────────────────────────────────────────
# env_get <key> —— 从已渲染的 systemd env 里取单个值。
# 不 source 整个 env 文件:值里含空格/引号时 source 会被误解析。
env_get() {
    local file key
    file="$(omnidesk_path env)"
    key="$1"
    if [ ! -f "$file" ]; then
        return 0
    fi
    grep -m1 "^${key}=" "$file" 2>/dev/null | cut -d= -f2- || true
}
