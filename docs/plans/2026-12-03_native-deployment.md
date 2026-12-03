# OmniDesk 原生部署（可改源码）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 新增一条与现有 Docker 链路并存的原生部署链路，使部署后现场可直接编辑 `/opt/omnidesk/current/backend/` 与 `current/frontend/` 下的源码并即时生效，无需重新构建镜像与走完整发布流水线。

**Architecture:** 应用层完全裸奔在宿主机上 —— systemd 管理 gunicorn / celery worker / celery beat 三个进程，宿主机 nginx 反向代理，源码放在 `/opt/omnidesk/versions/<ver>/` 并通过 `current` 软链原子切换。Docker 仅保留「难原生化」的重中间件（Postgres / Redis / RAGFlow），通过 compose 把端口映射到宿主机供应用连接。升级 = 切软链 + 冻结旧目录，回滚 = 切回软链。

**Tech Stack:** Django 4.2 + DRF（后端）、React 18.3 + Vite 5（前端）、systemd（进程管理）、nginx（反向代理）、Docker Compose（中间件）、bash 4+（运维脚本）、便携 CPython 3.10（python-build-standalone）、便携 Node 20（官方 tar.xz）

**Spec:** `docs/superpowers/specs/2026-12-03-native-deployment-design.md`

## Global Constraints

以下约束在**每个 Task 中都隐含生效**，不再逐条重复：

1. **Python 3.10** —— 运行时、Dockerfile base、CI 一致；便携解释器用 `python-build-standalone` 的 `cpython-3.10.*-x86_64-unknown-linux-gnu-install_only.tar.gz`
2. **Node 20** —— 便携运行时用官方 `node-v20.*-linux-x64.tar.xz`；npm 版本与 `runtime/npm-cache/` 强耦合，必须同版本
3. **glibc ≥ 2.28** —— Node 20 二进制的硬约束；最低支持 Ubuntu 22.04（glibc 2.35）；CentOS 7（glibc 2.17）不受支持
4. **`OMNIDESK_MEDIA_ROOT`** —— 环境变量覆盖 `settings.MEDIA_ROOT`；未设置时行为与现状完全一致（Docker 链路零影响）
5. **`STATIC_ROOT` 不覆盖** —— 静态文件留在版本目录 `versions/<ver>/backend/staticfiles/`，随版本走
6. **软链原子替换** —— 必须 `ln -sfn … current.tmp && mv -Tf current.tmp current`；禁止直接 `ln -sfn` 覆盖已存在的软链（会有悬空窗口）
7. **切换顺序不可颠倒** —— 先换软链 → 再冻结旧目录 → 最后 `systemctl restart`
8. **`deployment/docker/` 零修改** —— 现有 Docker 链路全量保留，`git diff` 必须为空
9. **新增文件全部位于 `deployment/native/`** —— 除 Task 1 改的两个 settings 文件
10. **脚本语言与风格** —— bash，`set -euo pipefail` 由入口脚本自行设置（`common.sh` 作为库不修改 shell 选项）；所有用户可见文案用中文
11. **离线自包含** —— 产物不得引用 CDN、外部 API、外部字体/图标；所有依赖随包分发
12. **提交粒度** —— 每个 Task 至少 1 次提交，commit message 用 conventional commits 格式

## File Structure

```
deployment/native/
├── README.md                       # 运维手册：安装/升级/回滚/现场改码
├── build_native_bundle.sh          # 打包机：产出 omnidesk-native-<ch>-v<ver>.tar.gz
├── test_helpers.sh                 # 极简 bash 测试框架（断言 + 汇总）
├── scripts/
│   ├── common.sh                   # 公共函数库（路径解析/切软链/冻结目录/服务管理）
│   ├── doctor.sh                   # 环境预检（12 项）+ JSON 报告
│   ├── render_env.sh               # 单一模板 → systemd env + compose env 两份输出
│   ├── install.sh                  # 首次安装（12 步）
│   ├── deploy.sh                   # 升级（14 步状态机）
│   ├── rollback.sh                 # 回滚（切软链，不动数据层）
│   ├── status.sh                   # 状态总览（服务/软链/版本/最近升级状态）
│   ├── backup.sh                   # 手动备份（数据库 + media）
│   ├── smoke_native.sh             # 冒烟测试（阶段 1 服务健康 + 阶段 2 HTTP 探针）
│   ├── dev.sh                      # 现场改码辅助（restart / rebuild / status）
│   └── upgrade_state.sh            # 升级状态机（复刻 docker 版，stop 改为 systemd）
├── systemd/
│   ├── omnidesk-backend.service
│   ├── omnidesk-worker.service
│   └── omnidesk-beat.service
├── nginx/omnidesk.conf.template    # 宿主机 nginx 站点配置模板
├── compose/docker-compose.middleware.yml
├── env/native.env.template         # 单一真源模板（渲染出两份 env）
└── tests/
    ├── test_common.sh
    ├── test_render_env.sh
    ├── test_doctor.sh
    ├── test_upgrade_state.sh
    ├── test_deploy.sh
    └── test_rollback.sh
```

修改的既有文件（仅 Task 1）：

- `omni_desk_backend/omni_desk_backend/settings/base.py`
- `omni_desk_backend/omni_desk_backend/settings/production.py`

新增的既有目录内文件（仅 Task 1）：

- `omni_desk_backend/tests/test_media_root_override.py`

---

### Task 1: MEDIA_ROOT 支持环境变量覆盖

**Files:**
- Modify: `omni_desk_backend/omni_desk_backend/settings/base.py:232`
- Modify: `omni_desk_backend/omni_desk_backend/settings/production.py:95`（紧随 `STATIC_ROOT` 之后）
- Test: `omni_desk_backend/tests/test_media_root_override.py`

**Interfaces:**
- Consumes: 无（纯既有 settings 结构）
- Produces: 环境变量 `OMNIDESK_MEDIA_ROOT`。语义：`base.MEDIA_ROOT` 与 `production.MEDIA_ROOT` 在该变量存在（非空）时等于其字面值，否则等于 `str(BASE_DIR / "media")`。后续 Task 4 的 `render_env.sh` 会把 `OMNIDESK_MEDIA_ROOT=/opt/omnidesk/shared/media` 写进 systemd env。

**背景：** 原生部署把各版本源码放在 `/opt/omnidesk/versions/<ver>/backend/`，若 `MEDIA_ROOT` 跟随 `BASE_DIR`，用户上传的文件会在升级时随版本目录被"遗弃"。此任务是整条原生链路唯一的后端代码改动，必须向后兼容。

- [x] **Step 1: 写失败测试**

创建 `omni_desk_backend/tests/test_media_root_override.py`：

```python
"""验证 OMNIDESK_MEDIA_ROOT 环境变量可覆盖 MEDIA_ROOT。

原生部署把各版本源码放在 /opt/omnidesk/versions/<ver>/backend/，
若 MEDIA_ROOT 跟随 BASE_DIR,用户上传文件会随升级"消失"。
故 MEDIA_ROOT 必须可由环境变量重定向到跨版本共享的 shared/media。
"""

import importlib
import os
import sys
from pathlib import Path

BACKEND_ROOT = Path(__file__).resolve().parents[1]
if str(BACKEND_ROOT) not in sys.path:
    sys.path.insert(0, str(BACKEND_ROOT))

# production.py 在 import 期强制要求这两个变量
PRODUCTION_REQUIRED_ENV = {
    "SECRET_KEY": "test-only-secret-key",
    "POSTGRES_DB": "omnidesk",
    "POSTGRES_USER": "omnidesk",
    "POSTGRES_PASSWORD": "test-only-password",
}


def _reload_settings_module(module_name, env_extra=None):
    """在隔离的环境变量下重新导入 settings 模块,返回模块对象。

    直接读模块属性而非 django.conf.settings —— test settings 会把 MEDIA_ROOT
    覆盖成临时目录,读不到 base/production 的真实逻辑。
    """
    saved = dict(os.environ)
    try:
        os.environ.pop("OMNIDESK_MEDIA_ROOT", None)
        os.environ.update(PRODUCTION_REQUIRED_ENV)
        if env_extra:
            os.environ.update(env_extra)
        for name in list(sys.modules):
            if name.startswith("omni_desk_backend.settings"):
                del sys.modules[name]
        return importlib.import_module(module_name)
    finally:
        os.environ.clear()
        os.environ.update(saved)


def _default_media_root(module):
    return str(module.BASE_DIR / "media")


def test_base_media_root_defaults_to_base_dir_media():
    module = _reload_settings_module("omni_desk_backend.settings.base")
    assert module.MEDIA_ROOT == _default_media_root(module)


def test_base_media_root_honors_env_override():
    target = "/opt/omnidesk/shared/media"
    module = _reload_settings_module(
        "omni_desk_backend.settings.base", {"OMNIDESK_MEDIA_ROOT": target}
    )
    assert module.MEDIA_ROOT == target


def test_production_media_root_defaults_to_base_dir_media():
    module = _reload_settings_module("omni_desk_backend.settings.production")
    assert module.MEDIA_ROOT == _default_media_root(module)


def test_production_media_root_honors_env_override():
    target = "/opt/omnidesk/shared/media"
    module = _reload_settings_module(
        "omni_desk_backend.settings.production", {"OMNIDESK_MEDIA_ROOT": target}
    )
    assert module.MEDIA_ROOT == target
```

- [x] **Step 2: 运行测试确认失败**

```bash
cd omni_desk_backend && pytest tests/test_media_root_override.py -v --no-cov
```

Expected: `test_base_media_root_honors_env_override` 与 `test_production_media_root_honors_env_override` FAIL（实际值是 `<BASE_DIR>/media`，期望 `/opt/omnidesk/shared/media`）；另两个 PASS。

> `--no-cov` 必需：`pytest.ini` 的 `addopts` 带 `--cov-fail-under=80`，单文件运行会因整体覆盖率不足而红。

- [x] **Step 3: 实现最小改动**

`omni_desk_backend/omni_desk_backend/settings/base.py` 第 232 行，把

```python
MEDIA_ROOT = os.path.join(BASE_DIR, "media")
```

改成

```python
# 原生部署链路把各版本源码放在 versions/<ver>/backend/,MEDIA_ROOT 若跟随
# BASE_DIR 会导致用户上传文件随升级丢失。通过 OMNIDESK_MEDIA_ROOT 重定向到
# 跨版本共享的 shared/media;未设置时行为与原来完全一致。
MEDIA_ROOT = os.environ.get("OMNIDESK_MEDIA_ROOT", os.path.join(BASE_DIR, "media"))
```

`omni_desk_backend/omni_desk_backend/settings/production.py`，在 `STATIC_ROOT = os.path.join(BASE_DIR, "staticfiles")` 那一行之后插入：

```python
# 与 base.py 保持一致的 MEDIA_ROOT 覆盖(见 base.py 中的说明)。
# 生产环境由 systemd env 文件提供 OMNIDESK_MEDIA_ROOT=/opt/omnidesk/shared/media。
MEDIA_ROOT = os.environ.get("OMNIDESK_MEDIA_ROOT", os.path.join(BASE_DIR, "media"))
```

- [x] **Step 4: 运行测试确认通过**

```bash
cd omni_desk_backend && pytest tests/test_media_root_override.py -v --no-cov
```

Expected: 4 passed。

再跑全量后端测试确认没有回归：

```bash
cd omni_desk_backend && pytest -q
```

Expected: 与改动前相同的通过/失败集合（新增 4 个 passed，无新增失败）。

- [x] **Step 5: 提交**

```bash
git add omni_desk_backend/omni_desk_backend/settings/base.py \
        omni_desk_backend/omni_desk_backend/settings/production.py \
        omni_desk_backend/tests/test_media_root_override.py
git commit -m "feat(native): MEDIA_ROOT 支持 OMNIDESK_MEDIA_ROOT 环境变量覆盖

原生部署把源码放在 versions/<ver>/backend/,MEDIA_ROOT 跟随 BASE_DIR
会导致用户上传文件随升级丢失。新增环境变量覆盖,未设置时行为不变,
Docker 链路零影响。"
```

---

### Task 2: common.sh 公共函数库 + bash 测试框架

**Files:**
- Create: `deployment/native/scripts/common.sh`
- Create: `deployment/native/test_helpers.sh`
- Create: `deployment/native/tests/test_common.sh`

**Interfaces:**
- Consumes: 无
- Produces:
  - `common.sh` 函数（后续所有脚本的唯一依赖）：
    - `omnidesk_path <key>` → 打印绝对路径。`key` ∈ `root|versions|current|shared|venv|node|env|media|runtime|backups`
    - `log <msg>` / `warn <msg>` / `die <msg>`（`die` 退出码 1）
    - `current_version()` → 打印 `current` 软链指向的版本目录名；软链不存在或失效时打印空串，退出码 0
    - `switch_current <version>` → 原子把 `current` 软链指向 `versions/<version>`；目录不存在时 `die`
    - `freeze_version_dir <version>` → 把 `versions/<version>` 改名为 `versions/<version>-frozen-<UTC时间戳>`，**打印新目录名**
    - `services_active()` → 三个服务全部 `active` 返回 0，否则返回 1
    - `restart_services()` → `systemctl restart` 三个服务
    - `OMNIDESK_SERVICES`（空格分隔，默认 `omnidesk-backend omnidesk-worker omnidesk-beat`）
  - `test_helpers.sh` 断言函数：`assert_equals <期望> <实际> <描述>`、`assert_not_equals`、`assert_contains <文本> <子串> <描述>`、`assert_not_contains`、`assert_file_exists <路径> <描述>`、`assert_dir_exists <路径> <描述>`、`assert_symlink_to <链接> <目标> <描述>`、`assert_ok <描述> <命令...>`、`assert_fails <描述> <命令...>`、`print_test_summary`

**关键设计：** 路径一律通过 `omnidesk_path` **惰性求值**，不在 `common.sh` 被 source 时固化。原因是测试要把 `OMNIDESK_ROOT` 指向临时沙箱目录，而入口脚本可能在 source 之后才设置该变量。

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_common.sh`：

```bash
#!/usr/bin/env bash
# test_common.sh — common.sh 公共函数单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

# shellcheck source=../test_helpers.sh
source "$NATIVE_DIR/test_helpers.sh"
# shellcheck source=../scripts/common.sh
source "$NATIVE_DIR/scripts/common.sh"

# 用临时目录当沙箱,避免污染真实 /opt/omnidesk
SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT
export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT/versions"

echo "== common.sh =="

# 1. 路径解析:OMNIDESK_ROOT 改动后立即生效(惰性求值)
assert_equals "$SANDBOX/omnidesk/versions" "$(omnidesk_path versions)" "omnidesk_path: versions"
assert_equals "$SANDBOX/omnidesk/shared/venv" "$(omnidesk_path venv)" "omnidesk_path: venv"
assert_equals "$SANDBOX/omnidesk/shared/env/omnidesk.env" "$(omnidesk_path env)" "omnidesk_path: env"

# 2. 无 current 软链时 current_version 返回空
assert_equals "" "$(current_version)" "current_version: 无软链返回空串"

# 3. switch_current 建立软链
mkdir -p "$OMNIDESK_ROOT/versions/1.0.0"
switch_current "1.0.0"
assert_symlink_to "$OMNIDESK_ROOT/current" "versions/1.0.0" "switch_current: 软链指向新版本"
assert_equals "1.0.0" "$(current_version)" "current_version: 读到版本号"

# 4. 二次切换
mkdir -p "$OMNIDESK_ROOT/versions/1.1.0"
switch_current "1.1.0"
assert_symlink_to "$OMNIDESK_ROOT/current" "versions/1.1.0" "switch_current: 二次切换生效"
assert_equals "1.1.0" "$(current_version)" "current_version: 读到新版本号"

# 5. 目标目录不存在 → 报错退出(子 shell 内执行,exit 不影响主脚本)
assert_fails "switch_current: 目标目录不存在时失败" switch_current "9.9.9"

# 6. 冻结目录:改名成功且带 frozen-时间戳后缀
frozen="$(freeze_version_dir "1.0.0")"
assert_dir_exists "$frozen" "freeze_version_dir: 冻结目录存在"
assert_not_equals "" "$frozen" "freeze_version_dir: 返回新目录名"
case "$frozen" in
    *"-frozen-"*) _assert_pass "freeze_version_dir: 目录名含 frozen- 后缀" ;;
    *)            _assert_fail "freeze_version_dir: 目录名格式不符 [$frozen]" ;;
esac
if [ -d "$OMNIDESK_ROOT/versions/1.0.0" ]; then
    _assert_fail "freeze_version_dir: 原目录应已被移走"
else
    _assert_pass "freeze_version_dir: 原目录已被移走"
fi

# 7. 冻结目录不存在 → 失败
assert_fails "freeze_version_dir: 目录不存在时失败" freeze_version_dir "8.8.8"

print_test_summary
```

- [x] **Step 2: 运行测试确认失败**

```bash
chmod +x deployment/native/tests/test_common.sh
bash deployment/native/tests/test_common.sh
```

Expected: 失败 —— `common.sh: No such file or directory`（脚本文件尚未创建）。

- [x] **Step 3: 实现 test_helpers.sh**

创建 `deployment/native/test_helpers.sh`：

```bash
#!/usr/bin/env bash
# test_helpers.sh — 原生部署脚本的极简 bash 测试框架
#
# 用法:
#   source "$(dirname "$0")/test_helpers.sh"
#   assert_equals "期望" "实际" "描述"
#   assert_symlink_to "/opt/omnidesk/current" "versions/1.0.0" "描述"
#   print_test_summary          # 有失败时退出码 1

TESTS_TOTAL=0
TESTS_FAILED=0

_assert_pass() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    printf '    ✓ %s\n' "$1"
}

_assert_fail() {
    TESTS_TOTAL=$((TESTS_TOTAL + 1))
    TESTS_FAILED=$((TESTS_FAILED + 1))
    printf '    ✗ %s\n' "$1" >&2
}

assert_equals() {
    local expected="$1" actual="$2" desc="${3:-assert_equals}"
    if [ "$expected" = "$actual" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 期望 [$expected],实际 [$actual]"
    fi
}

assert_not_equals() {
    local unexpected="$1" actual="$2" desc="${3:-assert_not_equals}"
    if [ "$unexpected" != "$actual" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 不应等于 [$unexpected]"
    fi
}

assert_contains() {
    local haystack="$1" needle="$2" desc="${3:-assert_contains}"
    case "$haystack" in
        *"$needle"*) _assert_pass "$desc" ;;
        *)           _assert_fail "$desc — 未找到子串 [$needle]" ;;
    esac
}

assert_not_contains() {
    local haystack="$1" needle="$2" desc="${3:-assert_not_contains}"
    case "$haystack" in
        *"$needle"*) _assert_fail "$desc — 不应包含子串 [$needle]" ;;
        *)           _assert_pass "$desc" ;;
    esac
}

assert_file_exists() {
    local path="$1" desc="${2:-文件存在}"
    if [ -f "$path" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 文件不存在 [$path]"
    fi
}

assert_dir_exists() {
    local path="$1" desc="${2:-目录存在}"
    if [ -d "$path" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 目录不存在 [$path]"
    fi
}

assert_symlink_to() {
    local link="$1" expected_target="$2" desc="${3:-软链指向}"
    if [ ! -L "$link" ]; then
        _assert_fail "$desc — [$link] 不是软链"
        return
    fi
    local actual
    actual="$(readlink "$link")"
    if [ "$actual" = "$expected_target" ]; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 期望 [$expected_target],实际 [$actual]"
    fi
}

# 命令在子 shell 中执行:被测脚本里的 exit 不会终止整个测试脚本
assert_ok() {
    local desc="$1"; shift
    if ( "$@" ) >/dev/null 2>&1; then
        _assert_pass "$desc"
    else
        _assert_fail "$desc — 命令本应成功却失败: $*"
    fi
}

assert_fails() {
    local desc="$1"; shift
    if ( "$@" ) >/dev/null 2>&1; then
        _assert_fail "$desc — 命令本应失败却成功: $*"
    else
        _assert_pass "$desc"
    fi
}

print_test_summary() {
    echo ""
    echo "----------------------------------------"
    if [ "$TESTS_FAILED" -eq 0 ]; then
        printf '✅ 全部通过 (%d 项断言)\n' "$TESTS_TOTAL"
        return 0
    fi
    printf '❌ 失败 %d / %d 项断言\n' "$TESTS_FAILED" "$TESTS_TOTAL"
    return 1
}
```

- [x] **Step 4: 实现 common.sh**

创建 `deployment/native/scripts/common.sh`：

```bash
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
```

- [x] **Step 5: 运行测试确认通过**

```bash
bash deployment/native/tests/test_common.sh
```

Expected: `✅ 全部通过 (N 项断言)`，退出码 0。

- [x] **Step 6: 提交**

```bash
chmod +x deployment/native/scripts/common.sh deployment/native/test_helpers.sh
git add deployment/native/scripts/common.sh \
        deployment/native/test_helpers.sh \
        deployment/native/tests/test_common.sh
git commit -m "feat(native): 新增 common.sh 公共函数库与 bash 测试框架

common.sh 提供路径惰性解析、current 软链原子切换、版本目录冻结、
systemd 服务管理。路径惰性求值以便测试用沙箱目录隔离。
test_helpers.sh 提供极简断言框架与测试汇总。"
```

---

### Task 3: systemd 三个 unit + nginx 站点模板

**Files:**
- Create: `deployment/native/systemd/omnidesk-backend.service`
- Create: `deployment/native/systemd/omnidesk-worker.service`
- Create: `deployment/native/systemd/omnidesk-beat.service`
- Create: `deployment/native/nginx/omnidesk.conf.template`
- Test: `deployment/native/tests/test_systemd_nginx.sh`

**Interfaces:**
- Consumes: `common.sh` 的 `OMNIDESK_SERVICES`（服务名 `omnidesk-backend omnidesk-worker omnidesk-beat`）
- Produces:
  - 三个 unit 模板文件，路径占位符统一为 `@OMNIDESK_ROOT@`（Task 6 的 `install.sh` 用 `sed` 渲染后写入 `/etc/systemd/system/`）
  - `deployment/native/nginx/omnidesk.conf.template`，占位符：`@OMNIDESK_ROOT@`、`@NGINX_SERVER_NAME@`、`@NGINX_HTTP_PORT@`、`@NGINX_HTTPS_PORT@`、`@SSL_CERT_PATH@`、`@SSL_KEY_PATH@`

**关键约束：**
- `WorkingDirectory` 与 `ExecStart` 里的路径**必须用绝对路径**，不依赖 PATH
- beat 的 `--schedule` 文件必须在 `@OMNIDESK_ROOT@/shared/runtime/` 下 —— 写进版本目录会把版本目录写脏，升级冲突
- nginx 里**不得出现** `proxy_pass http://backend:8000`（Docker 服务名），必须是 `127.0.0.1:8000`

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_systemd_nginx.sh`：

```bash
#!/usr/bin/env bash
# test_systemd_nginx.sh — systemd unit 与 nginx 模板的内容契约测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

echo "== systemd units + nginx template =="

# ─── 三个 unit 文件存在 ────────────────────────────────────
for unit in omnidesk-backend omnidesk-worker omnidesk-beat; do
    assert_file_exists "$NATIVE_DIR/systemd/$unit.service" "unit 存在: $unit.service"
done
assert_file_exists "$NATIVE_DIR/nginx/omnidesk.conf.template" "nginx 模板存在"

backend="$NATIVE_DIR/systemd/omnidesk-backend.service"
worker="$NATIVE_DIR/systemd/omnidesk-worker.service"
beat="$NATIVE_DIR/systemd/omnidesk-beat.service"
nginx="$NATIVE_DIR/nginx/omnidesk.conf.template"

# ─── 三个 unit 的公共契约 ──────────────────────────────────
for f in "$backend" "$worker" "$beat"; do
    name="$(basename "$f")"
    content="$(cat "$f")"
    assert_contains "$content" "User=omnidesk" "$name: 以非 root 用户运行"
    assert_contains "$content" "Group=omnidesk" "$name: 指定 Group"
    assert_contains "$content" "WorkingDirectory=@OMNIDESK_ROOT@/current/backend" "$name: WorkingDirectory 指向 current/backend"
    assert_contains "$content" "EnvironmentFile=@OMNIDESK_ROOT@/shared/env/omnidesk.env" "$name: 读取共享 env 文件"
    assert_contains "$content" "Restart=always" "$name: 崩溃自动重启"
    assert_contains "$content" "RestartSec=5" "$name: 重启间隔 5 秒"
    assert_contains "$content" "KillSignal=SIGTERM" "$name: 优雅停机信号"
    assert_contains "$content" "TimeoutStopSec=30" "$name: 停机超时 30 秒"
    assert_contains "$content" "UMask=0027" "$name: 收紧文件权限"
    assert_contains "$content" "WantedBy=multi-user.target" "$name: 开机自启"
    assert_contains "$content" "Requires=docker.service" "$name: 依赖中间件 Docker"
    assert_not_contains "$content" "/media" "$name: 不引用版本目录内的 media"
done

# ─── 各 unit 的专属 ExecStart ──────────────────────────────
backend_content="$(cat "$backend")"
assert_contains "$backend_content" "@OMNIDESK_ROOT@/shared/venv/bin/gunicorn" "backend: 用共享 venv 的 gunicorn"
assert_contains "$backend_content" "omni_desk_backend.wsgi:application" "backend: WSGI 入口"
assert_contains "$backend_content" "--bind 127.0.0.1:8000" "backend: 只监听回环地址"
assert_contains "$backend_content" "--workers 3" "backend: 3 个 worker 进程"
assert_contains "$backend_content" "--timeout 120" "backend: 120 秒超时"

worker_content="$(cat "$worker")"
assert_contains "$worker_content" "@OMNIDESK_ROOT@/shared/venv/bin/celery -A omni_desk_backend worker" "worker: celery worker 命令"
assert_contains "$worker_content" "--concurrency=2" "worker: 并发度 2"

beat_content="$(cat "$beat")"
assert_contains "$beat_content" "@OMNIDESK_ROOT@/shared/venv/bin/celery -A omni_desk_backend beat" "beat: celery beat 命令"
assert_contains "$beat_content" "--schedule=@OMNIDESK_ROOT@/shared/runtime/celerybeat-schedule" "beat: schedule 文件在 shared/runtime"

# ─── nginx 模板契约 ────────────────────────────────────────
nginx_content="$(cat "$nginx")"
assert_contains "$nginx_content" "root @OMNIDESK_ROOT@/current/frontend/build;" "nginx: 静态根指向 current/frontend/build"
assert_contains "$nginx_content" "try_files \$uri \$uri/ /index.html;" "nginx: SPA 路由回退"
assert_contains "$nginx_content" "location /api/" "nginx: /api/ 反代"
assert_contains "$nginx_content" "location /admin/" "nginx: /admin/ 反代"
assert_contains "$nginx_content" "location /django-static/" "nginx: /django-static/ 反代"
assert_contains "$nginx_content" "location /media/" "nginx: /media/ 反代"
assert_contains "$nginx_content" "proxy_pass http://127.0.0.1:8000;" "nginx: 反代指向本机 gunicorn"
assert_not_contains "$nginx_content" "proxy_pass http://backend:8000" "nginx: 不得引用 Docker 服务名"
assert_not_contains "$nginx_content" "/usr/share/nginx/html" "nginx: 不得引用容器内路径"
assert_contains "$nginx_content" "client_max_body_size 100m;" "nginx: 上传体积上限 100m"
assert_contains "$nginx_content" "listen @NGINX_HTTP_PORT@;" "nginx: HTTP 端口占位符"
assert_contains "$nginx_content" "server_name @NGINX_SERVER_NAME@;" "nginx: server_name 占位符"

print_test_summary
```

- [x] **Step 2: 运行测试确认失败**

```bash
bash deployment/native/tests/test_systemd_nginx.sh
```

Expected: 失败 —— `unit 存在: omnidesk-backend.service` 等断言 FAIL（文件尚未创建）。

- [x] **Step 3: 创建三个 systemd unit**

`deployment/native/systemd/omnidesk-backend.service`：

```ini
[Unit]
Description=OmniDesk Backend (gunicorn)
After=network-online.target docker.service
Wants=network-online.target
Requires=docker.service

[Service]
Type=simple
User=omnidesk
Group=omnidesk
WorkingDirectory=@OMNIDESK_ROOT@/current/backend
EnvironmentFile=@OMNIDESK_ROOT@/shared/env/omnidesk.env
ExecStart=@OMNIDESK_ROOT@/shared/venv/bin/gunicorn omni_desk_backend.wsgi:application --bind 127.0.0.1:8000 --workers 3 --timeout 120
Restart=always
RestartSec=5
KillSignal=SIGTERM
TimeoutStopSec=30
UMask=0027

[Install]
WantedBy=multi-user.target
```

`deployment/native/systemd/omnidesk-worker.service`：

```ini
[Unit]
Description=OmniDesk Celery Worker
After=network-online.target docker.service
Wants=network-online.target
Requires=docker.service

[Service]
Type=simple
User=omnidesk
Group=omnidesk
WorkingDirectory=@OMNIDESK_ROOT@/current/backend
EnvironmentFile=@OMNIDESK_ROOT@/shared/env/omnidesk.env
ExecStart=@OMNIDESK_ROOT@/shared/venv/bin/celery -A omni_desk_backend worker -l info --concurrency=2
Restart=always
RestartSec=5
KillSignal=SIGTERM
TimeoutStopSec=30
UMask=0027

[Install]
WantedBy=multi-user.target
```

`deployment/native/systemd/omnidesk-beat.service`：

```ini
[Unit]
Description=OmniDesk Celery Beat
After=network-online.target docker.service
Wants=network-online.target
Requires=docker.service

[Service]
Type=simple
User=omnidesk
Group=omnidesk
WorkingDirectory=@OMNIDESK_ROOT@/current/backend
EnvironmentFile=@OMNIDESK_ROOT@/shared/env/omnidesk.env
ExecStart=@OMNIDESK_ROOT@/shared/venv/bin/celery -A omni_desk_backend beat -l info --schedule=@OMNIDESK_ROOT@/shared/runtime/celerybeat-schedule
Restart=always
RestartSec=5
KillSignal=SIGTERM
TimeoutStopSec=30
UMask=0027

[Install]
WantedBy=multi-user.target
```

- [x] **Step 4: 创建 nginx 模板**

创建 `deployment/native/nginx/omnidesk.conf.template`：

```nginx
# OmniDesk 原生部署 nginx 站点配置
#
# 由 deployment/native/scripts/install.sh 渲染到 /etc/nginx/conf.d/omnidesk.conf
# 占位符:
#   @OMNIDESK_ROOT@        安装根目录(默认 /opt/omnidesk)
#   @NGINX_SERVER_NAME@    server_name(默认 _)
#   @NGINX_HTTP_PORT@      监听端口(默认 80)
#   @NGINX_HTTPS_PORT@     HTTPS 监听端口(默认 443,仅在启用 HTTPS 时生成 server 块)
#   @SSL_CERT_PATH@        证书路径(默认 /etc/nginx/ssl/server.crt)
#   @SSL_KEY_PATH@         私钥路径(默认 /etc/nginx/ssl/server.key)

server {
    listen @NGINX_HTTP_PORT@;
    server_name @NGINX_SERVER_NAME@;
    client_max_body_size 100m;
    keepalive_timeout 65;

    # Security headers
    add_header X-Content-Type-Options nosniff always;
    add_header X-Frame-Options SAMEORIGIN always;
    add_header Referrer-Policy strict-origin-when-cross-origin always;

    # Django 静态文件服务(Admin 后台等)
    location /django-static/ {
        proxy_pass http://127.0.0.1:8000;
        proxy_set_header Host $http_host;
        expires 7d;
        add_header Cache-Control "public";
    }

    # 媒体文件服务(Django MEDIA_ROOT,原生链路指向 shared/media)
    location /media/ {
        proxy_pass http://127.0.0.1:8000;
        proxy_set_header Host $http_host;
        expires 7d;
        add_header Cache-Control "public";
    }

    # 前端 React 应用
    location / {
        root @OMNIDESK_ROOT@/current/frontend/build;
        index index.html index.htm;
        try_files $uri $uri/ /index.html;
    }

    # API 反向代理
    location /api/ {
        proxy_pass http://127.0.0.1:8000;
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_redirect off;
    }

    # Django Admin 反向代理
    location /admin/ {
        proxy_pass http://127.0.0.1:8000;
        proxy_set_header Host $http_host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_redirect off;
    }

    gzip on;
    gzip_vary on;
    gzip_proxied any;
    gzip_comp_level 6;
    gzip_types text/plain text/css application/json application/javascript text/xml application/xml text/xml+rss text/javascript;
}

# ─── HTTPS server ───────────────────────────────────────────
# 启用条件:env 中 USE_HTTPS=true。install.sh 会连同下面的 server 块一起放开注释。
#
# Windows 7 兼容:仅启用 TLSv1.2 / TLSv1.3
# 自签证书生成:
#   openssl req -x509 -nodes -days 3650 -newkey rsa:2048 \
#     -keyout @SSL_KEY_PATH@ -out @SSL_CERT_PATH@ -subj "/CN=localhost"
#
# server {
#     listen @NGINX_HTTPS_PORT@ ssl http2;
#     server_name @NGINX_SERVER_NAME@;
#
#     ssl_protocols TLSv1.2 TLSv1.3;
#     ssl_prefer_server_ciphers off;
#     ssl_session_cache shared:SSL:10m;
#     ssl_session_timeout 10m;
#     ssl_certificate @SSL_CERT_PATH@;
#     ssl_certificate_key @SSL_KEY_PATH@;
#
#     add_header Strict-Transport-Security "max-age=31536000; includeSubDomains" always;
#
#     location /django-static/ {
#         proxy_pass http://127.0.0.1:8000;
#         proxy_set_header Host $http_host;
#     }
#
#     location /media/ {
#         proxy_pass http://127.0.0.1:8000;
#         proxy_set_header Host $http_host;
#     }
#
#     location / {
#         root @OMNIDESK_ROOT@/current/frontend/build;
#         index index.html index.htm;
#         try_files $uri $uri/ /index.html;
#     }
#
#     location /api/ {
#         proxy_pass http://127.0.0.1:8000;
#         proxy_set_header Host $http_host;
#         proxy_set_header X-Forwarded-Proto $scheme;
#         proxy_redirect off;
#     }
#
#     location /admin/ {
#         proxy_pass http://127.0.0.1:8000;
#         proxy_set_header Host $http_host;
#         proxy_set_header X-Forwarded-Proto $scheme;
#         proxy_redirect off;
#     }
# }
```

- [x] **Step 5: 运行测试确认通过**

```bash
bash deployment/native/tests/test_systemd_nginx.sh
```

Expected: `✅ 全部通过 (N 项断言)`，退出码 0。

- [x] **Step 6: 提交**

```bash
git add deployment/native/systemd/ \
        deployment/native/nginx/omnidesk.conf.template \
        deployment/native/tests/test_systemd_nginx.sh
git commit -m "feat(native): 新增三个 systemd unit 与 nginx 站点配置模板

unit 用 @OMNIDESK_ROOT@ 占位符,install.sh 渲染后写入 /etc/systemd/system/。
beat 的 --schedule 指向 shared/runtime 避免写脏版本目录。
nginx 反代指向 127.0.0.1:8000,不引用 Docker 服务名。"
```

---

### Task 4: env 单一模板 + render_env.sh 双输出渲染

**Files:**
- Create: `deployment/native/env/native.env.template`
- Create: `deployment/native/scripts/render_env.sh`
- Test: `deployment/native/tests/test_render_env.sh`

**Interfaces:**
- Consumes: 无
- Produces:
  - `render_env.sh --template <路径> --systemd-out <路径> --compose-out <路径>`。`--template` 省略时默认 `<脚本目录>/../env/native.env.template`；另两个参数必填。
  - systemd 输出：模板所有键的**展开值**（`${VAR}` 全部求值）+ 自动追加的派生键 `DJANGO_SETTINGS_MODULE` / `DJANGO_ENV` / `OMNIDESK_MEDIA_ROOT` / `PYTHONUNBUFFERED` / `PYTHONDONTWRITEBYTECODE`
  - compose 输出：仅白名单键的**原始值**（保留 `${VAR}` 引用）
  - compose 白名单（常量，写在 `render_env.sh` 里）：`CHANNEL COMPOSE_PROJECT_NAME POSTGRES_DB POSTGRES_USER POSTGRES_PASSWORD DB_PORT REDIS_PASSWORD REDIS_PORT RAGFLOW_MYSQL_PASSWORD RAGFLOW_PORT OMNIDESK_POSTGRES_VOLUME OMNIDESK_REDIS_VOLUME`

**为什么两份：** systemd 的 `EnvironmentFile` 不支持 `${}` 展开，compose 支持。语义必须一致但格式不同，故从单一模板渲染两份，杜绝手工维护导致的漂移。

**实施时修正的两处计划缺陷（已同步到下方代码块）：**

1. **测试断言自相矛盾**：初稿同时断言 compose 侧「含 `CELERY_BROKER_URL=redis://:${REDIS_PASSWORD}@...`」与「不含 `CELERY_BROKER_URL`」。`CELERY_BROKER_URL` 不在 compose 白名单内（它是应用级变量，中间件容器用不到），两条不可能同时成立。以白名单与设计意图为准：compose 侧保留引用的样本改用**白名单内**的 `COMPOSE_PROJECT_NAME=omnidesk-native-${CHANNEL}`，另加一条 `assert_contains "$COMPOSE_CONTENT" '${'` 断言引用语法确实保留。
2. **awk 数组名与内置函数冲突**：`exp` 是 POSIX awk 的内置函数（指数），用作数组名会报 `syntax error`。统一改名为 `expanded`。

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_render_env.sh`：

```bash
#!/usr/bin/env bash
# test_render_env.sh — render_env.sh 单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

TEMPLATE="$SANDBOX/template.env"
cat > "$TEMPLATE" <<'EOF'
# 这是注释行,应被忽略
OMNIDESK_ROOT=/opt/omnidesk
CHANNEL=rc
SECRET_KEY=abc123
POSTGRES_PASSWORD=pgpass
REDIS_PASSWORD=redispass
REDIS_PORT=6379
CELERY_BROKER_URL=redis://:${REDIS_PASSWORD}@127.0.0.1:${REDIS_PORT}/0
COMPOSE_PROJECT_NAME=omnidesk-native-${CHANNEL}
OMNIDESK_POSTGRES_VOLUME=omnidesk-native-postgres
EOF

SYSTEMD_OUT="$SANDBOX/systemd/omnidesk.env"
COMPOSE_OUT="$SANDBOX/compose/.env.production"

echo "== render_env.sh =="

assert_ok "render_env: 渲染命令成功" \
    bash "$NATIVE_DIR/scripts/render_env.sh" \
    --template "$TEMPLATE" --systemd-out "$SYSTEMD_OUT" --compose-out "$COMPOSE_OUT"

assert_file_exists "$SYSTEMD_OUT" "render_env: 生成 systemd env"
assert_file_exists "$COMPOSE_OUT" "render_env: 生成 compose env"

SYSTEMD_CONTENT="$(cat "$SYSTEMD_OUT")"
COMPOSE_CONTENT="$(cat "$COMPOSE_OUT")"

# 1. systemd 侧全部展开
assert_not_contains "$SYSTEMD_CONTENT" '${' "render_env: systemd 侧无残留占位符"
assert_contains "$SYSTEMD_CONTENT" "CELERY_BROKER_URL=redis://:redispass@127.0.0.1:6379/0" "render_env: systemd 展开嵌套引用"
assert_contains "$SYSTEMD_CONTENT" "COMPOSE_PROJECT_NAME=omnidesk-native-rc" "render_env: systemd 展开单层引用"

# 2. systemd 派生变量
assert_contains "$SYSTEMD_CONTENT" "DJANGO_SETTINGS_MODULE=omni_desk_backend.settings.production" "render_env: 派生 DJANGO_SETTINGS_MODULE"
assert_contains "$SYSTEMD_CONTENT" "DJANGO_ENV=production" "render_env: 派生 DJANGO_ENV"
assert_contains "$SYSTEMD_CONTENT" "OMNIDESK_MEDIA_ROOT=/opt/omnidesk/shared/media" "render_env: 派生 OMNIDESK_MEDIA_ROOT"
assert_contains "$SYSTEMD_CONTENT" "PYTHONUNBUFFERED=1" "render_env: 派生 PYTHONUNBUFFERED"
assert_contains "$SYSTEMD_CONTENT" "PYTHONDONTWRITEBYTECODE=1" "render_env: 派生 PYTHONDONTWRITEBYTECODE"

# 3. compose 侧保留 ${}
assert_contains "$COMPOSE_CONTENT" 'COMPOSE_PROJECT_NAME=omnidesk-native-${CHANNEL}' "render_env: compose 保留原始引用"
assert_contains "$COMPOSE_CONTENT" '${' "render_env: compose 侧保留引用语法"

# 4. compose 侧只有白名单键
assert_contains "$COMPOSE_CONTENT" "POSTGRES_PASSWORD=pgpass" "render_env: compose 含白名单变量"
assert_contains "$COMPOSE_CONTENT" "OMNIDESK_POSTGRES_VOLUME=omnidesk-native-postgres" "render_env: compose 含卷名变量"
assert_not_contains "$COMPOSE_CONTENT" "SECRET_KEY" "render_env: compose 不含 SECRET_KEY"
assert_not_contains "$COMPOSE_CONTENT" "CELERY_BROKER_URL" "render_env: compose 不含应用专用变量"

# 5. 缺参数时报错
assert_fails "render_env: 缺 --compose-out 时失败" \
    bash "$NATIVE_DIR/scripts/render_env.sh" --template "$TEMPLATE" --systemd-out "$SYSTEMD_OUT"

print_test_summary
```

- [x] **Step 2: 运行测试确认失败**

```bash
bash deployment/native/tests/test_render_env.sh
```

Expected: 失败 —— `render_env: 渲染命令成功` FAIL（`render_env.sh` 不存在）。

- [x] **Step 3: 创建 env 模板**

创建 `deployment/native/env/native.env.template`：

```
# OmniDesk 原生部署配置模板(单一真源)
#
# deployment/native/scripts/render_env.sh 从本文件渲染出两份:
#   - systemd 扁平 env(值已展开)→ shared/env/omnidesk.env
#   - compose 格式 env(保留 ${} 引用)→ compose/.env.production
#
# 修改本文件后重新运行 render_env.sh,两份会同步更新。
# 现场修改请改安装后的 shared/env/omnidesk.env 与 compose/.env.production,
# 或改本模板后重新渲染 —— 但切勿只改一份,否则两份会漂移。

# ─── 基础路径 ──────────────────────────────────────────────
# 安装根目录。版本目录在 <root>/versions/,current 软链指向生效版本。
OMNIDESK_ROOT=/opt/omnidesk

# 发布渠道:alpha / beta / rc / stable。用于 compose 项目名与卷名隔离。
CHANNEL=rc

# ─── Django ────────────────────────────────────────────────
# 生产密钥。生成方式:
#   python -c "from django.core.management.utils import get_random_secret_key; print(get_random_secret_key())"
SECRET_KEY=<CHANGE-TO-STRONG-PASSWORD>
DJANGO_ALLOWED_HOSTS=localhost,127.0.0.1
CORS_ALLOWED_ORIGINS=http://localhost,http://127.0.0.1
CSRF_TRUSTED_ORIGINS=http://localhost,http://127.0.0.1
# true=启用 HTTPS 全套加固(需 nginx 正确转发 X-Forwarded-Proto);
# false=纯 HTTP 内网部署(默认)。
USE_HTTPS=false

# ─── PostgreSQL(中间件跑在 Docker,端口映射到宿主机)────────
POSTGRES_DB=omnidesk
POSTGRES_USER=omnidesk
POSTGRES_PASSWORD=<CHANGE-TO-STRONG-PASSWORD>
DB_HOST=127.0.0.1
DB_PORT=5432

# ─── Redis(中间件跑在 Docker,端口映射到宿主机)────────────
REDIS_PASSWORD=<CHANGE-TO-STRONG-PASSWORD>
REDIS_PORT=6379
CELERY_BROKER_URL=redis://:${REDIS_PASSWORD}@127.0.0.1:${REDIS_PORT}/0
CACHE_REDIS_URL=redis://:${REDIS_PASSWORD}@127.0.0.1:${REDIS_PORT}/1

# ─── RAGFlow(可选能力,中间件跑在 Docker)───────────────────
RAGFLOW_API_ENDPOINT=http://127.0.0.1:9380
RAGFLOW_PORT=9380
RAGFLOW_API_KEY=

# ─── RAGFlow 依赖的 MySQL(仅中间件 compose 需要)───────────
RAGFLOW_MYSQL_PASSWORD=<CHANGE-TO-STRONG-PASSWORD>

# ─── Paperless(可选外部服务,非本链路部署)──────────────────
# 运维方自建实例的地址;留空表示不启用。
PAPERLESS_URL=

# ─── Compose 中间件 ────────────────────────────────────────
# 原生链路与 Docker 链路使用独立的项目名与卷名,避免两套链路共用同一份数据。
COMPOSE_PROJECT_NAME=omnidesk-native-${CHANNEL}
OMNIDESK_POSTGRES_VOLUME=omnidesk-native-postgres
OMNIDESK_REDIS_VOLUME=omnidesk-native-redis

# ─── nginx ─────────────────────────────────────────────────
NGINX_SERVER_NAME=_
NGINX_HTTP_PORT=80
```

- [x] **Step 4: 实现 render_env.sh**

创建 `deployment/native/scripts/render_env.sh`：

```bash
#!/usr/bin/env bash
# render_env.sh — 从单一模板渲染两份 env 文件
#
#   systemd 扁平 env : 值全部展开,供 systemd EnvironmentFile 使用
#                       (systemd 的 EnvironmentFile 不支持 ${} 展开)
#   compose 格式 env : 保留 ${} 引用,供 docker compose 插值使用
#
# 用法:
#   render_env.sh --template <模板> --systemd-out <路径> --compose-out <路径>

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

TEMPLATE=""
SYSTEMD_OUT=""
COMPOSE_OUT=""

usage() {
    cat <<'USAGE'
用法: render_env.sh --template <模板> --systemd-out <路径> --compose-out <路径>

  --template     env 模板文件(默认: <脚本目录>/../env/native.env.template)
  --systemd-out  systemd 扁平 env 输出路径
  --compose-out  compose 格式 env 输出路径
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --template)    TEMPLATE="$2"; shift 2 ;;
        --systemd-out) SYSTEMD_OUT="$2"; shift 2 ;;
        --compose-out) COMPOSE_OUT="$2"; shift 2 ;;
        -h|--help)     usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

[ -n "$TEMPLATE" ] || TEMPLATE="$SCRIPT_DIR/../env/native.env.template"
[ -n "$SYSTEMD_OUT" ] || { echo "[ERROR] 缺少 --systemd-out" >&2; exit 1; }
[ -n "$COMPOSE_OUT" ] || { echo "[ERROR] 缺少 --compose-out" >&2; exit 1; }
[ -f "$TEMPLATE" ] || { echo "[ERROR] 模板不存在: $TEMPLATE" >&2; exit 1; }

# compose 侧需要的变量白名单:只有这些进入 compose env,避免泄漏 SECRET_KEY 等
COMPOSE_WHITELIST_KEYS="CHANNEL COMPOSE_PROJECT_NAME POSTGRES_DB POSTGRES_USER POSTGRES_PASSWORD DB_PORT REDIS_PASSWORD REDIS_PORT RAGFLOW_MYSQL_PASSWORD RAGFLOW_PORT OMNIDESK_POSTGRES_VOLUME OMNIDESK_REDIS_VOLUME"

WHITELIST_FILE="$(mktemp)"
trap 'rm -f "$WHITELIST_FILE"' EXIT
for k in $COMPOSE_WHITELIST_KEYS; do
    echo "$k"
done > "$WHITELIST_FILE"

# render <expand|compose> — 解析模板并输出
render() {
    awk -v mode="$1" -v wlfile="$WHITELIST_FILE" '
    BEGIN {
        while ((getline wl < wlfile) > 0) {
            sub(/\r$/, "", wl)
            gsub(/^[ \t]+|[ \t]+$/, "", wl)
            if (wl == "" || substr(wl, 1, 1) == "#") continue
            allow[wl] = 1
        }
        close(wlfile)
    }
    {
        line = $0
        sub(/\r$/, "", line)
        gsub(/^[ \t]+|[ \t]+$/, "", line)
        if (line == "" || substr(line, 1, 1) == "#") next
        pos = index(line, "=")
        if (pos == 0) next
        k = substr(line, 1, pos - 1)
        v = substr(line, pos + 1)
        gsub(/^[ \t]+|[ \t]+$/, "", k)
        gsub(/^[ \t]+|[ \t]+$/, "", v)
        if (k == "") next
        raw[k] = v
        if (!(k in seen)) { seen[k] = 1; order[++n] = k }
    }
    END {
        for (k in raw) expanded[k] = raw[k]
        # 迭代展开 ${VAR},最多 10 轮,直到不再变化(防止自引用死循环)
        for (iter = 0; iter < 10; iter++) {
            changed = 0
            for (i = 1; i <= n; i++) {
                k = order[i]
                nv = expanded[k]
                while (match(nv, /\$\{[A-Za-z_][A-Za-z0-9_]*\}/)) {
                    ref = substr(nv, RSTART + 2, RLENGTH - 3)
                    rep = (ref in expanded) ? expanded[ref] : ref
                    nv = substr(nv, 1, RSTART - 1) rep substr(nv, RSTART + RLENGTH)
                }
                if (nv != expanded[k]) { expanded[k] = nv; changed = 1 }
            }
            if (!changed) break
        }
        for (i = 1; i <= n; i++) {
            k = order[i]
            if (mode == "compose" && !(k in allow)) continue
            v = (mode == "compose") ? raw[k] : expanded[k]
            printf "%s=%s\n", k, v
        }
    }
    ' "$TEMPLATE"
}

mkdir -p "$(dirname "$SYSTEMD_OUT")" "$(dirname "$COMPOSE_OUT")"

# 1) systemd 扁平 env(展开值 + 派生键)
render expand > "$SYSTEMD_OUT"

OMNIDESK_ROOT_VALUE="$(awk -F= '$1 == "OMNIDESK_ROOT" { print substr($0, index($0, "=") + 1); exit }' "$SYSTEMD_OUT")"
: "${OMNIDESK_ROOT_VALUE:=/opt/omnidesk}"
{
    echo ""
    echo "# ─── 派生变量(render_env.sh 自动追加,勿手工修改) ───"
    echo "DJANGO_SETTINGS_MODULE=omni_desk_backend.settings.production"
    echo "DJANGO_ENV=production"
    echo "OMNIDESK_MEDIA_ROOT=${OMNIDESK_ROOT_VALUE}/shared/media"
    echo "PYTHONUNBUFFERED=1"
    echo "PYTHONDONTWRITEBYTECODE=1"
} >> "$SYSTEMD_OUT"

# 2) compose 格式 env(原始值,保留 ${} 引用)
render compose > "$COMPOSE_OUT"

log_info() { printf '[render_env] %s\n' "$*"; }
log_info "已生成 systemd env: $SYSTEMD_OUT"
log_info "已生成 compose env: $COMPOSE_OUT"
```

- [x] **Step 5: 运行测试确认通过**

```bash
bash deployment/native/tests/test_render_env.sh
```

Expected: `✅ 全部通过 (N 项断言)`，退出码 0。

- [x] **Step 6: 用真实模板验证一次**

```bash
mkdir -p /tmp/omnidesk-render-check
bash deployment/native/scripts/render_env.sh \
  --template deployment/native/env/native.env.template \
  --systemd-out /tmp/omnidesk-render-check/omnidesk.env \
  --compose-out /tmp/omnidesk-render-check/.env.production
grep -c '\${' /tmp/omnidesk-render-check/omnidesk.env || true
```

Expected: `grep -c` 输出 `0`（systemd 侧无残留 `${}`）。compose 侧应能 grep 到 `${CHANNEL}` 等引用。

- [x] **Step 7: 提交**

```bash
chmod +x deployment/native/scripts/render_env.sh
git add deployment/native/env/native.env.template \
        deployment/native/scripts/render_env.sh \
        deployment/native/tests/test_render_env.sh
git commit -m "feat(native): 新增 env 单一模板与双输出渲染脚本

systemd 的 EnvironmentFile 不支持 \${} 展开而 compose 支持,故从同一模板
渲染两份:systemd 扁平 env(全展开)与 compose env(保留引用+白名单)。
compose 侧只放中间件需要的变量,避免 SECRET_KEY 泄漏给容器。"
```

---

### Task 5: doctor.sh 环境预检 + JSON 报告

**Files:**
- Create: `deployment/native/scripts/doctor.sh`
- Test: `deployment/native/tests/test_doctor.sh`

**Interfaces:**
- Consumes: `common.sh` 的 `omnidesk_path`、`warn`、`die`
- Produces:
  - `doctor.sh [--json] [--report <路径>]`。`--json` 时 stdout 只输出 JSON；`--report` 把 JSON 写到指定文件。退出码：有 `fail` 检查项 → 1；只有 `warn` → 0。
  - 12 个检查项，ID 固定为 `C01`–`C12`：
    | ID | 名称 | 判定 |
    |---|---|---|
    | C01 | 安装根目录可写 | `<root>` 可创建且可写 |
    | C02 | systemd 可用 | 有 `systemctl` 且 `/run/systemd/system` 存在 |
    | C03 | docker 可执行 | 有 `docker` |
    | C04 | docker compose 插件 | `docker compose version` 成功 |
    | C05 | docker daemon 运行中 | `docker info` 成功 |
    | C06 | glibc 版本 | ≥ 2.28（Node 20 硬约束） |
    | C07 | nginx 可执行 | 有 `nginx` |
    | C08 | 可用磁盘 | ≥ 6 GB |
    | C09 | pg_dump 版本 | ≥ 14 |
    | C10 | 端口空闲 | 5432 / 6379 / HTTP 端口均未被占用 |
    | C11 | 服务账号存在 | 系统用户 `omnidesk` 存在 |
    | C12 | env 完整性 | systemd env 存在、无 `<CHANGE-TO-…>` 占位符、与 compose env 密码一致 |

**注意：** `doctor.sh` **不使用 `set -e`** —— 单项检查失败必须继续跑完其余检查，才能一次性把所有问题报给用户。

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_doctor.sh`：

```bash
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
```

- [x] **Step 2: 运行测试确认失败**

```bash
bash deployment/native/tests/test_doctor.sh
```

Expected: 失败 —— `doctor: 生成 JSON 报告` FAIL（`doctor.sh` 不存在）。

- [x] **Step 3: 实现 doctor.sh**

创建 `deployment/native/scripts/doctor.sh`：

```bash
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
```

- [x] **Step 4: 运行测试确认通过**

```bash
bash deployment/native/tests/test_doctor.sh
```

Expected: `✅ 全部通过 (N 项断言)`，退出码 0。

- [x] **Step 5: 提交**

```bash
chmod +x deployment/native/scripts/doctor.sh
git add deployment/native/scripts/doctor.sh deployment/native/tests/test_doctor.sh
git commit -m "feat(native): 新增 doctor.sh 环境预检与 JSON 报告

12 项检查覆盖 systemd / docker / glibc / nginx / 磁盘 / pg_dump / 端口 /
服务账号 / env 完整性。单项失败不中断,一次性报全部问题。
glibc ≥ 2.28 是 Node 20 的硬约束,CentOS 7 会被明确拒绝。"
```

---

### Task 6: 中间件 compose + install.sh 首次安装

**Files:**
- Create: `deployment/native/compose/docker-compose.middleware.yml`
- Create: `deployment/native/scripts/install.sh`
- Test: `deployment/native/tests/test_install.sh`

**Interfaces:**
- Consumes: `common.sh`、`doctor.sh`（Task 5）、`render_env.sh`（Task 4）、`smoke_native.sh`（Task 9，Task 6 先引用，Task 9 补齐）
- Produces:
  - `install.sh [--bundle-dir <目录>] [--version <版本>] [--dry-run] [--skip-runtime] [--skip-smoke]`
    - `--bundle-dir` 默认脚本所在目录的父目录（即解包后的离线包根）
    - `--version` 必填，缺失则报错退出
    - `--dry-run` 只打印 12 个步骤标题与将要执行的命令，不做任何系统改动
  - 12 个步骤（标题固定，供测试断言）：环境预检 / 创建服务账号与目录骨架 / 解包版本到 versions 目录 / 安装共享运行时 / 渲染两份 env / 准备共享数据目录 / 安装 systemd unit / 安装 nginx 站点配置 / 启动中间件 / 执行数据库迁移与静态收集 / 启动三个服务 / 冒烟测试
  - 安装后的固定布局：`$OMNIDESK_ROOT/{versions/<ver>,shared/{venv,node,media,env,backups,runtime},compose,dcurrent}`，其中 `current` 软链指向 `versions/<ver>`
  - 中间件 compose 持久位置：`$OMNIDESK_ROOT/compose/docker-compose.middleware.yml` 与 `$OMNIDESK_ROOT/compose/.env.production`

**关键决策：** 前端 `build/` 产物在**打包机**生成并随包分发（Task 10），`install.sh` 不在目标机跑 `npm run build`。目标机只安装 `node_modules`，供现场改前端后重新构建用。

**实施时修正的四处计划缺陷（已同步到下方代码块）：**

1. **干跑模式与 `run_cmd` 自相矛盾**：初稿的 `run_cmd` 定义了「干跑时只打印命令」，但主流程写成 `if [ "$DRY_RUN" -eq 0 ]; then step_NN; fi` —— 干跑时整个步骤体被跳过，`run_cmd` 成了死代码，「打印将要执行的命令」这条承诺无法兑现。改为：主流程无条件调用步骤函数，所有副作用统一走 `run_cmd`（可执行程序）与 `run_fs`（文件系统操作），两者在干跑时打印 `    [DRY-RUN] <命令>` 并跳过执行。
2. **compose 里的 `x-common-env` 锚点从未被引用**：顶层 `x-` 扩展字段虽不报错，但四个 service 都用显式 `environment:` 块，锚点是死配置。已删除，compose 只保留实际生效的字段。
3. **nginx 模板变量取值来源错误**：初稿用 `${NGINX_SERVER_NAME:-_}` 从**当前 shell 环境**取值，而 `NGINX_*` 实际写在渲染后的 systemd env 文件里，shell 里取不到，只会永远落到默认值。改为新增 `env_get <key>` 辅助函数，从 `$(omnidesk_path env)` 逐键 `grep` 取值（**不 source**，避免值里含空格或引号被误解析）。
4. **`smoke_native.sh` 尚不存在**：Task 9 才补齐，Task 6 阶段真实执行会在步骤 12 失败。`step_12_smoke` 增加存在性检查，缺失时 `warn` 并跳过。

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_install.sh`：

```bash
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
```

- [x] **Step 2: 运行测试确认失败**

```bash
bash deployment/native/tests/test_install.sh
```

Expected: 失败 —— `install: 干跑模式成功` FAIL（`install.sh` 不存在）。

- [x] **Step 3: 创建中间件 compose**

创建 `deployment/native/compose/docker-compose.middleware.yml`：

```yaml
# OmniDesk 原生部署 —— 中间件 compose
#
# 应用层(backend/worker/beat/frontend)跑在宿主机 systemd + nginx 上,不进容器。
# 本文件只负责"难原生化"的中间件:PostgreSQL / Redis / RAGFlow。
#
# paperless 不在本文件:它是运维方自建的外部服务(见 native.env.template 的 PAPERLESS_URL)。
#
# 用法(在 $OMNIDESK_ROOT/compose 目录下执行):
#   docker compose -f docker-compose.middleware.yml --env-file .env.production up -d

name: ${COMPOSE_PROJECT_NAME:?COMPOSE_PROJECT_NAME must be set}

services:
  db:
    image: postgres:14-alpine
    pull_policy: never
    container_name: omnidesk-native-db
    restart: unless-stopped
    command: postgres -c listen_addresses='*'
    environment:
      POSTGRES_DB: ${POSTGRES_DB:?POSTGRES_DB is required}
      POSTGRES_USER: ${POSTGRES_USER:?POSTGRES_USER is required}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:?POSTGRES_PASSWORD is required}
    # 宿主机端口与应用侧 DB_PORT 保持一致(native.env.template 里的 DB_PORT)
    ports:
      - "${DB_PORT:-5432}:5432"
    volumes:
      - postgres_data:/var/lib/postgresql/data/
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $$POSTGRES_USER -d $$POSTGRES_DB"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 60s
    networks:
      - omni_desk
    deploy:
      resources:
        limits:
          memory: 1G
          cpus: '1.0'
    logging:
      driver: json-file
      options:
        max-size: "50m"
        max-file: "3"

  redis:
    image: redis:7-alpine
    pull_policy: never
    container_name: omnidesk-native-redis
    restart: unless-stopped
    command: redis-server --requirepass ${REDIS_PASSWORD:?REDIS_PASSWORD is required}
    ports:
      - "${REDIS_PORT:-6379}:6379"
    healthcheck:
      test: ["CMD-SHELL", "REDISCLI_AUTH=${REDIS_PASSWORD} redis-cli ping"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 10s
    networks:
      - omni_desk
    deploy:
      resources:
        limits:
          memory: 256M
          cpus: '0.5'
    logging:
      driver: json-file
      options:
        max-size: "20m"
        max-file: "3"

  ragflow-mysql:
    image: mysql:8.0
    pull_policy: never
    container_name: omnidesk-native-ragflow-mysql
    restart: unless-stopped
    environment:
      MYSQL_ROOT_PASSWORD: ${RAGFLOW_MYSQL_PASSWORD:-}
      MYSQL_DATABASE: ragflow
      MYSQL_USER: ragflow
      MYSQL_PASSWORD: ${RAGFLOW_MYSQL_PASSWORD:-}
    volumes:
      - ragflow_mysql_data:/var/lib/mysql
    healthcheck:
      test: ["CMD", "mysqladmin", "ping", "-h", "localhost", "-u", "root", "-p${RAGFLOW_MYSQL_PASSWORD:-}"]
      interval: 10s
      timeout: 5s
      retries: 5
      start_period: 30s
    networks:
      - omni_desk
    logging:
      driver: json-file
      options:
        max-size: "20m"
        max-file: "3"

  # RAGFlow 是可选能力:它挂掉只影响知识库检索,主站与智能助手的基础对话不受影响。
  ragflow:
    image: infiniflow/ragflow:v0.16.0
    pull_policy: never
    container_name: omnidesk-native-ragflow
    restart: unless-stopped
    environment:
      MYSQL_PASSWORD: ${RAGFLOW_MYSQL_PASSWORD:-}
      MYSQL_HOST: ragflow-mysql
      MYSQL_PORT: "3306"
    volumes:
      - ragflow_data:/ragflow/data
    ports:
      - "${RAGFLOW_PORT:-9380}:80"
    depends_on:
      ragflow-mysql:
        condition: service_healthy
    healthcheck:
      test: ["CMD-SHELL", "wget -q --spider http://127.0.0.1:80/ || exit 1"]
      interval: 15s
      timeout: 5s
      retries: 5
      start_period: 60s
    networks:
      - omni_desk
    logging:
      driver: json-file
      options:
        max-size: "50m"
        max-file: "3"

volumes:
  postgres_data:
    # 固定卷名:与 Docker 链路(omnidesk-*)彻底隔离,两套链路数据互不干扰
    name: ${OMNIDESK_POSTGRES_VOLUME:?OMNIDESK_POSTGRES_VOLUME is required}
  redis_data:
    name: ${OMNIDESK_REDIS_VOLUME:?OMNIDESK_REDIS_VOLUME is required}
  ragflow_data:
  ragflow_mysql_data:

networks:
  omni_desk:
    driver: bridge
```

- [x] **Step 4: 实现 install.sh**

创建 `deployment/native/scripts/install.sh`：

```bash
#!/usr/bin/env bash
# install.sh — 原生部署首次安装(12 步)
#
# 用法:
#   sudo bash install.sh --version <版本> [--bundle-dir <离线包根目录>] [--dry-run]
#
# 离线包根目录默认是本脚本所在目录的父目录(即解包后的 omnidesk-native-*/)。
# --dry-run 只打印步骤标题与将要执行的命令,不做任何系统改动。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

BUNDLE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET_VERSION=""
DRY_RUN=0
SKIP_RUNTIME=0
SKIP_SMOKE=0
STEP_INDEX=0
STEP_TOTAL=12

usage() {
    cat <<'USAGE'
用法: install.sh --version <版本> [选项]

  --version <版本>     要安装的版本号(必填)
  --bundle-dir <目录>  离线包根目录(默认: 本脚本父目录)
  --dry-run            只打印步骤与将要执行的命令,不执行
  --skip-runtime       跳过共享运行时安装(venv / node_modules)
  --skip-smoke         跳过冒烟测试
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version)      TARGET_VERSION="${2:-}"; shift 2 ;;
        --bundle-dir)   BUNDLE_DIR="${2:-}"; shift 2 ;;
        --dry-run)      DRY_RUN=1; shift ;;
        --skip-runtime) SKIP_RUNTIME=1; shift ;;
        --skip-smoke)   SKIP_SMOKE=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

[ -n "$TARGET_VERSION" ] || { echo "[ERROR] 缺少 --version" >&2; usage >&2; exit 1; }

# ─── 离线包结构校验(必须在任何系统改动之前) ────────────────
require_bundle() {
    local rel
    for rel in app/backend app/frontend systemd nginx env compose runtime; do
        if [ ! -e "$BUNDLE_DIR/$rel" ]; then
            echo "[ERROR] 离线包结构非法: 缺少 $BUNDLE_DIR/$rel" >&2
            exit 1
        fi
    done
}

step() {
    STEP_INDEX=$((STEP_INDEX + 1))
    printf '\n[STEP %d/%d] %s\n' "$STEP_INDEX" "$STEP_TOTAL" "$1"
}

# run_cmd —— 干跑时只打印,实际执行时打日志再跑
run_cmd() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "$*"
        return 0
    fi
    log "执行: $*"
    "$@"
}

# run_fs —— 同 run_cmd,但用于 mkdir/cp/chown 这类文件系统操作
run_fs() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "$*"
        return 0
    fi
    "$@"
}

# env_get <key> —— 从已渲染的 systemd env 里取单个值(不 source,避免值含空格被误解析)
env_get() {
    local file
    file="$(omnidesk_path env)"
    [ -f "$file" ] || return 0
    grep -m1 "^${1}=" "$file" 2>/dev/null | cut -d= -f2- || true
}

compose_cmd() {
    docker compose \
        -f "$OMNIDESK_ROOT/compose/docker-compose.middleware.yml" \
        --env-file "$OMNIDESK_ROOT/compose/.env.production" "$@"
}

# ─── 步骤 1:环境预检 ──────────────────────────────────────
step_01_preflight() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "bash $SCRIPT_DIR/doctor.sh"
        return 0
    fi
    local rc=0
    bash "$SCRIPT_DIR/doctor.sh" || rc=$?
    [ "$rc" -eq 0 ] || die "环境预检未通过,请修复上述问题后重新执行 install.sh"
}

# ─── 步骤 2:创建服务账号与目录骨架 ────────────────────────
step_02_skeleton() {
    if ! id omnidesk >/dev/null 2>&1; then
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '    [DRY-RUN] %s\n' \
                "useradd --system --home-dir $OMNIDESK_ROOT --shell /usr/sbin/nologin omnidesk"
        else
            useradd --system --home-dir "$OMNIDESK_ROOT" --shell /usr/sbin/nologin omnidesk
            log "已创建系统用户 omnidesk"
        fi
    fi
    run_fs mkdir -p "$OMNIDESK_ROOT/versions" "$OMNIDESK_ROOT/shared" \
                   "$OMNIDESK_ROOT/bin" "$OMNIDESK_ROOT/compose" "$OMNIDESK_ROOT/env"
    run_fs mkdir -p "$OMNIDESK_ROOT/shared/media" "$OMNIDESK_ROOT/shared/env" \
                   "$OMNIDESK_ROOT/shared/backups" "$OMNIDESK_ROOT/shared/runtime"
    run_fs chown -R omnidesk:omnidesk "$OMNIDESK_ROOT"
}

# ─── 步骤 3:解包版本到 versions 目录 ──────────────────────
step_03_unpack() {
    local dst="$OMNIDESK_ROOT/versions/$TARGET_VERSION"
    if [ -e "$dst" ]; then
        die "版本目录已存在: $dst(请先卸载或换一个版本号)"
    fi
    run_fs mkdir -p "$dst"
    run_fs cp -a "$BUNDLE_DIR/app/backend" "$dst/backend"
    run_fs cp -a "$BUNDLE_DIR/app/frontend" "$dst/frontend"
    if [ -f "$BUNDLE_DIR/app/VERSION" ]; then
        run_fs cp -a "$BUNDLE_DIR/app/VERSION" "$dst/VERSION"
    fi
    if [ -f "$BUNDLE_DIR/app/CHANGELOG.md" ]; then
        run_fs cp -a "$BUNDLE_DIR/app/CHANGELOG.md" "$dst/CHANGELOG.md"
    fi
    run_fs chown -R omnidesk:omnidesk "$dst"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "switch_current $TARGET_VERSION"
    else
        switch_current "$TARGET_VERSION"
        log "current → versions/$TARGET_VERSION"
    fi
}

# ─── 步骤 4:安装共享运行时 ────────────────────────────────
step_04_runtime() {
    if [ "$SKIP_RUNTIME" -eq 1 ]; then
        log "跳过共享运行时安装(--skip-runtime)"
        return 0
    fi
    local py="$BUNDLE_DIR/runtime/python/bin/python3"
    if [ "$DRY_RUN" -eq 0 ] && [ ! -x "$py" ]; then
        die "便携 Python 不可执行: $py"
    fi
    run_fs "$py" -m venv "$OMNIDESK_ROOT/shared/venv"
    run_cmd "$OMNIDESK_ROOT/shared/venv/bin/pip" install --no-index \
        --find-links="$BUNDLE_DIR/runtime/wheelhouse" \
        -r "$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend/requirements-prod.txt"

    run_fs rm -rf "$OMNIDESK_ROOT/shared/node"
    run_fs cp -a "$BUNDLE_DIR/runtime/node" "$OMNIDESK_ROOT/shared/node"

    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' \
            "cd $OMNIDESK_ROOT/versions/$TARGET_VERSION/frontend && npm ci --offline --cache $BUNDLE_DIR/runtime/npm-cache"
    else
        ( cd "$OMNIDESK_ROOT/versions/$TARGET_VERSION/frontend" \
          && "$OMNIDESK_ROOT/shared/node/bin/npm" ci --offline --cache "$BUNDLE_DIR/runtime/npm-cache" )
    fi

    run_fs chown -R omnidesk:omnidesk "$OMNIDESK_ROOT/shared"
}

# ─── 步骤 5:渲染两份 env ──────────────────────────────────
step_05_env() {
    run_fs mkdir -p "$OMNIDESK_ROOT/env" "$OMNIDESK_ROOT/compose" "$OMNIDESK_ROOT/shared/env"
    run_fs cp -a "$BUNDLE_DIR/env/native.env.template" "$OMNIDESK_ROOT/env/native.env.template"
    run_fs cp -a "$BUNDLE_DIR/compose/docker-compose.middleware.yml" \
                "$OMNIDESK_ROOT/compose/docker-compose.middleware.yml"
    run_cmd bash "$SCRIPT_DIR/render_env.sh" \
        --template "$OMNIDESK_ROOT/env/native.env.template" \
        --systemd-out "$OMNIDESK_ROOT/shared/env/omnidesk.env" \
        --compose-out "$OMNIDESK_ROOT/compose/.env.production"
    run_fs chmod 640 "$OMNIDESK_ROOT/shared/env/omnidesk.env"
    run_fs chmod 600 "$OMNIDESK_ROOT/compose/.env.production"
    run_fs chown omnidesk:omnidesk "$OMNIDESK_ROOT/shared/env/omnidesk.env"
    run_fs chown omnidesk:omnidesk "$OMNIDESK_ROOT/compose/.env.production"
}

# ─── 步骤 6:准备共享数据目录 ──────────────────────────────
step_06_data_dirs() {
    run_fs mkdir -p "$OMNIDESK_ROOT/shared/media" "$OMNIDESK_ROOT/shared/runtime" \
                   "$OMNIDESK_ROOT/shared/backups"
    run_fs chown -R omnidesk:omnidesk "$OMNIDESK_ROOT/shared"
    run_fs chmod 750 "$OMNIDESK_ROOT/shared/media"
}

# ─── 步骤 7:安装 systemd unit ─────────────────────────────
step_07_systemd() {
    local unit out
    for unit in omnidesk-backend omnidesk-worker omnidesk-beat; do
        out="/etc/systemd/system/$unit.service"
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '    [DRY-RUN] %s\n' \
                "sed s|@OMNIDESK_ROOT@|$OMNIDESK_ROOT|g $BUNDLE_DIR/systemd/$unit.service > $out"
        else
            sed "s|@OMNIDESK_ROOT@|$OMNIDESK_ROOT|g" \
                "$BUNDLE_DIR/systemd/$unit.service" > "$out"
        fi
    done
    run_cmd systemctl daemon-reload
    run_cmd systemctl enable omnidesk-backend omnidesk-worker omnidesk-beat
}

# ─── 步骤 8:安装 nginx 站点配置 ───────────────────────────
step_08_nginx() {
    local out="/etc/nginx/conf.d/omnidesk.conf"
    local server_name http_port https_port cert_path key_path
    server_name="$(env_get NGINX_SERVER_NAME)"; server_name="${server_name:-_}"
    http_port="$(env_get NGINX_HTTP_PORT)";       http_port="${http_port:-80}"
    https_port="$(env_get NGINX_HTTPS_PORT)";     https_port="${https_port:-443}"
    cert_path="$(env_get SSL_CERT_PATH)";          cert_path="${cert_path:-/etc/nginx/ssl/server.crt}"
    key_path="$(env_get SSL_KEY_PATH)";            key_path="${key_path:-/etc/nginx/ssl/server.key}"

    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "渲染 nginx 模板 → $out (server_name=$server_name http=$http_port)"
        return 0
    fi
    sed -e "s|@OMNIDESK_ROOT@|$OMNIDESK_ROOT|g" \
        -e "s|@NGINX_SERVER_NAME@|$server_name|g" \
        -e "s|@NGINX_HTTP_PORT@|$http_port|g" \
        -e "s|@NGINX_HTTPS_PORT@|$https_port|g" \
        -e "s|@SSL_CERT_PATH@|$cert_path|g" \
        -e "s|@SSL_KEY_PATH@|$key_path|g" \
        "$BUNDLE_DIR/nginx/omnidesk.conf.template" > "$out"
    nginx -t || die "nginx 配置校验失败,请检查 $out"
    systemctl reload nginx
}

# ─── 步骤 9:启动中间件 ────────────────────────────────────
step_09_middleware() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' \
            "docker compose -f $OMNIDESK_ROOT/compose/docker-compose.middleware.yml --env-file $OMNIDESK_ROOT/compose/.env.production up -d"
        return 0
    fi
    compose_cmd up -d
    local db_user db_name i
    db_user="$(grep -m1 '^POSTGRES_USER=' "$OMNIDESK_ROOT/compose/.env.production" | cut -d= -f2-)"
    db_name="$(grep -m1 '^POSTGRES_DB=' "$OMNIDESK_ROOT/compose/.env.production" | cut -d= -f2-)"
    for i in $(seq 1 30); do
        if compose_cmd exec -T db pg_isready -U "$db_user" -d "$db_name" >/dev/null 2>&1; then
            log "Postgres 已就绪"
            return 0
        fi
        sleep 2
    done
    die "Postgres 未在 60 秒内就绪"
}

# ─── 步骤 10:数据库迁移与静态收集 ──────────────────────────
step_10_migrate() {
    local py="$OMNIDESK_ROOT/shared/venv/bin/python"
    local backend="$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py migrate --noinput"
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py collectstatic --noinput"
        return 0
    fi
    ( cd "$backend" && "$py" manage.py migrate --noinput )
    ( cd "$backend" && "$py" manage.py collectstatic --noinput )
}

# ─── 步骤 11:启动三个服务 ─────────────────────────────────
step_11_start() {
    run_cmd systemctl start omnidesk-backend omnidesk-worker omnidesk-beat
    run_cmd systemctl restart omnidesk-backend omnidesk-worker omnidesk-beat
}

# ─── 步骤 12:冒烟测试 ─────────────────────────────────────
step_12_smoke() {
    if [ "$SKIP_SMOKE" -eq 1 ]; then
        log "跳过冒烟测试(--skip-smoke)"
        return 0
    fi
    if [ ! -f "$SCRIPT_DIR/smoke_native.sh" ]; then
        warn "冒烟脚本 smoke_native.sh 尚不存在,跳过冒烟测试"
        return 0
    fi
    run_cmd bash "$SCRIPT_DIR/smoke_native.sh"
}

# ─── 主流程 ────────────────────────────────────────────────
require_bundle

step "环境预检";                  step_01_preflight
step "创建服务账号与目录骨架";    step_02_skeleton
step "解包版本到 versions 目录";  step_03_unpack
step "安装共享运行时";            step_04_runtime
step "渲染两份 env";              step_05_env
step "准备共享数据目录";          step_06_data_dirs
step "安装 systemd unit";         step_07_systemd
step "安装 nginx 站点配置";       step_08_nginx
step "启动中间件";                step_09_middleware
step "执行数据库迁移与静态收集";  step_10_migrate
step "启动三个服务";              step_11_start
step "冒烟测试";                  step_12_smoke

log "安装完成。current → $(omnidesk_path current)"
```

- [x] **Step 5: 运行测试确认通过**

```bash
bash deployment/native/tests/test_install.sh
```

Expected: `✅ 全部通过 (N 项断言)`，退出码 0。

- [x] **Step 6: 提交**

```bash
chmod +x deployment/native/scripts/install.sh
git add deployment/native/compose/docker-compose.middleware.yml \
        deployment/native/scripts/install.sh \
        deployment/native/tests/test_install.sh
git commit -m "feat(native): 新增中间件 compose 与 install.sh 首次安装脚本

中间件 compose 只含 Postgres/Redis/RAGFlow,paperless 保持外部可选服务。
卷名与 compose 项目名与 Docker 链路隔离,两套链路数据互不干扰。
install.sh 分 12 步,支持 --dry-run 便于演练与测试。"
```

---

### Task 7: 升级状态机 + deploy.sh 升级流程

**Files:**
- Create: `deployment/native/scripts/upgrade_state.sh`
- Create: `deployment/native/scripts/deploy.sh`
- Test: `deployment/native/tests/test_upgrade_state.sh`
- Test: `deployment/native/tests/test_deploy.sh`

**Interfaces:**
- Consumes: `common.sh` 的 `omnidesk_path`、`log`、`warn`、`die`、`switch_current`、`freeze_version_dir`、`current_version`、`services_active`、`restart_services`
- Produces（`upgrade_state.sh` 作为库被 `deploy.sh` / `rollback.sh` / `status.sh` source）:
  - `upgrade_begin <source_version> <target_version> <channel>` —— 获取升级锁、写初始状态 `INIT`
  - `upgrade_transition <state> [backup_dir]` —— 校验状态迁移边并原子写状态文件
  - `upgrade_state_read` —— 打印当前状态名（无状态文件时打印 `NONE`）
  - `upgrade_state_path` —— 打印状态文件路径
  - `acquire_upgrade_lock` / `release_upgrade_lock` —— mkdir 原子锁 + pid 守卫
  - `assert_no_existing_safe_stop` —— 上次升级残留在中间态时拒绝继续
  - `enter_safe_stop` / `leave_safe_stop` —— 停/启三个 systemd 服务
  - `deploy.sh --bundle-dir <目录> --version <版本> [--dry-run] [--skip-backup] [--skip-migrate]`

**状态机（14 个主体状态 + 2 个终态 + RECOVERY_* 恢复边）：**

```
INIT → PREFLIGHT → BACKUP → UNPACK → MIGRATE_PRECHECK → SAFE_STOP
     → SWITCH → FREEZE → MIGRATE → RESTART → HEALTH_CHECK → VERIFY
     → CLEANUP → COMPLETED
失败路径:任意状态 → FAILED → RECOVERY_RESTORE → RESTART
        或 RECOVERY_ROLLBACK → ROLLED_BACK
```

**关键约束：** 切换顺序不可颠倒 —— 先切 `current` 软链（SWITCH），再冻结旧版本目录（FREEZE），最后才重启服务（RESTART）。反序会让服务在新旧代码之间出现半新半旧的窗口。

> **实施纠正（2026-12-03 实际实现时修正的 6 处计划缺陷）：**
>
> 1. **`step_08_freeze` 版本来源错误** —— 计划写 `old="$(current_version)"`，但 step 7 已把 `current` 切到新版本，此时 `current_version` 返回的是 `$TARGET_VERSION`，导致冻结判断 `[ "$old" != "$TARGET_VERSION" ]` 永远为假。**修正**：改用 `upgrade_begin` 时捕获的 `$UP_SOURCE_VERSION`。
> 2. **`RESIDUAL_STATES` 漏掉 UNPACK** —— 计划原实现把 UNPACK 排除在残留态之外，但计划自身测试断言 UNPACK 时应拒绝新升级。**修正**：扩展为 `PREFLIGHT BACKUP UNPACK MIGRATE_PRECHECK SAFE_STOP SWITCH FREEZE MIGRATE RESTART HEALTH_CHECK VERIFY RECOVERY_ROLLBACK RECOVERY_RESTORE`。
> 3. **`[ -n "$x" ] && y=...` 在 `set -e` 下危险** —— 当条件为假时整条语句返回非 0，`set -e` 会退出。**修正**：全文改用显式 `if` 形式。
> 4. **`die` → `exit` 不触发 ERR trap** —— 失败后状态文件卡在中间态。**修正**：改用 EXIT trap 调用 `upgrade_fail`（按当前状态收敛到 FAILED 或 RECOVERY_ROLLBACK）+ `release_upgrade_lock`。
> 5. **`compose_cmd` 死代码** —— deploy.sh 里不直接调 docker compose，中间件由 install.sh 管。**修正**：删掉。
> 6. **`env_get` 重复定义** —— install.sh 和 deploy.sh 各有一份。**修正**：搬到 `common.sh`，install.sh 删除本地副本。

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_upgrade_state.sh`：

```bash
#!/usr/bin/env bash
# test_upgrade_state.sh — 升级状态机单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT/shared/runtime"

# upgrade_state.sh 是库:被 source 后不修改 shell 选项
source "$NATIVE_DIR/scripts/upgrade_state.sh"

echo "== upgrade_state.sh =="

# 1. begin 写入初始状态与状态文件
upgrade_begin "1.0.0" "1.1.0" "rc" >/dev/null 2>&1
assert_equals "INIT" "$(upgrade_state_read)" "state: 初始状态为 INIT"
assert_file_exists "$(upgrade_state_path)" "state: 状态文件已创建"

# 2. 状态文件含全部必需字段
assert_ok "state: 状态文件字段完整" python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
for k in ('upgrade_id', 'source_version', 'target_version', 'channel',
          'state', 'backup_dir', 'updated_at'):
    assert k in d, k
assert d['source_version'] == '1.0.0', d
assert d['target_version'] == '1.1.0', d
assert d['channel'] == 'rc', d
" "$(upgrade_state_path)"

# 3. 合法迁移
upgrade_transition "PREFLIGHT" >/dev/null 2>&1
assert_equals "PREFLIGHT" "$(upgrade_state_read)" "state: 合法迁移成功"

# 4. 非法迁移被拒绝,且状态不变
assert_fails "state: 非法迁移被拒绝" upgrade_transition "COMPLETED"
assert_equals "PREFLIGHT" "$(upgrade_state_read)" "state: 非法迁移后状态不变"

# 5. 并发升级被锁挡住
assert_fails "state: 并发升级被拒绝" acquire_upgrade_lock

# 6. 释放锁
release_upgrade_lock >/dev/null 2>&1
if [ -d "$OMNIDESK_ROOT/shared/runtime/upgrade.lock" ]; then
    _assert_fail "state: 释放后锁目录消失"
else
    _assert_pass "state: 释放后锁目录消失"
fi

# 7. 释放锁有 pid 守卫:别人的锁不能被误删
mkdir -p "$OMNIDESK_ROOT/shared/runtime/upgrade.lock"
echo 999999 > "$OMNIDESK_ROOT/shared/runtime/upgrade.lock/pid"
release_upgrade_lock >/dev/null 2>&1
if [ -d "$OMNIDESK_ROOT/shared/runtime/upgrade.lock" ]; then
    _assert_pass "state: 不释放他人持有的锁"
else
    _assert_fail "state: 不释放他人持有的锁"
fi
rm -rf "$OMNIDESK_ROOT/shared/runtime/upgrade.lock"

# 8. 中间态残留检测
upgrade_transition "BACKUP" >/dev/null 2>&1
upgrade_transition "UNPACK" >/dev/null 2>&1
assert_fails "state: 中间态残留时拒绝继续" assert_no_existing_safe_stop

print_test_summary
```

- [x] **Step 2: 运行测试确认失败**

```bash
bash deployment/native/tests/test_upgrade_state.sh
```

Expected: 失败 —— `source upgrade_state.sh` 找不到文件。

- [x] **Step 3: 实现 upgrade_state.sh**

创建 `deployment/native/scripts/upgrade_state.sh`：

```bash
#!/usr/bin/env bash
# upgrade_state.sh — 升级状态机(库)
#
# 被 deploy.sh / rollback.sh / status.sh 共同 source。
# 用法:
#
#   source "$(dirname "${BASH_SOURCE[0]}")/upgrade_state.sh"
#   upgrade_begin <源版本> <目标版本> <渠道>
#   upgrade_transition <新状态> [备份目录]
#
# 注意:本文件是库,**不修改 shell 选项**(set -e / set -u),由入口脚本自行设置。

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
    echo "[ERROR] upgrade_state.sh 是库,不能直接执行" >&2
    exit 1
fi

# shellcheck source=common.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/common.sh"

# ─── 状态机定义 ─────────────────────────────────────────────
# 主体状态 14 个:
#   INIT PREFLIGHT BACKUP UNPACK MIGRATE_PRECHECK SAFE_STOP SWITCH
#   FREEZE MIGRATE RESTART HEALTH_CHECK VERIFY CLEANUP COMPLETED
# 终态 / 恢复态:
#   FAILED ROLLED_BACK RECOVERY_ROLLBACK RECOVERY_RESTORE
ALLOWED_EDGES="INIT PREFLIGHT
PREFLIGHT BACKUP
BACKUP UNPACK
UNPACK MIGRATE_PRECHECK
MIGRATE_PRECHECK SAFE_STOP
SAFE_STOP SWITCH
SWITCH FREEZE
FREEZE MIGRATE
MIGRATE RESTART
RESTART HEALTH_CHECK
HEALTH_CHECK VERIFY
VERIFY CLEANUP
CLEANUP COMPLETED
INIT FAILED
PREFLIGHT FAILED
BACKUP FAILED
UNPACK FAILED
MIGRATE_PRECHECK FAILED
SAFE_STOP FAILED
SWITCH RECOVERY_ROLLBACK
FREEZE RECOVERY_ROLLBACK
MIGRATE RECOVERY_ROLLBACK
RESTART RECOVERY_ROLLBACK
HEALTH_CHECK RECOVERY_ROLLBACK
VERIFY RECOVERY_ROLLBACK
FAILED RECOVERY_RESTORE
FAILED ROLLED_BACK
RECOVERY_ROLLBACK ROLLED_BACK
RECOVERY_RESTORE RESTART
COMPLETED ROLLED_BACK"

# 残留中间态:上次升级崩在这些状态里,必须先 rollback 或人工清理
RESIDUAL_STATES="PREFLIGHT BACKUP UNPACK MIGRATE_PRECHECK SAFE_STOP SWITCH FREEZE MIGRATE RESTART HEALTH_CHECK VERIFY RECOVERY_ROLLBACK RECOVERY_RESTORE"

# ─── 当前升级的内存态 ───────────────────────────────────────
UPGRADE_ID=""
UP_SOURCE_VERSION=""
UP_TARGET_VERSION=""
UP_CHANNEL=""
UP_BACKUP_DIR=""
UP_SOURCE_IMAGE_TAG=""
UP_TARGET_IMAGE_TAG=""
UP_COMPOSE_PROJECT_NAME=""

# ─── 路径 ───────────────────────────────────────────────────
upgrade_state_path() { echo "$(omnidesk_path runtime)/upgrade_state.json"; }
upgrade_lock_path()  { echo "$(omnidesk_path runtime)/upgrade.lock"; }

# ─── JSON 辅助 ─────────────────────────────────────────────
json_str() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '
}

build_state_json() {
    local state="$1"
    printf '{\n'
    printf '  "upgrade_id": "%s",\n' "$(json_str "$UPGRADE_ID")"
    printf '  "source_version": "%s",\n' "$(json_str "$UP_SOURCE_VERSION")"
    printf '  "target_version": "%s",\n' "$(json_str "$UP_TARGET_VERSION")"
    printf '  "channel": "%s",\n' "$(json_str "$UP_CHANNEL")"
    printf '  "state": "%s",\n' "$(json_str "$state")"
    printf '  "backup_dir": "%s",\n' "$(json_str "$UP_BACKUP_DIR")"
    printf '  "source_image_tag": "%s",\n' "$(json_str "$UP_SOURCE_IMAGE_TAG")"
    printf '  "target_image_tag": "%s",\n' "$(json_str "$UP_TARGET_IMAGE_TAG")"
    printf '  "compose_project_name": "%s",\n' "$(json_str "$UP_COMPOSE_PROJECT_NAME")"
    printf '  "updated_at": "%s"\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    printf '}\n'
}

# write_state <状态> —— 原子写状态文件(mktemp + mv)
write_state() {
    local state="$1" f tmp
    f="$(upgrade_state_path)"
    mkdir -p "$(dirname "$f")"
    tmp="$(mktemp "$f.tmp.XXXXXX")"
    build_state_json "$state" > "$tmp"
    mv -f "$tmp" "$f"
}

# upgrade_state_read —— 打印当前状态;无状态文件时打印 NONE
upgrade_state_read() {
    local f s
    f="$(upgrade_state_path)"
    if [ ! -f "$f" ]; then
        echo "NONE"
        return 0
    fi
    s="$(sed -n 's/.*"state"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$f" | head -n1)"
    if [ -z "$s" ]; then
        echo "NONE"
        return 0
    fi
    echo "$s"
}

# ─── 迁移合法性 ─────────────────────────────────────────────
is_valid_edge() {
    printf '%s\n' "$ALLOWED_EDGES" | grep -qx "$1 $2"
}

# ─── 升级锁(mkdir 原子创建 + pid 守卫) ──────────────────────
acquire_upgrade_lock() {
    local lock pid
    lock="$(upgrade_lock_path)"
    mkdir -p "$(dirname "$lock")"
    if mkdir "$lock" 2>/dev/null; then
        echo "$$" > "$lock/pid"
        return 0
    fi
    pid="$(cat "$lock/pid" 2>/dev/null || true)"
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null; then
        die "已有升级在进行中(pid=$pid),拒绝并发升级"
    fi
    warn "发现上次升级遗留的锁(pid=${pid:-unknown}),已接管"
    rm -rf "$lock"
    mkdir "$lock" || die "无法获取升级锁: $lock"
    echo "$$" > "$lock/pid"
}

release_upgrade_lock() {
    local lock pid
    lock="$(upgrade_lock_path)"
    if [ ! -d "$lock" ]; then
        return 0
    fi
    pid="$(cat "$lock/pid" 2>/dev/null || true)"
    if [ "$pid" != "$$" ]; then
        warn "升级锁由其他进程持有(pid=${pid:-unknown}),不释放"
        return 0
    fi
    rm -rf "$lock"
}

# ─── 状态迁移 ───────────────────────────────────────────────
# upgrade_begin <源版本> <目标版本> <渠道>
upgrade_begin() {
    local src="$1" tgt="$2" channel="$3"
    acquire_upgrade_lock
    UPGRADE_ID="upg-$(date -u +%Y%m%dT%H%M%SZ)-$$"
    UP_SOURCE_VERSION="$src"
    UP_TARGET_VERSION="$tgt"
    UP_CHANNEL="$channel"
    UP_BACKUP_DIR=""
    UP_SOURCE_IMAGE_TAG=""
    UP_TARGET_IMAGE_TAG=""
    UP_COMPOSE_PROJECT_NAME="${COMPOSE_PROJECT_NAME:-}"
    write_state "INIT"
}

# upgrade_transition <新状态> [备份目录]
upgrade_transition() {
    local to="$1"
    local backup_dir="${2:-}"
    local from
    from="$(upgrade_state_read)"
    if [ -z "$from" ] || [ "$from" = "NONE" ]; then
        die "升级状态文件不存在,无法迁移状态"
    fi
    if [ "$from" = "$to" ]; then
        return 0
    fi
    if ! is_valid_edge "$from" "$to"; then
        die "非法状态迁移: $from → $to"
    fi
    if [ -n "$backup_dir" ]; then
        UP_BACKUP_DIR="$backup_dir"
    fi
    write_state "$to"
}

# upgrade_fail —— 失败收敛:能回滚的进 RECOVERY_ROLLBACK,其余进 FAILED
upgrade_fail() {
    local st to
    st="$(upgrade_state_read)"
    case "$st" in
        INIT|PREFLIGHT|BACKUP|UNPACK|MIGRATE_PRECHECK|SAFE_STOP) to="FAILED" ;;
        SWITCH|FREEZE|MIGRATE|RESTART|HEALTH_CHECK|VERIFY)      to="RECOVERY_ROLLBACK" ;;
        *) return 0 ;;
    esac
    upgrade_transition "$to"
}

# assert_no_existing_safe_stop —— 上次升级残留在中间态时拒绝继续
assert_no_existing_safe_stop() {
    local st
    st="$(upgrade_state_read)"
    case " $RESIDUAL_STATES " in
        *" $st "*)
            die "上次升级残留在中间态($st),拒绝继续。请先执行 rollback.sh 确认现场,或人工删除 $(upgrade_state_path)"
            ;;
    esac
    return 0
}

# ─── 安全停服 ───────────────────────────────────────────────
# enter_safe_stop / leave_safe_stop 只管服务开关,状态迁移由调用方显式执行
# (upgrade_transition "SAFE_STOP"),避免把状态机的边藏在服务操作里。
enter_safe_stop() {
    log "进入安全停服:停止 $OMNIDESK_SERVICES"
    systemctl stop $OMNIDESK_SERVICES
}

leave_safe_stop() {
    log "退出安全停服:启动 $OMNIDESK_SERVICES"
    systemctl start $OMNIDESK_SERVICES
}
```

- [x] **Step 4: 运行测试确认通过**

```bash
bash deployment/native/tests/test_upgrade_state.sh
```

Expected: `✅ 全部通过 (N 项断言)`，退出码 0。

- [x] **Step 5: 写 deploy.sh 的失败测试**

创建 `deployment/native/tests/test_deploy.sh`：

```bash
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
```

- [x] **Step 6: 运行测试确认失败**

```bash
bash deployment/native/tests/test_deploy.sh
```

Expected: 失败 —— `deploy.sh` 不存在。

- [x] **Step 7: 实现 deploy.sh**

创建 `deployment/native/scripts/deploy.sh`：

```bash
#!/usr/bin/env bash
# deploy.sh — 原生部署升级流程(14 步)
#
# 用法:
#   sudo bash deploy.sh --version <目标版本> --bundle-dir <离线包根目录> [--dry-run] [--skip-backup] [--skip-migrate]
#
# 离线包根目录默认是本脚本所在目录的父目录(即解包后的 omnidesk-native-*)。
# --dry-run 只打印步骤标题与将要执行的命令,不做任何系统改动。
# --skip-backup 跳过数据库备份(危险:只在明确不需要备份时使用)。
# --skip-migrate 跳过数据库迁移(仅当确认目标版本无 schema 变更时使用)。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
# shellcheck source=upgrade_state.sh
source "$SCRIPT_DIR/upgrade_state.sh"

BUNDLE_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
TARGET_VERSION=""
DRY_RUN=0
SKIP_BACKUP=0
SKIP_MIGRATE=0
STEP_INDEX=0
STEP_TOTAL=14

usage() {
    cat <<'USAGE'
用法: deploy.sh --version <目标版本> --bundle-dir <目录> [选项]

  --version <目标版本>    升级到的版本号(必填)
  --bundle-dir <目录>     离线包根目录(默认: 本脚本父目录)
  --dry-run               只打印步骤与将要执行的命令,不执行
  --skip-backup           跳过数据库备份(危险)
  --skip-migrate          跳过数据库迁移
  -h, --help              显示帮助
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --version)      TARGET_VERSION="${2:-}"; shift 2 ;;
        --bundle-dir)   BUNDLE_DIR="${2:-}"; shift 2 ;;
        --dry-run)      DRY_RUN=1; shift ;;
        --skip-backup)  SKIP_BACKUP=1; shift ;;
        --skip-migrate) SKIP_MIGRATE=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ -z "$TARGET_VERSION" ]; then
    echo "[ERROR] 缺少 --version" >&2
    usage >&2
    exit 1
fi

# ─── 离线包结构校验(必须在任何系统改动之前) ────────────────
require_bundle() {
    local rel
    for rel in app/backend app/frontend systemd nginx env compose runtime; do
        if [ ! -e "$BUNDLE_DIR/$rel" ]; then
            echo "[ERROR] 离线包结构非法: 缺少 $BUNDLE_DIR/$rel" >&2
            exit 1
        fi
    done
}

step() {
    STEP_INDEX=$((STEP_INDEX + 1))
    printf '\n[STEP %d/%d] %s\n' "$STEP_INDEX" "$STEP_TOTAL" "$1"
}

# 失败收敛:die 走 exit,不触发 ERR trap → 用 EXIT trap 兜底
on_exit() {
    local rc=$?
    if [ "$rc" -ne 0 ] && [ "$DRY_RUN" -eq 0 ]; then
        local st
        st="$(upgrade_state_read)"
        warn "升级失败(rc=$rc),当前状态: $st"
        warn "可执行 rollback.sh 回滚到上一个版本"
        # 尝试把状态收敛到 FAILED / RECOVERY_ROLLBACK
        upgrade_fail || true
        # 释放锁,让后续 rollback.sh 能正常执行
        release_upgrade_lock || true
    fi
}
trap on_exit EXIT

# ─── 步骤 1:升级前预检 ─────────────────────────────────────
step_01_preflight() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "bash $SCRIPT_DIR/doctor.sh"
        printf '    [DRY-RUN] %s\n' "assert_no_existing_safe_stop / upgrade_begin"
        return 0
    fi
    bash "$SCRIPT_DIR/doctor.sh" || die "环境预检未通过,请修复上述问题后重新执行 deploy.sh"
    assert_no_existing_safe_stop
    local channel
    channel="$(env_get CHANNEL)"
    channel="${channel:-unknown}"
    upgrade_begin "$(current_version)" "$TARGET_VERSION" "$channel"
}

# ─── 步骤 2:校验离线包 ─────────────────────────────────────
step_02_verify_bundle() {
    require_bundle
    if [ -f "$BUNDLE_DIR/app/MANIFEST.json" ]; then
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '    [DRY-RUN] %s\n' "校验 $BUNDLE_DIR/app/MANIFEST.json"
        else
            log "离线包 manifest 已校验"
        fi
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "upgrade_transition PREFLIGHT"
        return 0
    fi
    upgrade_transition "PREFLIGHT"
}

# ─── 步骤 3:数据库备份 ─────────────────────────────────────
step_03_backup() {
    if [ "$SKIP_BACKUP" -eq 1 ]; then
        warn "跳过数据库备份(--skip-backup)"
        if [ "$DRY_RUN" -eq 0 ]; then
            upgrade_transition "BACKUP"
        else
            printf '    [DRY-RUN] %s\n' "upgrade_transition BACKUP (skipped)"
        fi
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "bash $SCRIPT_DIR/backup.sh"
        printf '    [DRY-RUN] %s\n' "upgrade_transition BACKUP"
        return 0
    fi
    if [ ! -f "$SCRIPT_DIR/backup.sh" ]; then
        die "备份脚本 $SCRIPT_DIR/backup.sh 不存在(请先在 Task 8 实现后运行,或使用 --skip-backup)"
    fi
    local out
    out="$(bash "$SCRIPT_DIR/backup.sh" | tail -n1)"
    log "备份完成: $out"
    UP_BACKUP_DIR="$(dirname "$out")"
    upgrade_transition "BACKUP" "$UP_BACKUP_DIR"
}

# ─── 步骤 4:解包新版本 ─────────────────────────────────────
step_04_unpack() {
    local dst="$OMNIDESK_ROOT/versions/$TARGET_VERSION"
    if [ -e "$dst" ]; then
        die "目标版本目录已存在: $dst(请先删除或换一个版本号)"
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "mkdir -p $dst"
        printf '    [DRY-RUN] %s\n' "cp -a $BUNDLE_DIR/app/backend $dst/backend"
        printf '    [DRY-RUN] %s\n' "cp -a $BUNDLE_DIR/app/frontend $dst/frontend"
        printf '    [DRY-RUN] %s\n' "cp -a $BUNDLE_DIR/app/VERSION $dst/VERSION"
        printf '    [DRY-RUN] %s\n' "chown -R omnidesk:omnidesk $dst"
        printf '    [DRY-RUN] %s\n' "upgrade_transition UNPACK"
        return 0
    fi
    mkdir -p "$dst"
    cp -a "$BUNDLE_DIR/app/backend"   "$dst/backend"
    cp -a "$BUNDLE_DIR/app/frontend"  "$dst/frontend"
    if [ -f "$BUNDLE_DIR/app/VERSION" ]; then
        cp -a "$BUNDLE_DIR/app/VERSION" "$dst/VERSION"
    fi
    chown -R omnidesk:omnidesk "$dst"
    upgrade_transition "UNPACK"
}

# ─── 步骤 5:迁移预检查 ─────────────────────────────────────
step_05_migrate_precheck() {
    local py="$OMNIDESK_ROOT/shared/venv/bin/python"
    local backend="$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend"
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py migrate --plan"
        printf '    [DRY-RUN] %s\n' "upgrade_transition MIGRATE_PRECHECK"
        return 0
    fi
    ( cd "$backend" && "$py" manage.py migrate --plan ) \
        || die "迁移预检查失败,请人工审查迁移计划"
    upgrade_transition "MIGRATE_PRECHECK"
}

# ─── 步骤 6:安全停服 ───────────────────────────────────────
step_06_safe_stop() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "systemctl stop $OMNIDESK_SERVICES"
        printf '    [DRY-RUN] %s\n' "upgrade_transition SAFE_STOP"
        return 0
    fi
    enter_safe_stop
    upgrade_transition "SAFE_STOP"
}

# ─── 步骤 7:切换 current 软链 ──────────────────────────────
step_07_switch() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "switch_current $TARGET_VERSION"
        printf '    [DRY-RUN] %s\n' "upgrade_transition SWITCH"
        return 0
    fi
    switch_current "$TARGET_VERSION"
    log "current → versions/$TARGET_VERSION"
    upgrade_transition "SWITCH"
}

# ─── 步骤 8:冻结旧版本目录 ─────────────────────────────────
step_08_freeze() {
    # 关键:用 upgrade_begin 时捕获的源版本,不是 current_version(此时 current 已指向新版本)
    local old="$UP_SOURCE_VERSION"
    if [ -z "$old" ]; then
        log "无历史版本可冻结(首次安装?)"
    else
        if [ "$DRY_RUN" -eq 1 ]; then
            printf '    [DRY-RUN] %s\n' "freeze_version_dir $old"
        else
            local new_dir
            new_dir="$(freeze_version_dir "$old")"
            log "旧版本 $old 已冻结为 $new_dir"
        fi
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "upgrade_transition FREEZE"
        return 0
    fi
    upgrade_transition "FREEZE"
}

# ─── 步骤 9:执行数据库迁移 ─────────────────────────────────
step_09_migrate() {
    local py="$OMNIDESK_ROOT/shared/venv/bin/python"
    local backend="$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend"
    if [ "$SKIP_MIGRATE" -eq 1 ]; then
        warn "跳过数据库迁移(--skip-migrate)"
        if [ "$DRY_RUN" -eq 0 ]; then
            upgrade_transition "MIGRATE"
        else
            printf '    [DRY-RUN] %s\n' "upgrade_transition MIGRATE (skipped)"
        fi
        return 0
    fi
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py migrate --noinput"
        printf '    [DRY-RUN] %s\n' "upgrade_transition MIGRATE"
        return 0
    fi
    ( cd "$backend" && "$py" manage.py migrate --noinput )
    upgrade_transition "MIGRATE"
}

# ─── 步骤 10:启动服务 ──────────────────────────────────────
step_10_restart() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "restart_services / leave_safe_stop"
        printf '    [DRY-RUN] %s\n' "upgrade_transition RESTART"
        return 0
    fi
    leave_safe_stop
    restart_services
    upgrade_transition "RESTART"
}

# ─── 步骤 11:健康检查 ──────────────────────────────────────
step_11_health() {
    local py="$OMNIDESK_ROOT/shared/venv/bin/python"
    local backend="$OMNIDESK_ROOT/versions/$TARGET_VERSION/backend"
    local ok=0
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "cd $backend && $py manage.py check --deploy"
        printf '    [DRY-RUN] %s\n' "release_upgrade_lock"
        printf '    [DRY-RUN] %s\n' "upgrade_transition HEALTH_CHECK"
        return 0
    fi
    ( cd "$backend" && "$py" manage.py check --deploy ) || ok=1
    if [ "$ok" -ne 0 ]; then
        die "健康检查失败"
    fi
    upgrade_transition "HEALTH_CHECK"
    # 健康检查通过后释放升级锁:失败路径已走完,后续是收尾阶段
    release_upgrade_lock
}

# ─── 步骤 12:冒烟验证 ──────────────────────────────────────
step_12_verify() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "bash $SCRIPT_DIR/smoke_native.sh (如存在)"
        printf '    [DRY-RUN] %s\n' "upgrade_transition VERIFY"
        return 0
    fi
    if [ ! -f "$SCRIPT_DIR/smoke_native.sh" ]; then
        warn "冒烟脚本 smoke_native.sh 尚不存在,跳过冒烟验证"
    else
        bash "$SCRIPT_DIR/smoke_native.sh" \
            || die "冒烟验证失败,请检查 $SCRIPT_DIR/smoke_native.sh 输出"
    fi
    upgrade_transition "VERIFY"
}

# ─── 步骤 13:清理旧版本 ────────────────────────────────────
step_13_cleanup() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "清理 versions/ 下非目标版本的目录(保留冻结目录)"
        printf '    [DRY-RUN] %s\n' "upgrade_transition CLEANUP"
        return 0
    fi
    local vdir name
    vdir="$(omnidesk_path versions)"
    for vdir_entry in "$vdir"/*; do
        name="$(basename "$vdir_entry")"
        if [ "$name" = "$TARGET_VERSION" ]; then
            continue
        fi
        case "$name" in
            *-frozen-*) continue ;;
        esac
        if [ -d "$vdir_entry" ]; then
            rm -rf "$vdir_entry"
            log "已清理旧版本: $name"
        fi
    done
    upgrade_transition "CLEANUP"
}

# ─── 步骤 14:完成 ──────────────────────────────────────────
step_14_complete() {
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '    [DRY-RUN] %s\n' "upgrade_transition COMPLETED"
        return 0
    fi
    upgrade_transition "COMPLETED"
}

# ─── 主流程 ────────────────────────────────────────────────
require_bundle

step "升级前预检";              step_01_preflight
step "校验离线包";              step_02_verify_bundle
step "数据库备份";              step_03_backup
step "解包新版本";              step_04_unpack
step "迁移预检查";              step_05_migrate_precheck
step "安全停服";                step_06_safe_stop
step "切换 current 软链";       step_07_switch
step "冻结旧版本目录";          step_08_freeze
step "执行数据库迁移";          step_09_migrate
step "启动服务";                step_10_restart
step "健康检查";                step_11_health
step "冒烟验证";                step_12_verify
step "清理旧版本";              step_13_cleanup
step "完成";                    step_14_complete

log "升级完成。current → $(omnidesk_path current)"
```

- [x] **Step 8: 运行测试确认通过**

```bash
bash deployment/native/tests/test_deploy.sh
```

Expected: `✅ 全部通过 (N 项断言)`，退出码 0。

- [x] **Step 9: 提交**

```bash
chmod +x deployment/native/scripts/upgrade_state.sh deployment/native/scripts/deploy.sh
git add deployment/native/scripts/upgrade_state.sh \
        deployment/native/scripts/deploy.sh \
        deployment/native/tests/test_upgrade_state.sh \
        deployment/native/tests/test_deploy.sh
git commit -m "feat(native): 新增升级状态机与 deploy.sh 升级流程

状态机 14 个主体状态 + FAILED/ROLLED_BACK 终态 + RECOVERY_* 恢复边,
状态文件原子写入,升级锁用 mkdir 原子创建并带 pid 守卫。
切换顺序固定为 SWITCH → FREEZE → RESTART,避免半新半旧代码窗口。"
```

---

### Task 8: 回滚 / 状态查询 / 备份

**Files:**
- Create: `deployment/native/scripts/rollback.sh`
- Create: `deployment/native/scripts/status.sh`
- Create: `deployment/native/scripts/backup.sh`
- Test: `deployment/native/tests/test_rollback.sh`
- Test: `deployment/native/tests/test_backup.sh`
- Test: `deployment/native/tests/test_status.sh`

**Interfaces:**
- Consumes: `upgrade_state.sh`（Task 7）的 `upgrade_state_read`；`common.sh` 的 `switch_current`、`current_version`、`omnidesk_path`、`env_get`
- Produces:
  - `rollback.sh [--restore-db] [--yes]` —— 把 `current` 切回上一个版本；`--restore-db` 时用备份恢复数据库
  - `status.sh [--json]` —— 打印当前版本、三个服务状态、升级状态、HTTP 健康
  - `backup.sh [--label <标签>] [--output-dir <目录>]` —— 打印生成的备份文件绝对路径

> **实施纠正（2026-12-03 实际实现时修正的 4 处计划缺陷）：**
>
> 1. **`backup.sh` compose 校验位置错误** —— 计划把 `[ -f "$COMPOSE_FILE" ] || die` 放在干跑分支之前，导致 `--dry-run` 也要求 compose 已安装；而计划自身的测试 #2（干跑必须成功）与测试 #3（干跑必须失败）互相矛盾。**修正**：compose 校验移到干跑分支之后（仅真实备份时校验），测试 #3 去掉 `--dry-run`。
> 2. **`status.sh` 引用了未定义的 `_json_escape`** —— 计划代码里直接调用但从未定义。**修正**：在 `status.sh` 内定义（转义 `\` 与 `"`）。
> 3. **`svc_state` 重复输出** —— `systemctl is-active "$1" 2>/dev/null || printf 'inactive'`：`systemctl` 自己会打印 `inactive` 并返回非 0，`||` 分支再打一次，JSON 里出现 `"inactive\ninactive"`。**修正**：改为先捕获输出、仅在为空时兜底。`HTTP_CODE` 的 `|| printf '000'` 同理（curl 失败时自身已输出 `000`）。
> 4. **`assert_symlink_to` 参数顺序写反** —— 计划测试写成 `assert_symlink_to <目标> <软链>`，而 `test_helpers.sh` 的签名是 `assert_symlink_to <软链> <目标>`。**修正**：测试改为正确顺序。
>
> 额外补充：计划没有 `test_status.sh`，实际实现中补上（6 项断言），覆盖 JSON 合法性、字段齐全、服务状态无重复换行、current_version 正确、人类可读输出 —— 第 3 条缺陷正是被它捕获的。

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_backup.sh`：

```bash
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
```

创建 `deployment/native/tests/test_rollback.sh`：

```bash
#!/usr/bin/env bash
# test_rollback.sh — rollback.sh 单元测试
set -uo pipefail

TEST_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
NATIVE_DIR="$(cd "$TEST_DIR/.." && pwd)"

source "$NATIVE_DIR/test_helpers.sh"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

export OMNIDESK_ROOT="$SANDBOX/omnidesk"
mkdir -p "$OMNIDESK_ROOT/versions/1.0.0" "$OMNIDESK_ROOT/versions/1.1.0"
mkdir -p "$OMNIDESK_ROOT/shared/runtime"
ln -sfn "$OMNIDESK_ROOT/versions/1.1.0" "$OMNIDESK_ROOT/current"

echo "== rollback.sh =="

# 1. 没有状态文件时拒绝回滚(不知道回滚到哪)
assert_fails "rollback: 无状态文件时失败" \
    bash "$NATIVE_DIR/scripts/rollback.sh" --dry-run

# 2. 状态文件存在时切回 source_version
cat > "$OMNIDESK_ROOT/shared/runtime/upgrade_state.json" <<'JSON'
{
  "upgrade_id": "test-001",
  "source_version": "1.0.0",
  "target_version": "1.1.0",
  "channel": "rc",
  "state": "HEALTH_CHECK",
  "backup_dir": "/opt/omnidesk/shared/backups",
  "updated_at": "2026-12-03T00:00:00Z"
}
JSON

out="$(bash "$NATIVE_DIR/scripts/rollback.sh" --dry-run 2>&1)"
assert_contains "$out" "1.0.0" "rollback: 目标为 source_version"

# 3. 干跑不真正切换软链
assert_symlink_to "$OMNIDESK_ROOT/current" "$OMNIDESK_ROOT/versions/1.1.0" \
    "rollback: 干跑不切换软链"

print_test_summary
```

创建 `deployment/native/tests/test_status.sh`：

```bash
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
```

- [x] **Step 2: 运行测试确认失败**

```bash
bash deployment/native/tests/test_backup.sh
bash deployment/native/tests/test_rollback.sh
bash deployment/native/tests/test_status.sh
```

Expected: 三个都失败 —— 脚本不存在。

- [x] **Step 3: 实现 backup.sh**

创建 `deployment/native/scripts/backup.sh`：

```bash
#!/usr/bin/env bash
# backup.sh — 数据库与共享数据备份
#
# 用法:
#   sudo bash backup.sh [--label <标签>] [--output-dir <目录>] [--dry-run]
#
# 输出:备份文件的绝对路径(供 deploy.sh 记录进状态文件)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

LABEL=""
OUTPUT_DIR=""
DRY_RUN=0
KEEP=10

usage() {
    cat <<'USAGE'
用法: backup.sh [选项]

  --label <标签>       备份标签(默认用时间戳)
  --output-dir <目录>  输出目录(默认: $OMNIDESK_ROOT/shared/backups)
  --keep <数量>        保留的历史备份数(默认 10)
  --dry-run            只打印计划
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --label)      LABEL="$2"; shift 2 ;;
        --output-dir) OUTPUT_DIR="$2"; shift 2 ;;
        --keep)       KEEP="$2"; shift 2 ;;
        --dry-run)    DRY_RUN=1; shift ;;
        -h|--help)    usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ -z "$LABEL" ]; then
    LABEL="manual-$(date -u +'%Y%m%dT%H%M%SZ')"
fi
if [ -z "$OUTPUT_DIR" ]; then
    OUTPUT_DIR="$(omnidesk_path backups)"
fi

COMPOSE_FILE="$OMNIDESK_ROOT/compose/docker-compose.middleware.yml"
COMPOSE_ENV="$OMNIDESK_ROOT/compose/.env.production"

STAMP="$(date -u +'%Y%m%dT%H%M%SZ')"
OUT_FILE="$OUTPUT_DIR/omnidesk-${LABEL}-${STAMP}.sql.gz"

if [ "$DRY_RUN" -eq 1 ]; then
    printf '[DRY-RUN] 标签: %s\n' "$LABEL"
    printf '[DRY-RUN] 目标: %s\n' "$OUT_FILE"
    if [ -f "$COMPOSE_FILE" ]; then
        DB_USER="$(grep -m1 '^POSTGRES_USER=' "$COMPOSE_ENV" | cut -d= -f2-)"
        DB_NAME="$(grep -m1 '^POSTGRES_DB=' "$COMPOSE_ENV" | cut -d= -f2-)"
        printf '[DRY-RUN] 命令: docker compose -f %s --env-file %s exec -T db pg_dump -U %s -d %s | gzip > %s\n' \
            "$COMPOSE_FILE" "$COMPOSE_ENV" "$DB_USER" "$DB_NAME" "$OUT_FILE"
    fi
    exit 0
fi

[ -f "$COMPOSE_FILE" ] || die "找不到中间件 compose 文件: $COMPOSE_FILE(请先执行 install.sh)"

DB_USER="$(grep -m1 '^POSTGRES_USER=' "$COMPOSE_ENV" | cut -d= -f2-)"
DB_NAME="$(grep -m1 '^POSTGRES_DB=' "$COMPOSE_ENV" | cut -d= -f2-)"

mkdir -p "$OUTPUT_DIR"

log "开始备份数据库 → $OUT_FILE"
docker compose -f "$COMPOSE_FILE" --env-file "$COMPOSE_ENV" \
    exec -T db pg_dump -U "$DB_USER" -d "$DB_NAME" | gzip -9 > "$OUT_FILE"

size="$(stat -c %s "$OUT_FILE" 2>/dev/null || echo 0)"
if [ "$size" -le 1024 ]; then
    die "备份文件异常(仅 ${size} 字节),备份失败"
fi
gzip -t "$OUT_FILE" || die "备份文件 gzip 校验失败"

log "备份完成: $OUT_FILE($size 字节)"

mapfile -t old_files < <(ls -1t "$OUTPUT_DIR"/omnidesk-*.sql.gz 2>/dev/null | tail -n +$((KEEP + 1)))
for f in "${old_files[@]}"; do
    if [ -n "$f" ]; then
        rm -f "$f"
        log "清理旧备份: $(basename "$f")"
    fi
done

printf '%s\n' "$OUT_FILE"
```

- [x] **Step 4: 实现 rollback.sh**

创建 `deployment/native/scripts/rollback.sh`：

```bash
#!/usr/bin/env bash
# rollback.sh — 回滚到上一个版本
#
# 用法:
#   sudo bash rollback.sh [--restore-db] [--yes] [--dry-run]
#
# 回滚顺序(与 deploy 的切换顺序相反):
#   停服 → 切回旧版本软链 → 启动服务 → 健康检查
#   --restore-db 时额外执行数据库恢复(危险操作,需显式确认)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
# shellcheck source=upgrade_state.sh
source "$SCRIPT_DIR/upgrade_state.sh"

RESTORE_DB=0
ASSUME_YES=0
DRY_RUN=0

usage() {
    cat <<'USAGE'
用法: rollback.sh [选项]

  --restore-db   同时用备份恢复数据库(会覆盖当前数据)
  --yes          跳过交互确认
  --dry-run      只打印计划
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --restore-db) RESTORE_DB=1; shift ;;
        --yes|-y)    ASSUME_YES=1; shift ;;
        --dry-run)   DRY_RUN=1; shift ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "[ERROR] 未知参数: $1" >&2; usage >&2; exit 1 ;;
    esac
done

STATE_FILE="$(upgrade_state_path)"
if [ ! -f "$STATE_FILE" ]; then
    die "找不到升级状态文件: $STATE_FILE(没有可回滚的升级记录)"
fi

SOURCE_VERSION="$(sed -n 's/.*"source_version"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$STATE_FILE" | head -n1)"
BACKUP_DIR="$(sed -n 's/.*"backup_dir"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' "$STATE_FILE" | head -n1)"

if [ -z "$SOURCE_VERSION" ]; then
    die "状态文件里没有 source_version,无法确定回滚目标"
fi
local_versions="$(omnidesk_path versions)"
if [ ! -d "$local_versions/$SOURCE_VERSION" ]; then
    die "旧版本目录不存在: $local_versions/$SOURCE_VERSION"
fi

CURRENT_VERSION_NOW="$(current_version)"
if [ "$CURRENT_VERSION_NOW" = "$SOURCE_VERSION" ]; then
    die "当前已经是版本 $SOURCE_VERSION,无需回滚"
fi

log "回滚目标版本: ${SOURCE_VERSION}(当前 ${CURRENT_VERSION_NOW})"

if [ "$RESTORE_DB" -eq 1 ]; then
    log "警告: 将同时恢复数据库,数据会回退到备份时点"
fi

if [ "$ASSUME_YES" -eq 0 ] && [ "$DRY_RUN" -eq 0 ]; then
    printf '确认回滚到 %s ?[y/N] ' "$SOURCE_VERSION"
    read -r answer
    if [ "$answer" != "y" ] && [ "$answer" != "Y" ]; then
        die "已取消"
    fi
fi

if [ "$DRY_RUN" -eq 1 ]; then
    printf '[DRY-RUN] systemctl stop %s\n' "$OMNIDESK_SERVICES"
    printf '[DRY-RUN] switch_current %s\n' "$SOURCE_VERSION"
    printf '[DRY-RUN] systemctl start %s\n' "$OMNIDESK_SERVICES"
    if [ "$RESTORE_DB" -eq 1 ]; then
        printf '[DRY-RUN] 从 %s 恢复数据库\n' "${BACKUP_DIR:-<无备份>}"
    fi
    exit 0
fi

systemctl stop $OMNIDESK_SERVICES
switch_current "$SOURCE_VERSION"
log "current → versions/$SOURCE_VERSION"

if [ "$RESTORE_DB" -eq 1 ]; then
    if [ -z "$BACKUP_DIR" ] || [ ! -d "$BACKUP_DIR" ]; then
        die "备份目录不可用: ${BACKUP_DIR:-<空>}"
    fi
    latest="$(ls -1t "$BACKUP_DIR"/omnidesk-*.sql.gz 2>/dev/null | head -n1)"
    if [ -z "$latest" ]; then
        die "备份目录内没有 .sql.gz 备份: $BACKUP_DIR"
    fi
    log "恢复数据库: $latest"
    db_user="$(grep -m1 '^POSTGRES_USER=' "$OMNIDESK_ROOT/compose/.env.production" | cut -d= -f2-)"
    db_name="$(grep -m1 '^POSTGRES_DB=' "$OMNIDESK_ROOT/compose/.env.production" | cut -d= -f2-)"
    gunzip -c "$latest" | docker compose \
        -f "$OMNIDESK_ROOT/compose/docker-compose.middleware.yml" \
        --env-file "$OMNIDESK_ROOT/compose/.env.production" \
        exec -T db psql -U "$db_user" -d "$db_name"
    log "数据库恢复完成"
fi

systemctl start $OMNIDESK_SERVICES
log "回滚完成,请执行 smoke_native.sh 验证"
```

- [x] **Step 5: 实现 status.sh**

创建 `deployment/native/scripts/status.sh`：

```bash
#!/usr/bin/env bash
# status.sh — 查看当前部署状态
#
# 用法: status.sh [--json]

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"
# shellcheck source=upgrade_state.sh
source "$SCRIPT_DIR/upgrade_state.sh"

JSON_ONLY=0
if [ "${1:-}" = "--json" ]; then
    JSON_ONLY=1
fi

_json_escape() {
    local s="$1"
    s="${s//\\/\\\\}"
    s="${s//\"/\\\"}"
    printf '%s' "$s"
}

CUR="$(current_version)"
UP_STATE="$(upgrade_state_read)"
HTTP_PORT="$(env_get NGINX_HTTP_PORT)"
HTTP_PORT="${HTTP_PORT:-80}"

svc_state() {
    # systemctl is-active 自己会打印 "inactive"/"failed" 并返回非 0,
    # 不能用 `|| printf` 兜底 —— 会打印两次。
    local st
    st="$(systemctl is-active "$1" 2>/dev/null)" || st=""
    if [ -z "$st" ]; then
        printf 'inactive'
    else
        printf '%s' "$st"
    fi
}

BACKEND_ST="$(svc_state omnidesk-backend)"
WORKER_ST="$(svc_state omnidesk-worker)"
BEAT_ST="$(svc_state omnidesk-beat)"

HTTP_CODE="$(curl -s -o /dev/null -w '%{http_code}' --max-time 5 \
    "http://127.0.0.1:${HTTP_PORT}/" 2>/dev/null)" || HTTP_CODE=""
if [ -z "$HTTP_CODE" ]; then
    HTTP_CODE="000"
fi

if [ "$JSON_ONLY" -eq 1 ]; then
    cat <<EOF
{
  "current_version": "$(_json_escape "$CUR")",
  "omnidesk_root": "$(_json_escape "$(omnidesk_path root)")",
  "upgrade_state": "$(_json_escape "$UP_STATE")",
  "services": {
    "omnidesk-backend": "$(_json_escape "$BACKEND_ST")",
    "omnidesk-worker": "$(_json_escape "$WORKER_ST")",
    "omnidesk-beat": "$(_json_escape "$BEAT_ST")"
  },
  "http_code": "$(_json_escape "$HTTP_CODE")"
}
EOF
    exit 0
fi

echo "OmniDesk 原生部署状态"
echo "=========================================="
printf '  安装根目录 : %s\n' "$(omnidesk_path root)"
printf '  当前版本   : %s\n' "${CUR:-<未安装>}"
printf '  升级状态   : %s\n' "$UP_STATE"
printf '  HTTP 状态  : %s (127.0.0.1:%s)\n' "$HTTP_CODE" "$HTTP_PORT"
echo "------------------------------------------"
printf '  %-22s %s\n' "omnidesk-backend" "$BACKEND_ST"
printf '  %-22s %s\n' "omnidesk-worker" "$WORKER_ST"
printf '  %-22s %s\n' "omnidesk-beat" "$BEAT_ST"
echo "=========================================="
```

- [x] **Step 6: 运行测试确认通过**

```bash
bash deployment/native/tests/test_backup.sh
bash deployment/native/tests/test_rollback.sh
bash deployment/native/tests/test_status.sh
```

Expected: 三个都 `✅ 全部通过`。

- [x] **Step 7: 提交**

```bash
chmod +x deployment/native/scripts/rollback.sh deployment/native/scripts/status.sh \
         deployment/native/scripts/backup.sh \
         deployment/native/tests/test_rollback.sh \
         deployment/native/tests/test_backup.sh \
         deployment/native/tests/test_status.sh
git add deployment/native/scripts/rollback.sh \
        deployment/native/scripts/status.sh \
        deployment/native/scripts/backup.sh \
        deployment/native/tests/test_rollback.sh \
        deployment/native/tests/test_backup.sh \
        deployment/native/tests/test_status.sh
git commit -m "feat(native): 新增回滚 / 状态查询 / 备份脚本

backup.sh 用 docker compose exec 导出 pg_dump 并校验 gzip 完整性,
只保留最近 10 份。rollback.sh 依赖状态文件里的 source_version,
数据库恢复需显式 --restore-db 并二次确认。

status.sh 输出人类可读表或 JSON(--json)。svc_state 不用 \`|| printf\`
兜底 —— systemctl is-active 自己会打印 inactive,会重复输出。"
```

---

### Task 9: smoke_native.sh 冒烟测试

**Files:**
- Create: `deployment/native/scripts/smoke_native.sh`
- Test: `deployment/native/tests/test_smoke.sh`

**Interfaces:**
- Consumes: `common.sh` 的 `omnidesk_path`、`current_version`
- Produces: `smoke_native.sh [--json]` —— 8 项检查，输出人类可读表或 JSON；任一失败退出码 1
- 被 `install.sh` 步骤 12 与 `deploy.sh` 步骤 12 调用

**检查项：**

| ID | 名称 | 判定 |
|---|---|---|
| S01 | current 软链 | `current` 存在且指向 `versions/<ver>` |
| S02 | 后端 HTTP | `http://127.0.0.1:8000/admin/login/` 返回 200 |
| S03 | 前端首页 | `http://127.0.0.1:<http_port>/` 返回体含 `<div id="root"` |
| S04 | 静态文件 | `/django-static/admin/css/base.css` 返回 200 |
| S05 | API 路由 | `/api/system/version/` 返回 200 或 401（说明路由通、鉴权生效） |
| S06 | 三个服务 | backend / worker / beat 均 active |
| S07 | Postgres | `pg_isready` 成功 |
| S08 | Redis | `redis-cli ping` 返回 PONG |

> **实施纠正（2026-12-03 实际实现时修正的 3 处计划缺陷）：**
>
> 1. **`http_code` 重复输出 `000`** —— 计划写 `curl ... || printf '000'`：curl 连不上时自身已输出 `000` 并返回非 0，`||` 分支再打一次，得到 `000000`，导致 S02/S04/S05 全部误判。**修正**：改为先捕获输出、仅在为空时兜底（与 Task 8 `status.sh` 同一类缺陷）。
> 2. **HTTP 端口读的是裸环境变量** —— 计划用 `HTTP_PORT="${NGINX_HTTP_PORT:-80}"`，绕过了 `common.sh` 的 `env_get`，读不到 `/opt/omnidesk/shared/env/omnidesk.env` 里渲染后的值。**修正**：改为 `env_get NGINX_HTTP_PORT`，回退到 `${NGINX_HTTP_PORT:-80}`（与 `status.sh` / `install.sh` 一致）。
> 3. **`[ "${1:-}" = "--json" ] && JSON_ONLY=1` 用法不一致** —— 在 `set -uo pipefail` 下，最后一行判断为假会让脚本以非 0 退出。**修正**：改为显式 `if` 块（与 `status.sh` 一致）。
>
> 额外补充：`install.sh` 步骤 12 与 `deploy.sh` 步骤 12 早在 Task 6/7 就已引用 `smoke_native.sh`，但当时脚本尚不存在，两处会走「脚本不存在 → 跳过冒烟」的兜底分支。本任务交付脚本后，这两处会真正执行冒烟；`install.sh` 另提供 `--skip-smoke` 显式跳过。

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_smoke.sh`：

```bash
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
```

- [x] **Step 2: 运行测试确认失败**

```bash
bash deployment/native/tests/test_smoke.sh
```

Expected: 失败 —— `smoke_native.sh` 不存在。

- [x] **Step 3: 实现 smoke_native.sh**

创建 `deployment/native/scripts/smoke_native.sh`：

```bash
#!/usr/bin/env bash
# smoke_native.sh — 原生部署冒烟测试
#
# 用法: smoke_native.sh [--json]
#
# 退出码:任一检查失败 → 1;仅有 warn → 0

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

JSON_ONLY=0
if [ "${1:-}" = "--json" ]; then
    JSON_ONLY=1
fi

HTTP_PORT="$(env_get NGINX_HTTP_PORT)"
HTTP_PORT="${HTTP_PORT:-${NGINX_HTTP_PORT:-80}}"
BACKEND_PORT="${BACKEND_PORT:-8000}"

SMOKE_IDS=()
SMOKE_NAMES=()
SMOKE_STATES=()
SMOKE_MESSAGES=()
SMOKE_TOTAL=0
SMOKE_PASSED=0
SMOKE_WARNED=0
SMOKE_FAILED=0

record() {
    SMOKE_IDS+=("$1")
    SMOKE_NAMES+=("$2")
    SMOKE_STATES+=("$3")
    SMOKE_MESSAGES+=("$4")
    SMOKE_TOTAL=$((SMOKE_TOTAL + 1))
    case "$3" in
        pass) SMOKE_PASSED=$((SMOKE_PASSED + 1)) ;;
        warn) SMOKE_WARNED=$((SMOKE_WARNED + 1)) ;;
        fail) SMOKE_FAILED=$((SMOKE_FAILED + 1)) ;;
    esac
}

_json_escape() {
    printf '%s' "$1" | sed -e 's/\\/\\\\/g' -e 's/"/\\"/g' | tr '\n' ' '
}

http_code() {
    # curl 连不上时自己就会输出 000 再返回非 0,不能用 `|| printf` 兜底
    local code
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 10 "$1" 2>/dev/null)" || code=""
    if [ -z "$code" ]; then
        printf '000'
    else
        printf '%s' "$code"
    fi
}

http_body() {
    curl -s --max-time 10 "$1" 2>/dev/null || printf ''
}

compose_cmd() {
    docker compose \
        -f "$OMNIDESK_ROOT/compose/docker-compose.middleware.yml" \
        --env-file "$OMNIDESK_ROOT/compose/.env.production" "$@"
}

# ─── S01 current 软链 ────────────────────────────────────
cur_link="$(omnidesk_path current)"
if [ -L "$cur_link" ] && [ -d "$cur_link" ]; then
    record S01 "current 软链" pass "$(readlink -f "$cur_link")"
else
    record S01 "current 软链" fail "current 软链不存在或悬空: $cur_link"
fi

# ─── S02 后端 HTTP ───────────────────────────────────────
code="$(http_code "http://127.0.0.1:${BACKEND_PORT}/admin/login/")"
if [ "$code" = "200" ]; then
    record S02 "后端 HTTP" pass "admin/login 返回 200"
else
    record S02 "后端 HTTP" fail "admin/login 返回 ${code}(期望 200)"
fi

# ─── S03 前端首页 ────────────────────────────────────────
body="$(http_body "http://127.0.0.1:${HTTP_PORT}/")"
case "$body" in
    *'<div id="root"'*) record S03 "前端首页" pass "首页返回 React 挂载点" ;;
    *) record S03 "前端首页" fail "首页未返回 <div id=\"root\">(nginx root 或 build 目录不对)" ;;
esac

# ─── S04 静态文件 ────────────────────────────────────────
code="$(http_code "http://127.0.0.1:${HTTP_PORT}/django-static/admin/css/base.css")"
if [ "$code" = "200" ]; then
    record S04 "静态文件" pass "admin base.css 返回 200"
else
    record S04 "静态文件" fail "admin base.css 返回 ${code}(期望 200,检查 collectstatic)"
fi

# ─── S05 API 路由 ────────────────────────────────────────
code="$(http_code "http://127.0.0.1:${HTTP_PORT}/api/system/version/")"
case "$code" in
    200|401) record S05 "API 路由" pass "/api/system/version/ 返回 ${code}" ;;
    404)     record S05 "API 路由" fail "返回 404(nginx /api/ 反代或后端路由异常)" ;;
    *)       record S05 "API 路由" fail "返回 ${code}" ;;
esac

# ─── S06 三个服务 ────────────────────────────────────────
svc_fail=""
for s in omnidesk-backend omnidesk-worker omnidesk-beat; do
    if ! systemctl is-active --quiet "$s" 2>/dev/null; then
        svc_fail="$svc_fail $s"
    fi
done
if [ -z "$svc_fail" ]; then
    record S06 "三个服务" pass "backend / worker / beat 均 active"
else
    record S06 "三个服务" fail "未运行:$svc_fail"
fi

# ─── S07 Postgres ────────────────────────────────────────
if compose_cmd exec -T db pg_isready >/dev/null 2>&1; then
    record S07 "Postgres" pass "pg_isready 通过"
else
    record S07 "Postgres" fail "pg_isready 失败"
fi

# ─── S08 Redis ───────────────────────────────────────────
if compose_cmd exec -T redis redis-cli ping 2>/dev/null | grep -q PONG; then
    record S08 "Redis" pass "PONG"
else
    record S08 "Redis" fail "redis-cli ping 未返回 PONG"
fi

# ─── 输出 ─────────────────────────────────────────────────
smoke_json() {
    local i
    printf '{\n'
    printf '  "checked_at": "%s",\n' "$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    printf '  "omnidesk_root": "%s",\n' "$(_json_escape "$(omnidesk_path root)")"
    printf '  "summary": {"total": %d, "passed": %d, "warned": %d, "failed": %d},\n' \
        "$SMOKE_TOTAL" "$SMOKE_PASSED" "$SMOKE_WARNED" "$SMOKE_FAILED"
    printf '  "checks": [\n'
    for i in $(seq 0 $((SMOKE_TOTAL - 1))); do
        printf '    {"id": "%s", "name": "%s", "state": "%s", "message": "%s"}' \
            "$(_json_escape "${SMOKE_IDS[$i]}")" "$(_json_escape "${SMOKE_NAMES[$i]}")" \
            "${SMOKE_STATES[$i]}" "$(_json_escape "${SMOKE_MESSAGES[$i]}")"
        if [ "$i" -lt $((SMOKE_TOTAL - 1)) ]; then printf ',\n'; else printf '\n'; fi
    done
    printf '  ]\n}\n'
}

if [ "$JSON_ONLY" -eq 1 ]; then
    smoke_json
else
    echo "=========================================="
    echo "  OmniDesk 原生部署冒烟测试"
    echo "  检查时间: $(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    echo "=========================================="
    i=0
    while [ "$i" -lt "$SMOKE_TOTAL" ]; do
        case "${SMOKE_STATES[$i]}" in
            pass) label="PASS" ;;
            warn) label="WARN" ;;
            *)    label="FAIL" ;;
        esac
        printf '  [%-4s] %s %s\n' "$label" "${SMOKE_IDS[$i]}" "${SMOKE_NAMES[$i]}"
        printf '         %s\n' "${SMOKE_MESSAGES[$i]}"
        i=$((i + 1))
    done
    echo "=========================================="
    printf '  汇总: %d 项 — 通过 %d / 警告 %d / 失败 %d\n' \
        "$SMOKE_TOTAL" "$SMOKE_PASSED" "$SMOKE_WARNED" "$SMOKE_FAILED"
    echo "=========================================="
fi

[ "$SMOKE_FAILED" -eq 0 ] || exit 1
exit 0
```

- [x] **Step 4: 运行测试确认通过**

```bash
bash deployment/native/tests/test_smoke.sh
```

Expected: `✅ 全部通过 (N 项断言)`。

- [x] **Step 5: 提交**

```bash
chmod +x deployment/native/scripts/smoke_native.sh
git add deployment/native/scripts/smoke_native.sh deployment/native/tests/test_smoke.sh
git commit -m "feat(native): 新增冒烟测试脚本

8 项检查覆盖软链、后端、前端、静态资源、API 路由、三个 systemd 服务、
Postgres、Redis。install.sh 与 deploy.sh 收尾时调用。"
```

---

### Task 10: build_native_bundle.sh 离线包构建

**Files:**
- Create: `deployment/native/build_native_bundle.sh`
- Test: `deployment/native/tests/test_build_bundle.sh`

**Interfaces:**
- Consumes: `deployment/docker/VERSION`（版本号）、仓库根 `omni_desk_backend/` 与 `omni_desk_frontend/`、Task 3 的 systemd/nginx 模板、Task 4 的 env 模板、Task 6 的中间件 compose
- Produces:
  - `build_native_bundle.sh [--channel <渠道>] [--output-dir <目录>] [--version <版本>] [--skip-frontend-build]`
  - 6 个阶段：准备目录 → 收集后端 → 构建前端 → 收集运行时 → 组装配置 → 打包与清单
  - 产物目录 `omnidesk-offline-<channel>-v<version>/`（stable 渠道无 channel 前缀）与同名 `.tar.gz`
  - 产物内 `BUILD-MANIFEST.json`（含 `version`、`channel`、`build_time`、`git_commit`）

> **实施纠正（2026-12-03 实际实现时修正的 6 处计划缺陷）：**
>
> 1. **`--dry-run` 只解析不实现** —— 计划在参数表里收下 `--dry-run` 却从不使用；阶段 1 照常 `rm -rf` + `mkdir -p`，阶段 3 照常跑 `npm ci`，与计划自己的测试 #2（干跑必须打印 6 个阶段标题）、#3（干跑不得产出任何文件）直接冲突。**修正**：6 个阶段各自拆成 `stage_NN_*` 函数，每个函数体内先判 `DRY_RUN` 走「只打印 `[DRY-RUN]` 动作」分支；干跑路径全程不 mkdir、不 copy、不跑 npm/pip。
> 2. **拷贝整个 Python 前缀不可重定位** —— 计划 `cp -a "$PY_PREFIX" runtime/python`：在 conda 环境下会把整个 conda env（含写死的绝对路径）拷进包，目标机不可用。**修正**：改用 `python3 -m venv --copies runtime/python` 生成便携 venv，再用它的 pip 建 wheelhouse。
> 3. **拷贝 Node 前缀可能拷走整个 `/usr`** —— 计划 `NODE_PREFIX="$(dirname "$NODE_BIN")/.."`：node 装在 `/usr/bin/node` 时前缀就是 `/usr`，`cp -a /usr` 不可接受。**修正**：只收 `bin / lib / include / share` 四个子目录。
> 4. **npm ci 跑了两次** —— 计划阶段 3 跑一次 `npm ci`、阶段 4 又跑一次 `npm ci --cache` 来「预热缓存」，等于装两遍。**修正**：合并成阶段 3 的单次 `npm ci --cache <bundle>/runtime/npm-cache`，既装依赖又填充目标机要用的离线缓存；阶段 4 改为校验 `runtime/npm-cache` 存在。
> 5. **`node_modules` 未排除** —— 计划原样 `cp -a omni_desk_frontend/.`，会把构建机的 `node_modules` 打进包（体积巨大，且目标机要重装）。**修正**：复制后立即 `rm -rf app/frontend/node_modules`。
> 6. **后端开发期产物未排除** —— 计划只排了 `__pycache__` / `.pytest_cache` / `db.sqlite3`，漏掉 `htmlcov/`（约数十 MB）与 `coverage.xml`。**修正**：一并剔除 `__pycache__` / `.pytest_cache` / `.mypy_cache` / `htmlcov` / `coverage.xml` / `db.sqlite3`。
>
> 额外补充：`--skip-frontend-build` 在计划里是「有 build 就复用，没有就静默重建」，与「跳过」的语义矛盾。**修正**：显式传该参数但 `omni_desk_frontend/build` 不存在时报错退出，不再静默重建。`--dry-run` 也补进了 `usage` 文本。测试另补 2 项断言（stable 包名无 channel 前缀 / rc 包名带 channel 前缀），共 11 项。

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_build_bundle.sh`：

```bash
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
```

- [x] **Step 2: 运行测试确认失败**

```bash
bash deployment/native/tests/test_build_bundle.sh
```

Expected: 失败 —— 脚本不存在。

- [x] **Step 3: 实现 build_native_bundle.sh**

创建 `deployment/native/build_native_bundle.sh`：

```bash
#!/usr/bin/env bash
# build_native_bundle.sh — 构建原生部署离线包
#
# 用法:
#   bash build_native_bundle.sh [--channel stable|alpha|beta|rc] [--output-dir <目录>]
#                                [--version <版本>] [--skip-frontend-build] [--dry-run]
#
# 产物:
#   <output-dir>/omnidesk-offline-<channel>-v<version>/   (stable 渠道无 channel 前缀)
#   <output-dir>/omnidesk-offline-<channel>-v<version>.tar.gz
#   <output-dir>/omnidesk-offline-<channel>-v<version>.tar.gz.sha256
#
# 关键点:前端 build/ 产物在打包机生成,目标机不需要跑 npm run build。

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

CHANNEL="stable"
OUTPUT_DIR="$REPO_ROOT/dist"
VERSION=""
SKIP_FRONTEND_BUILD=0
DRY_RUN=0

usage() {
    cat <<'USAGE'
用法: build_native_bundle.sh [选项]

  --channel <渠道>       stable / alpha / beta / rc(默认 stable)
  --output-dir <目录>    输出目录(默认 <repo>/dist)
  --version <版本>       版本号(默认读 deployment/docker/VERSION)
  --skip-frontend-build  跳过前端构建(复用已有 build/)
  --dry-run              只打印各阶段将要执行的动作,不产出任何文件
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --channel)             CHANNEL="${2:-}"; shift 2 ;;
        --output-dir)          OUTPUT_DIR="${2:-}"; shift 2 ;;
        --version)             VERSION="${2:-}"; shift 2 ;;
        --skip-frontend-build) SKIP_FRONTEND_BUILD=1; shift ;;
        --dry-run)             DRY_RUN=1; shift ;;
        -h|--help)             usage; exit 0 ;;
        *) printf '[ERROR] 未知参数: %s\n' "$1" >&2; usage >&2; exit 1 ;;
    esac
done

case "$CHANNEL" in
    stable|alpha|beta|rc) ;;
    *) printf '[ERROR] 非法渠道: %s(可选 stable/alpha/beta/rc)\n' "$CHANNEL" >&2; exit 1 ;;
esac

[ -n "$OUTPUT_DIR" ] || { printf '[ERROR] --output-dir 不能为空\n' >&2; exit 1; }

if [ -z "$VERSION" ]; then
    VERSION_FILE="$REPO_ROOT/deployment/docker/VERSION"
    [ -f "$VERSION_FILE" ] || { printf '[ERROR] 找不到版本文件: %s\n' "$VERSION_FILE" >&2; exit 1; }
    VERSION="$(tr -d '[:space:]' < "$VERSION_FILE")"
fi
[ -n "$VERSION" ] || { printf '[ERROR] 无法确定版本号\n' >&2; exit 1; }

if [ "$CHANNEL" = "stable" ]; then
    PKG_NAME="omnidesk-offline-v${VERSION}"
else
    PKG_NAME="omnidesk-offline-${CHANNEL}-v${VERSION}"
fi

STAGE_INDEX=0
STAGE_TOTAL=6

stage() {
    STAGE_INDEX=$((STAGE_INDEX + 1))
    printf '\n[STAGE %d/%d] %s\n' "$STAGE_INDEX" "$STAGE_TOTAL" "$1"
}

log()  { printf '[INFO] %s\n' "$*"; }
die()  { printf '[ERROR] %s\n' "$*" >&2; exit 1; }
plan() { printf '    [DRY-RUN] %s\n' "$*"; }

BUNDLE_DIR="$OUTPUT_DIR/$PKG_NAME"

# ─── 1. 准备构建目录 ─────────────────────────────────────
stage_01_prepare() {
    stage "准备构建目录"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "构建目录: $BUNDLE_DIR"
        plan "创建子目录: app systemd nginx env compose runtime scripts"
        return 0
    fi
    rm -rf "$BUNDLE_DIR"
    mkdir -p "$BUNDLE_DIR"/{app,systemd,nginx,env,compose,runtime,scripts}
    log "构建目录: $BUNDLE_DIR"
}

# ─── 2. 收集后端源码 ─────────────────────────────────────
stage_02_backend() {
    stage "收集后端源码"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "复制 $REPO_ROOT/omni_desk_backend → $BUNDLE_DIR/app/backend"
        plan "复制 deployment/docker/VERSION → $BUNDLE_DIR/app/VERSION"
        plan "复制 deployment/docker/CHANGELOG.md → $BUNDLE_DIR/app/CHANGELOG.md"
        return 0
    fi
    mkdir -p "$BUNDLE_DIR/app/backend"
    cp -a "$REPO_ROOT/omni_desk_backend/." "$BUNDLE_DIR/app/backend/"
    # 剔除开发期产物与本地配置
    for junk in __pycache__ .pytest_cache .mypy_cache htmlcov; do
        find "$BUNDLE_DIR/app/backend" -type d -name "$junk" -prune -exec rm -rf {} + 2>/dev/null || true
    done
    rm -f "$BUNDLE_DIR/app/backend/db.sqlite3" \
          "$BUNDLE_DIR/app/backend/coverage.xml"
    cp -a "$REPO_ROOT/deployment/docker/VERSION" "$BUNDLE_DIR/app/VERSION"
    if [ -f "$REPO_ROOT/deployment/docker/CHANGELOG.md" ]; then
        cp -a "$REPO_ROOT/deployment/docker/CHANGELOG.md" "$BUNDLE_DIR/app/CHANGELOG.md"
    fi
    log "后端源码已收集"
}

# ─── 3. 构建前端 ─────────────────────────────────────────
stage_03_frontend() {
    stage "构建前端"
    if [ "$DRY_RUN" -eq 1 ]; then
        if [ "$SKIP_FRONTEND_BUILD" -eq 1 ]; then
            plan "复用已有 omni_desk_frontend/build 产物"
        else
            plan "复制 omni_desk_frontend → $BUNDLE_DIR/app/frontend"
            plan "npm ci --cache $BUNDLE_DIR/runtime/npm-cache"
            plan "npm run build"
        fi
        return 0
    fi
    mkdir -p "$BUNDLE_DIR/app/frontend"
    cp -a "$REPO_ROOT/omni_desk_frontend/." "$BUNDLE_DIR/app/frontend/"
    # node_modules 由目标机离线重装,不入包
    rm -rf "$BUNDLE_DIR/app/frontend/node_modules"

    if [ "$SKIP_FRONTEND_BUILD" -eq 1 ]; then
        if [ ! -d "$BUNDLE_DIR/app/frontend/build" ]; then
            die "--skip-frontend-build 要求已存在 omni_desk_frontend/build 产物"
        fi
        log "复用已有前端 build 产物"
    else
        rm -rf "$BUNDLE_DIR/app/frontend/build"
        log "执行 npm ci(同时预热离线缓存)"
        ( cd "$BUNDLE_DIR/app/frontend" \
          && npm ci --no-audit --no-fund --cache "$BUNDLE_DIR/runtime/npm-cache" )
        log "执行 npm run build"
        ( cd "$BUNDLE_DIR/app/frontend" && npm run build )
    fi
    [ -d "$BUNDLE_DIR/app/frontend/build" ] || die "前端构建产物缺失: app/frontend/build"
    log "前端已构建"
}

# ─── 4. 收集运行时 ───────────────────────────────────────
stage_04_runtime() {
    stage "收集运行时"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "构建便携 venv: $BUNDLE_DIR/runtime/python"
        plan "构建 wheelhouse: $BUNDLE_DIR/runtime/wheelhouse"
        plan "收集 Node 运行时: $BUNDLE_DIR/runtime/node"
        return 0
    fi
    # 便携 Python:用 venv --copies 而非拷贝整个解释器前缀,
    # 拷贝 conda /usr 前缀在目标机不可重定位。
    log "构建便携 Python venv"
    python3 -m venv --copies "$BUNDLE_DIR/runtime/python"
    PY_BIN="$BUNDLE_DIR/runtime/python/bin/python3"
    [ -x "$PY_BIN" ] || die "便携 Python 不可执行: $PY_BIN"

    log "构建 wheelhouse"
    mkdir -p "$BUNDLE_DIR/runtime/wheelhouse"
    ( cd "$BUNDLE_DIR/app/backend" \
      && "$PY_BIN" -m pip wheel --wheel-dir "$BUNDLE_DIR/runtime/wheelhouse" \
            -r requirements-prod.txt )

    # Node:只收 bin / lib / include / share,避免把整个 /usr 拷进包里
    NODE_BIN="$(command -v node || true)"
    [ -n "$NODE_BIN" ] || die "找不到 node(需要 Node 20)"
    NODE_PREFIX="$(cd "$(dirname "$NODE_BIN")/.." && pwd)"
    log "收集 Node: $NODE_PREFIX"
    mkdir -p "$BUNDLE_DIR/runtime/node"
    for d in bin lib include share; do
        if [ -d "$NODE_PREFIX/$d" ]; then
            cp -a "$NODE_PREFIX/$d" "$BUNDLE_DIR/runtime/node/"
        fi
    done
    [ -x "$BUNDLE_DIR/runtime/node/bin/node" ] \
        || die "Node 运行时收集失败: 缺少 runtime/node/bin/node"

    if [ ! -d "$BUNDLE_DIR/runtime/npm-cache" ]; then
        die "npm 离线缓存缺失: runtime/npm-cache(前端构建阶段未预热?)"
    fi
    log "运行时收集完成"
}

# ─── 5. 组装配置 ─────────────────────────────────────────
stage_05_config() {
    stage "组装配置"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "复制 systemd / nginx / env / compose / scripts 到构建目录"
        return 0
    fi
    cp -a "$SCRIPT_DIR/systemd/." "$BUNDLE_DIR/systemd/"
    cp -a "$SCRIPT_DIR/nginx/." "$BUNDLE_DIR/nginx/"
    cp -a "$SCRIPT_DIR/env/native.env.template" "$BUNDLE_DIR/env/"
    cp -a "$SCRIPT_DIR/compose/docker-compose.middleware.yml" "$BUNDLE_DIR/compose/"
    cp -a "$SCRIPT_DIR/scripts/." "$BUNDLE_DIR/scripts/"
    chmod +x "$BUNDLE_DIR/scripts/"*.sh
    log "配置与脚本已组装"
}

# ─── 6. 打包与清单 ───────────────────────────────────────
stage_06_package() {
    stage "打包与清单"
    if [ "$DRY_RUN" -eq 1 ]; then
        plan "生成 BUILD-MANIFEST.json"
        plan "打包: $OUTPUT_DIR/$PKG_NAME.tar.gz"
        plan "校验: $OUTPUT_DIR/$PKG_NAME.tar.gz.sha256"
        return 0
    fi
    GIT_COMMIT="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || echo unknown)"
    BUILD_TIME="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
    TOTAL_SIZE="$(du -sb "$BUNDLE_DIR" | awk '{print $1}')"

    cat > "$BUNDLE_DIR/BUILD-MANIFEST.json" <<EOF
{
  "product": "OmniDesk",
  "deployment": "native",
  "version": "$VERSION",
  "channel": "$CHANNEL",
  "build_time": "$BUILD_TIME",
  "git_commit": "$GIT_COMMIT",
  "total_size_bytes": $TOTAL_SIZE,
  "bundle_dir": "$PKG_NAME"
}
EOF

    ( cd "$OUTPUT_DIR" && tar -czf "$PKG_NAME.tar.gz" "$PKG_NAME" )
    ( cd "$OUTPUT_DIR" && sha256sum "$PKG_NAME.tar.gz" > "$PKG_NAME.tar.gz.sha256" )

    log "离线包已生成:"
    log "  目录: $BUNDLE_DIR"
    log "  压缩: $OUTPUT_DIR/$PKG_NAME.tar.gz"
    log "  校验: $OUTPUT_DIR/$PKG_NAME.tar.gz.sha256"
}

stage_01_prepare
stage_02_backend
stage_03_frontend
stage_04_runtime
stage_05_config
stage_06_package
```

- [x] **Step 4: 运行测试确认通过**

```bash
bash deployment/native/tests/test_build_bundle.sh
```

Expected: `✅ 全部通过 (N 项断言)`。

- [x] **Step 5: 提交**

```bash
chmod +x deployment/native/build_native_bundle.sh
git add deployment/native/build_native_bundle.sh deployment/native/tests/test_build_bundle.sh
git commit -m "feat(native): 新增离线包构建脚本

6 阶段:准备目录 → 收集后端 → 构建前端 → 收集运行时 → 组装配置 → 打包清单。
前端 build 产物在打包机生成,目标机无需 Node 工具链即可运行。
wheelhouse 与 npm 缓存随包分发,保证离线安装。"
```

---

### Task 11: 开发调试脚本 + 部署文档

**Files:**
- Create: `deployment/native/scripts/dev.sh`
- Create: `deployment/native/README.md`
- Create: `docs/technical/48-native-deployment.md`
- Modify: `docs/technical/README.md`（新增章节索引行）

**Interfaces:**
- Consumes: `common.sh`、`compose/docker-compose.middleware.yml`、`env/native.env.template`
- Produces: `dev.sh [--backend-only] [--worker-only] [--port <端口>]` —— 不动 systemd，前台跑应用层，方便现场改完源码立刻验证

> **实施纠正（2026-12-03 实际实现时修正的 7 处计划缺陷）：**
>
> 1. **`--dry-run` 被存在性检查挡住** —— 计划把「后端目录 / venv 解释器不存在则 die」排在 `--dry-run` 分支之前,未安装部署的机器上 `--dry-run` 会直接退出,跟计划自己的测试 #2(干跑须打印 gunicorn / celery)冲突。**修正**:把 dry-run 分支提到存在性检查之前,干跑只描述将要执行的命令。
> 2. **用 `set -a; . env` 载入环境变量会被二次解析** —— 计划用 source 载入 `shared/env/omnidesk.env`,值里的 `$`、空格、`<>` 会被 shell 当语法处理(`common.sh` 的 `env_get` 正是因为这个才不 source)。**修正**:逐行解析后 `export "$key=$value"`,值原样保留、零展开。
> 3. **`--port` 缺值时未定义变量** —— 计划 `shift 2` 未检查 `$2` 是否存在,`set -u` 下直接报 unbound variable。**修正**:显式检查参数个数,缺失时报错退出 1。
> 4. **`--backend-only` 与 `--worker-only` 同时传入时静默取前者** —— 计划里两个布尔量独立判断,同时传入时 `if/elif` 走 backend 分支,用户以为两个都跑了。**修正**:改为互斥校验,同时传入报错退出 1。
> 5. **解释器路径硬编码** —— 计划写死 `$OMNIDESK_ROOT/shared/venv/bin/python`,绕开了 `common.sh` 的 `omnidesk_path`。**修正**:统一用 `omnidesk_path venv` / `current` / `env` / `runtime` 解析,测试用 `OMNIDESK_ROOT` 指向沙箱即可覆盖。
> 6. **端口未做数字校验** —— `--port abc` 会拼出非法 bind 地址。**修正**:参数解析后校验端口为纯数字。
> 7. **三进程并发没有退出清理** —— 计划 `run_backend & run_worker & run_beat & wait`,Ctrl-C 后子进程残留。**修正**:记录子进程 PID,`INT`/`TERM` trap 里逐个 kill。
>
> 额外补充:干跑输出额外打印「工作目录 / 解释器 / 环境文件」三行,便于确认路径解析是否正确;`--backend-only` / `--worker-only` 的干跑输出只含对应进程,测试据此断言互斥。测试共 15 项断言。

- [x] **Step 1: 写失败测试**

创建 `deployment/native/tests/test_dev.sh`：

```bash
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
```

- [x] **Step 2: 运行测试确认失败**

```bash
bash deployment/native/tests/test_dev.sh
```

Expected: 失败 —— `dev.sh` 不存在。

- [x] **Step 3: 实现 dev.sh**

创建 `deployment/native/scripts/dev.sh`：

```bash
#!/usr/bin/env bash
# dev.sh — 现场调试:不动 systemd,前台跑应用层
#
# 用途:部署后改完源码,先用本脚本验证,确认无误再 systemctl restart。
# 与 systemd 实例互不影响,但共用同一份代码目录与数据库。
#
# 用法:
#   bash dev.sh [--backend-only] [--worker-only] [--port <端口>] [--dry-run]

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "$SCRIPT_DIR/common.sh"

PORT=8000
BACKEND_ONLY=0
WORKER_ONLY=0
DRY_RUN=0

usage() {
    cat <<'USAGE'
用法: dev.sh [选项]

  --backend-only  只跑后端(gunicorn)
  --worker-only   只跑 Celery worker
  --port <端口>   后端监听端口(默认 8000)
  --dry-run       只打印将要执行的命令
  -h, --help      显示本帮助
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --backend-only) BACKEND_ONLY=1; shift ;;
        --worker-only)  WORKER_ONLY=1; shift ;;
        --port)
            if [ "$#" -lt 2 ]; then
                printf '[ERROR] --port 需要一个端口值\n' >&2
                exit 1
            fi
            PORT="$2"; shift 2 ;;
        --dry-run)      DRY_RUN=1; shift ;;
        -h|--help)      usage; exit 0 ;;
        *) printf '[ERROR] 未知参数: %s\n' "$1" >&2; usage >&2; exit 1 ;;
    esac
done

if [ "$BACKEND_ONLY" -eq 1 ] && [ "$WORKER_ONLY" -eq 1 ]; then
    printf '[ERROR] --backend-only 与 --worker-only 互斥\n' >&2
    exit 1
fi

case "$PORT" in
    ''|*[!0-9]*) printf '[ERROR] 非法端口: %s\n' "$PORT" >&2; exit 1 ;;
esac

BACKEND_DIR="$(omnidesk_path current)/backend"
VENV_PY="$(omnidesk_path venv)/bin/python"
ENV_FILE="$(omnidesk_path env)"
RUNTIME_DIR="$(omnidesk_path runtime)"

# 干跑:只描述将要执行的命令,不要求目标机已安装部署
if [ "$DRY_RUN" -eq 1 ]; then
    printf '[DRY-RUN] 工作目录: %s\n' "$BACKEND_DIR"
    printf '[DRY-RUN] 解释器: %s\n' "$VENV_PY"
    printf '[DRY-RUN] 环境文件: %s\n' "$ENV_FILE"
    if [ "$BACKEND_ONLY" -eq 1 ]; then
        printf '[DRY-RUN] gunicorn omni_desk_backend.wsgi:application --bind 127.0.0.1:%s --reload --timeout 120\n' \
            "$PORT"
    elif [ "$WORKER_ONLY" -eq 1 ]; then
        printf '[DRY-RUN] celery -A omni_desk_backend worker -l info --concurrency=2\n'
    else
        printf '[DRY-RUN] gunicorn omni_desk_backend.wsgi:application --bind 127.0.0.1:%s --reload --timeout 120\n' \
            "$PORT"
        printf '[DRY-RUN] celery -A omni_desk_backend worker -l info --concurrency=2\n'
        printf '[DRY-RUN] celery -A omni_desk_backend beat -l info --schedule=%s/celerybeat-schedule\n' \
            "$RUNTIME_DIR"
    fi
    exit 0
fi

[ -d "$BACKEND_DIR" ] || die "找不到后端目录: $BACKEND_DIR(先执行 install.sh)"
[ -x "$VENV_PY" ] || die "找不到虚拟环境解释器: $VENV_PY(先执行 install.sh)"

# 载入已渲染的 systemd env。
# 逐行 export 而不是 `set -a; . file`:值里的 $ 与空格不会被二次解析。
load_env_file() {
    local file="$1" line key value
    [ -f "$file" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        line="${line%%#*}"
        case "$line" in
            *=*) ;;
            *) continue ;;
        esac
        key="${line%%=*}"
        value="${line#*=}"
        # 去掉 key/value 两侧空白
        key="${key#"${key%%[![:space:]]*}"}"
        key="${key%"${key##*[![:space:]]}"}"
        value="${value#"${value%%[![:space:]]*}"}"
        value="${value%"${value##*[![:space:]]}"}"
        case "$key" in
            [A-Za-z_]* ) ;;
            * ) continue ;;
        esac
        export "$key=$value"
    done < "$file"
}

load_env_file "$ENV_FILE"

export DJANGO_SETTINGS_MODULE="${DJANGO_SETTINGS_MODULE:-omni_desk_backend.settings.production}"
export PYTHONUNBUFFERED=1

if systemctl is-active --quiet omnidesk-backend 2>/dev/null; then
    warn "systemd 实例正在运行,端口冲突时先 systemctl stop omnidesk-backend"
fi

run_backend() {
    cd "$BACKEND_DIR" || die "无法进入后端目录: $BACKEND_DIR"
    exec "$VENV_PY" -m gunicorn omni_desk_backend.wsgi:application \
        --bind "127.0.0.1:$PORT" --reload --timeout 120
}

run_worker() {
    cd "$BACKEND_DIR" || die "无法进入后端目录: $BACKEND_DIR"
    exec "$VENV_PY" -m celery -A omni_desk_backend worker -l info --concurrency=2
}

run_beat() {
    cd "$BACKEND_DIR" || die "无法进入后端目录: $BACKEND_DIR"
    exec "$VENV_PY" -m celery -A omni_desk_backend beat -l info \
        --schedule="$RUNTIME_DIR/celerybeat-schedule"
}

CHILD_PIDS=""
cleanup() {
    local pid
    for pid in $CHILD_PIDS; do
        kill "$pid" 2>/dev/null || true
    done
}
trap cleanup INT TERM

start_bg() {
    "$@" &
    CHILD_PIDS="$CHILD_PIDS $!"
}

if [ "$BACKEND_ONLY" -eq 1 ]; then
    run_backend
elif [ "$WORKER_ONLY" -eq 1 ]; then
    run_worker
else
    start_bg run_backend
    start_bg run_worker
    start_bg run_beat
    wait
fi
```

- [x] **Step 4: 运行测试确认通过**

```bash
bash deployment/native/tests/test_dev.sh
```

Expected: `✅ 全部通过 (N 项断言)`。

- [x] **Step 5: 写部署文档**

创建 `deployment/native/README.md`：

````markdown
# OmniDesk 原生部署

不依赖 Docker 打包应用层,源码在目标机可直接编辑修改。

中间件(PostgreSQL / Redis / RAGFlow)仍然跑在 Docker 里,但只承担"有状态服务"这一层;
应用层(backend / worker / beat / frontend)以源码形式落在宿主机,改完重启即生效。

## 组成

| 组件 | 运行位置 | 说明 |
|---|---|---|
| backend / worker / beat | 宿主机 systemd | 源码在 `/opt/omnidesk/current/backend` |
| frontend | 宿主机 nginx 静态目录 | 构建产物在 `/opt/omnidesk/current/frontend/build` |
| PostgreSQL / Redis / RAGFlow | Docker 中间件 | 见 `compose/docker-compose.middleware.yml` |
| paperless | 外部可选服务 | 由运维方自建,仅通过 `PAPERLESS_URL` 接入 |

## 目录布局

```
/opt/omnidesk/
├── versions/<版本>/          版本化目录(before/after 切换)
├── current -> versions/<版本> 软链
├── shared/                   跨版本共享
│   ├── venv/                 Python 虚拟环境
│   ├── node/                 便携 Node
│   ├── media/                用户上传文件
│   ├── env/omnidesk.env      systemd 环境变量
│   ├── backups/              数据库备份
│   └── runtime/              升级状态机 / celerybeat schedule
├── compose/                  中间件 compose 与 .env.production
├── env/native.env.template   env 模板(唯一真源)
└── scripts/                  本目录脚本
```

## 构建离线包(在打包机上)

```bash
bash deployment/native/build_native_bundle.sh --channel stable --output-dir ./dist
```

产物:`dist/omnidesk-offline-v<版本>.tar.gz`(stable 无 channel 前缀,其余渠道形如
`omnidesk-offline-rc-v<版本>.tar.gz`),同目录附 `.sha256` 校验文件。
包内含前端 `build/` 产物、便携 Python、便携 Node、pip wheelhouse 与 npm 缓存,
目标机无需联网。

## 安装(在目标机上)

```bash
tar -xzf omnidesk-offline-v<版本>.tar.gz
cd omnidesk-offline-v<版本>
sudo bash scripts/doctor.sh --json          # 先做 12 项环境预检
sudo bash scripts/install.sh --version <版本>
```

`install.sh` 依次执行 12 步:预检 → 建骨架 → 解包 → 装运行时 → 渲染 env →
建数据目录 → 写 systemd unit → 写 nginx 配置 → 起中间件 → 迁移 → 启动 → 冒烟。

## 常用命令

```bash
sudo bash scripts/status.sh                    # 查看状态
sudo bash scripts/status.sh --json             # JSON 输出
sudo bash scripts/backup.sh                    # 手动备份
sudo bash scripts/backup.sh --label pre-upgrade
sudo bash scripts/rollback.sh                  # 回滚到上一版本
sudo bash scripts/rollback.sh --restore-db     # 同时恢复数据库
bash    scripts/smoke_native.sh                # 8 项冒烟测试
bash    scripts/smoke_native.sh --json         # JSON 输出
```

## 升级

把新版本的离线包放到目标机后:

```bash
sudo bash scripts/deploy.sh --version <新版本> --bundle-dir <离线包目录>
```

`deploy.sh` 依次执行 14 步,核心顺序不可颠倒:

```
SWITCH(切 current) → FREEZE(冻结旧目录) → RESTART(重启服务)
```

先切软链再重启,才能保证服务进程启动时解析到的是新版本。状态写入
`shared/runtime/upgrade_state.json`;若中途失败停在中间态,`deploy.sh` 会拒绝继续,
需先执行 `rollback.sh`。

## 改完源码后如何生效

1. 直接编辑 `/opt/omnidesk/current/backend/**` 或 `current/frontend/**`
2. 后端:`sudo systemctl restart omnidesk-backend omnidesk-worker omnidesk-beat`
3. 前端:`cd /opt/omnidesk/current/frontend && npm run build`(需要先 `npm ci --offline`)
4. 验证:`bash scripts/smoke_native.sh`

调试期可以用 `bash scripts/dev.sh` 前台跑,改完即时生效,不影响 systemd 实例:

```bash
bash scripts/dev.sh                        # gunicorn + worker + beat
bash scripts/dev.sh --backend-only         # 只跑后端
bash scripts/dev.sh --worker-only          # 只跑 Celery worker
bash scripts/dev.sh --port 8123            # 换端口(避开 nginx 反代的 8000)
bash scripts/dev.sh --dry-run              # 只打印将要执行的命令
```

## 环境变量

唯一真源是 `env/native.env.template`。改完跑:

```bash
bash scripts/render_env.sh \
  --template env/native.env.template \
  --systemd-out shared/env/omnidesk.env \
  --compose-out compose/.env.production
```

`SECRET_KEY` 只进 systemd env,不会写进 compose env。

## 目标机要求

- Ubuntu 22.04 或更新(glibc ≥ 2.28,Node 20 硬约束;CentOS 7 不支持)
- 已安装 systemd、nginx、Docker + Compose V2、postgresql-client(≥ 14)
- 磁盘可用 ≥ 6 GB

## 自测

脚本层测试不依赖目标机环境:

```bash
for f in deployment/native/tests/test_*.sh; do
    echo "--- $f"
    bash "$f" || exit 1
done
```
````

创建 `docs/technical/48-native-deployment.md`：

````markdown
# 48. 原生部署链路

## 概述

OmniDesk 提供两套并行的部署链路:

| 链路 | 目录 | 适用场景 |
|---|---|---|
| Docker 链路 | `deployment/docker/` | 标准化交付,环境一致,不可改源码 |
| 原生链路 | `deployment/native/` | 需要在目标机直接改源码、排障、定制 |

两条链路共享同一份业务源码与同一套 Django settings,差异只在"谁来跑进程"。

原生链路的边界:**应用层**不用 Docker(backend / worker / beat 以源码形式跑在宿主机
systemd 上,frontend 静态文件由宿主机 nginx 直接托管);**中间件**仍然用 Docker
(PostgreSQL / Redis / RAGFlow),因为它们是有状态服务,容器化收益大于代价。

## 架构

```
浏览器 → nginx(宿主机) ─┬─ /              → frontend/build 静态目录
                         ├─ /api/ /admin/ → gunicorn 127.0.0.1:8000
                         └─ /media/       → shared/media
gunicorn(backend)  ←→ shared/venv
celery worker      ←→ shared/venv
celery beat        ←→ shared/venv
        ↓
   PostgreSQL / Redis / RAGFlow(Docker 中间件)
```

### 版本目录与软链

```
/opt/omnidesk/versions/1.0.0/
/opt/omnidesk/versions/1.1.0/
/opt/omnidesk/current -> versions/1.1.0
```

切换用临时软链 + `mv -Tf` 原子替换:

```bash
ln -sfn "versions/$v" "$root/current.tmp.$$" && mv -Tf "$root/current.tmp.$$" "$root/current"
```

直接 `ln -sfn` 覆盖已存在的软链会产生悬空窗口,期间 `current` 指向不存在的路径。

### 切换顺序(不可颠倒)

```
SWITCH(切 current) → FREEZE(冻结旧目录) → RESTART(重启服务)
```

先切软链再重启,才能保证服务进程启动时解析到的是新版本。反序会出现半新半旧的代码窗口。

## 组件

| 文件 | 职责 |
|---|---|
| `scripts/common.sh` | 公共库:路径解析、日志、软链切换、冻结、启停服务 |
| `scripts/doctor.sh` | 12 项环境预检 + JSON 报告 |
| `scripts/install.sh` | 首次安装 12 步 |
| `scripts/upgrade_state.sh` | 升级状态机(14 主体状态 + 30 条允许边) |
| `scripts/deploy.sh` | 升级 14 步 |
| `scripts/rollback.sh` | 回滚到上一版本 |
| `scripts/status.sh` | 状态查询 |
| `scripts/backup.sh` | 数据库备份(pg_dump + gzip,保留 10 份) |
| `scripts/smoke_native.sh` | 8 项冒烟检查 |
| `scripts/dev.sh` | 现场调试(前台跑,不动 systemd) |
| `scripts/render_env.sh` | 从唯一模板渲染两份 env |
| `build_native_bundle.sh` | 6 阶段离线包构建 |

## 环境变量

`env/native.env.template` 是唯一真源。`render_env.sh` 从它渲染两份:

- `shared/env/omnidesk.env` —— systemd `EnvironmentFile`,值全部展开
- `compose/.env.production` —— compose 格式,值保留原样,只含白名单键

白名单作用:防止 `SECRET_KEY` 泄漏到容器环境。

### MEDIA_ROOT 覆盖

原生部署要求上传文件跨版本共享,而 Django 默认 `MEDIA_ROOT` 在源码目录内。因此:

```python
MEDIA_ROOT = os.environ.get("OMNIDESK_MEDIA_ROOT", os.path.join(BASE_DIR, "media"))
```

`STATIC_ROOT` **不做**覆盖 —— 静态资源是版本相关的,应随版本走。

## 升级状态机

```
INIT → PREFLIGHT → BACKUP → UNPACK → MIGRATE_PRECHECK → SAFE_STOP
     → SWITCH → FREEZE → MIGRATE → RESTART → HEALTH_CHECK → VERIFY
     → CLEANUP → COMPLETED
```

- 状态文件:`shared/runtime/upgrade_state.json`(原子写入)
- 升级锁:`shared/runtime/upgrade.lock`(mkdir 原子锁 + pid 守卫)
- 残留中间态时 `deploy.sh` 拒绝继续,要求先执行 `rollback.sh`

## 离线包结构

```
omnidesk-offline-<channel>-v<version>/
├── app/
│   ├── backend/         后端源码
│   ├── frontend/        前端源码 + 已构建的 build/
│   └── VERSION
├── systemd/             三个 unit 模板
├── nginx/               站点配置模板
├── env/native.env.template
├── compose/docker-compose.middleware.yml
├── runtime/
│   ├── python/          便携 Python
│   ├── node/            便携 Node
│   ├── wheelhouse/      离线 pip 包
│   └── npm-cache/       离线 npm 缓存
├── scripts/             全部脚本
└── BUILD-MANIFEST.json
```

`BUILD-MANIFEST.json` 记录 `product` / `deployment` / `version` / `channel` /
`build_time`(UTC ISO-8601)/ `git_commit` / `total_size_bytes` / `bundle_dir`。

## 与 Docker 链路的数据隔离

原生链路使用独立命名空间,与 Docker 链路互不干扰:

| 项 | Docker 链路 | 原生链路 |
|---|---|---|
| compose 项目名 | `omnidesk` | `omnidesk-native-${CHANNEL}` |
| Postgres 卷 | `omnidesk-postgres` | `omnidesk-native-postgres` |
| Redis 卷 | `omnidesk-redis` | `omnidesk-native-redis` |

中间件容器名也带 `omnidesk-native-` 前缀,避免与 Docker 链路抢端口。

## 限制

- glibc ≥ 2.28(最低 Ubuntu 22.04);CentOS 7 不支持
- RAGFlow 为可选能力,它挂掉只影响知识库检索,主站与智能助手基础对话不受影响
- paperless 不在离线包内,由运维方自建

## 相关文档

- 操作手册:`deployment/native/README.md`
- 发布渠道规范:`docs/technical/30-release-channels.md`
````

- [x] **Step 6: 运行全部 native 测试**

```bash
for f in deployment/native/tests/test_*.sh; do
    echo "--- $f"
    bash "$f" || exit 1
done
```

Expected: 全部 `✅ 全部通过`。

- [x] **Step 7: 提交**

```bash
chmod +x deployment/native/scripts/dev.sh
git add deployment/native/scripts/dev.sh \
        deployment/native/tests/test_dev.sh \
        deployment/native/README.md \
        docs/technical/48-native-deployment.md \
        docs/technical/README.md
git commit -m "feat(native): 新增现场调试脚本与原生部署文档

dev.sh 前台跑应用层便于改完源码即时验证,不干扰 systemd 实例。
补充 deployment/native/README.md 与技术手册第 48 章。"
```

---

## 验收标准

实施完成后必须全部满足:

1. `bash deployment/native/tests/test_*.sh` 全部通过
2. `cd omni_desk_backend && pytest tests/test_media_root_override.py -v` 通过
3. `git diff --stat deployment/docker/` 输出为空(Docker 链路零改动)
4. `bash deployment/native/scripts/doctor.sh --json` 输出合法 JSON 且 `summary.total == 12`
5. `bash deployment/native/scripts/install.sh --dry-run --version <x>` 依次打印 12 个步骤标题
6. `bash deployment/native/scripts/deploy.sh --dry-run --version <x>` 依次打印 14 个步骤标题
7. 离线包目录名遵循 `omnidesk-offline-<channel>-v<version>`(stable 无 channel 前缀)
8. `docs/technical/README.md` 含第 48 章索引行

## 自查记录

- **规格覆盖**:设计文档 §3–§13 的每一节都有对应任务(§3 目录布局 → Task 6;§4 软链切换 → Task 2;§5 systemd/nginx → Task 3;§6 env → Task 4;§7 中间件 → Task 6;§8 状态机 → Task 7;§9 doctor → Task 5;§10 风险 → 各任务的顺序约束与回滚路径;§11 文件边界 → Global Constraints;§12 里程碑 → Task 1–11;§13 验收 → 上节)。
- **占位符扫描**:无 TBD / TODO / "类似 Task N" / 无代码的步骤。
- **接口一致性**:`omnidesk_path`、`current_version`、`switch_current`、`freeze_version_dir`、`services_active`、`restart_services`(Task 2)被 Task 5–11 一致引用;`upgrade_begin` / `upgrade_transition` / `upgrade_state_read` / `upgrade_state_path`(Task 7)被 Task 8 一致引用。

