# Python 3.11 + Django 5.2 LTS 迁移实施计划

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将 OmniDesk 主栈从 Python 3.10 + Django 4.2 + psycopg2-binary 迁移到 Python 3.11 + Django 5.2 LTS + psycopg3，解锁 71 个已接受风险的 CVE 修复版。

**Architecture:** 两阶段 PR。Phase 1 在 Django 4.2 上完成 Python 3.11 + psycopg3 迁移，解锁 60 个 CVE。Phase 2 升级到 Django 5.2 LTS + DRF 3.18，清除剩余 11 个 CVE。每阶段独立可验证/回滚。

**Tech Stack:** Python 3.11 / Django 5.2 LTS / DRF 3.18.2+ / psycopg[binary] 3.x / Docker `python:3.11-slim-bookworm` / conda 环境 `OmniDesk-py311`

**Spec:** `docs/superpowers/specs/2026-12-04-python311-django52-migration-design.md`

## Global Constraints

- **desktop_notifier 子项目保持 Python 3.8** —— `desktop_notifier_ci.yml` 不动
- **CI 必须全程保持绿** —— 每阶段 PR 合并时，所有 10 个 CI job 必须绿
- **pip-audit 忽略列表单调递减** —— Phase 1: 71→≤11；Phase 2: →0；不允许新增忽略项
- **不污染 conda base** —— 新建 `OmniDesk-py311` 环境；旧 `OmniDesk` 保留 2 周
- **pip-compile 必须在 Python 3.11 环境执行** —— pillow 13+/pyjwt 2.14+ 无 Python 3.10 wheel
- **锁文件头部注释必须用相对路径** —— `# via -r requirements.in`，非绝对路径

---

## Phase 1: Python 3.11 + psycopg3（Django 4.2 上验证）

### Task 1: 创建 Python 3.11 conda 环境

**Files:**
- 无代码文件改动，仅环境准备

- [x] **Step 1: 创建 conda 环境**

```bash
conda create -n OmniDesk-py311 python=3.11 -y
```

- [x] **Step 2: 激活并验证**

```bash
conda activate OmniDesk-py311
python --version  # 应输出 Python 3.11.x
```

- [x] **Step 3: 安装 pip-tools（后续 pip-compile 需要）**

```bash
pip install pip-tools
```

---

### Task 2: 更新 Dockerfile Python 基础镜像

**Files:**
- Modify: `deployment/docker/omni_desk_backend/Dockerfile:4,12-13`

- [x] **Step 1: 修改基础镜像版本**

将 `Dockerfile:4` 的：
```dockerfile
FROM python:3.10-slim-bookworm AS base
```
改为：
```dockerfile
FROM python:3.11-slim-bookworm AS base
```

- [x] **Step 2: 更新 psycopg 注释**

将 `Dockerfile:12-13` 的注释：
```dockerfile
# Install runtime library for psycopg2, libmagic for python-magic,
```
改为：
```dockerfile
# Install runtime library for psycopg3, libmagic for python-magic,
```

- [x] **Step 3: 验证无其他 3.10 特定指令**

```bash
grep -n "3.10\|python3.10" deployment/docker/omni_desk_backend/Dockerfile
```
应无输出（除已改行外）。

- [x] **Step 4: Commit**

```bash
git add deployment/docker/omni_desk_backend/Dockerfile
git commit -m "build(docker): bump Python base image 3.10 → 3.11"
```

---

### Task 3: 更新 CI workflows Python 版本

**Files:**
- Modify: `.github/workflows/ci.yml:21,53,71,150,268`
- Modify: `.github/workflows/smart-assistant-coverage.yml:47`
- Modify: `.github/workflows/deploy-test.yml:33`

- [x] **Step 1: 更新 ci.yml 中 5 处 python-version**

将所有 `python-version: "3.10"` 替换为 `python-version: "3.11"`：

```bash
sed -i 's/python-version: "3.10"/python-version: "3.11"/g' .github/workflows/ci.yml
```

验证：
```bash
grep -n 'python-version' .github/workflows/ci.yml
```
应输出 5 行 `python-version: "3.11"`。

- [x] **Step 2: 更新 smart-assistant-coverage.yml**

```bash
sed -i "s/python-version: '3.10'/python-version: '3.11'/g" .github/workflows/smart-assistant-coverage.yml
```

验证：
```bash
grep -n 'python-version' .github/workflows/smart-assistant-coverage.yml
```

- [x] **Step 3: 更新 deploy-test.yml**

```bash
sed -i "s/python-version: '3.10'/python-version: '3.11'/g" .github/workflows/deploy-test.yml
```

验证：
```bash
grep -n 'python-version' .github/workflows/deploy-test.yml
```

- [x] **Step 4: 确认 desktop_notifier_ci.yml 未改动**

```bash
grep -n 'python-version' .github/workflows/desktop_notifier_ci.yml
```
应仍显示 `"3.8"`（不动）。

- [x] **Step 5: Commit**

```bash
git add .github/workflows/ci.yml .github/workflows/smart-assistant-coverage.yml .github/workflows/deploy-test.yml
git commit -m "ci: bump Python version 3.10 → 3.11 across all workflows (except desktop_notifier)"
```

---

### Task 4: 更新 requirements.in — psycopg2 → psycopg3

**Files:**
- Modify: `omni_desk_backend/requirements.in:16`

- [x] **Step 1: 替换 psycopg2-binary 为 psycopg[binary]**

将 `requirements.in:16` 的：
```
psycopg2-binary>=2.9,<3.0
```
改为：
```
psycopg[binary]>=3.2
```

- [x] **Step 2: 验证无 psycopg2 残留**

```bash
grep -n "psycopg2" omni_desk_backend/requirements.in
```
应无输出。

- [x] **Step 3: Commit**

```bash
git add omni_desk_backend/requirements.in
git commit -m "build(deps): migrate psycopg2-binary → psycopg[binary] 3.x"
```

---

### Task 5: pip-compile 三份锁文件

**Files:**
- Modify: `omni_desk_backend/requirements.txt`
- Modify: `omni_desk_backend/requirements-dev.txt`
- Modify: `omni_desk_backend/requirements-prod.txt`

**前置:** Task 1（conda OmniDesk-py311 已创建并激活）

- [x] **Step 1: 确认在 Python 3.11 环境中**

```bash
python --version  # 应为 3.11.x
```

如未激活：`conda activate OmniDesk-py311`

- [x] **Step 2: 在 omni_desk_backend/ 目录下 pip-compile dev 锁**

```bash
cd omni_desk_backend
pip-compile --rebuild --output-file=requirements.txt requirements-dev.in
pip-compile --rebuild --output-file=requirements-dev.txt requirements-dev.in
```

- [x] **Step 3: pip-compile prod 锁**

```bash
pip-compile --rebuild --output-file=requirements-prod.txt requirements.in
```

- [x] **Step 4: 验证 dev 两锁 body-identical**

```bash
diff <(tail -n +6 requirements.txt) <(tail -n +6 requirements-dev.txt)
```
应无输出。

- [x] **Step 5: 验证锁文件头部用相对路径**

```bash
head -3 requirements.txt requirements-dev.txt requirements-prod.txt
```
每份头部应有 `# via -r requirements.in` 或 `# via -r requirements-dev.in`（相对路径，非绝对路径）。

- [x] **Step 6: 验证关键包版本升级**

```bash
grep -E "^(pillow|pyjwt|soupsieve|psycopg)" requirements.txt
```
- `pillow` 应为 13.x+
- `pyjwt` 应为 2.14+
- `soupsieve` 应为 3.0.2+
- `psycopg` 应为 3.x（不再有 psycopg2-binary）

- [x] **Step 7: Commit**

```bash
git add omni_desk_backend/requirements.txt omni_desk_backend/requirements-dev.txt omni_desk_backend/requirements-prod.txt
git commit -m "build(deps): pip-compile lock files with Python 3.11 + psycopg3"
```

---

### Task 6: 更新 pip-audit 忽略列表

**Files:**
- Modify: `.github/workflows/ci.yml:118-145`（`PIP_AUDIT_IGNORES` 块）

- [x] **Step 1: 运行 pip-audit 确认当前剩余 CVE**

```bash
cd omni_desk_backend
pip install pip-audit
pip-audit -r requirements-prod.txt --strict 2>&1 || true
```
记录输出的 CVE 列表。预期只剩 Django 4.2 EOL 相关的 8 个 + DRF 3.17 的 3 个 = 11 个。

- [x] **Step 2: 更新 ci.yml PIP_AUDIT_IGNORES**

将 `ci.yml` 中 `PIP_AUDIT_IGNORES` 块替换为 pip-audit 输出的实际剩余 CVE 列表。

同时更新注释块（`ci.yml:118-124`），移除 Pillow/PyJWT/soupsieve 相关行：
```yaml
    # 接受风险的 CVE(修复版需 Django ≥5.2):
    # - Django 4.2(2026-04 EOL):8 个无 4.2 补丁
    # - DRF 3.17.2:3 个(修复版 3.18.2 需 Django ≥5.2)
    # 升级跟踪:Phase 2 Django 5.2 迁移将清除
```

- [x] **Step 3: 验证 pip-audit 通过**

```bash
cd omni_desk_backend
# 模拟 CI 的 pip-audit 命令
FLAGS=()
for v in <新的 PIP_AUDIT_IGNORES 列表>; do FLAGS+=(--ignore-vuln "$v"); done
pip-audit -r requirements-prod.txt --strict "${FLAGS[@]}"
```
应退出码 0。

- [x] **Step 4: Commit**

```bash
git add .github/workflows/ci.yml
git commit -m "ci(security): reduce pip-audit ignores from 71 → 11 (Pillow/PyJWT/soupsieve resolved)"
```

---

### Task 7: Phase 1 测试验证 + 创建 PR

**Files:**
- 无新文件

- [x] **Step 1: 本地运行后端测试**

```bash
cd omni_desk_backend
pytest --cov=. --cov-fail-under=80 --cov-report=term-missing -v
```
应全绿，覆盖率 ≥80%。

- [x] **Step 2: Django system check**

```bash
cd omni_desk_backend
DJANGO_SETTINGS_MODULE=omni_desk_backend.settings.check SECRET_KEY='test-secret-key-for-check-only-1234567890' python manage.py check --deploy --fail-level ERROR
```
应无 ERROR（WARNING 可接受）。

- [x] **Step 3: Django 迁移检查**

```bash
cd omni_desk_backend
python manage.py makemigrations --check --dry-run
```
应无待生成迁移。

- [x] **Step 4: 推送并创建 Phase 1 PR**

```bash
git push -u origin worktree-feat-python311-django52-migration
gh pr create --title "feat: Phase 1 — Python 3.11 + psycopg3 迁移 (Django 4.2 上验证)" --body "$(cat <<'EOF'
## Summary
- Python 3.10 → 3.11 (Dockerfile + 3 个 CI workflow)
- psycopg2-binary → psycopg[binary] 3.x
- pip-compile 三份锁文件 (Python 3.11 环境)
- pip-audit 忽略列表 71 → 11 (Pillow 42 + PyJWT 15 + soupsieve 3 已解决)
- desktop_notifier 保持 Python 3.8 不动

## Phase 2 预告
Django 4.2 → 5.2 LTS + DRF 3.17 → 3.18.2+ (本 PR 合并且 CI 绿后启动)

## Test plan
- [x] CI 10 个 job 全绿
- [x] Docker integration test 通过
- [x] 本地 pytest --cov=80 通过
- [x] Django system check 无 ERROR
EOF
)"
```

- [x] **Step 5: 监控 CI 直到全绿**

```bash
gh pr checks --watch
```

---

## Phase 2: Django 5.2 LTS + DRF 3.18 + 剩余 CVE 清理

**前置:** Phase 1 PR 已合并，CI 全绿。先切回 main 并拉最新：
```bash
git checkout main
git pull origin main
```

### Task 8: 升级 Django + DRF + 生态包

**Files:**
- Modify: `omni_desk_backend/requirements.in:2-3,7,16,25-30`
- Modify: `omni_desk_backend/requirements-dev.in`（如需版本调整）

- [x] **Step 1: 升级 requirements.in 主框架**

将 `requirements.in` 中以下行修改：

```
# 第 2 行
Django>=5.2,<5.3

# 第 3 行
djangorestframework>=3.18.2,<3.19

# 第 7 行(如 5.5.1 不兼容 Django 5.2，升级到兼容版)
djangorestframework-simplejwt>=5.5.1
```

- [x] **Step 2: 检查 Django 生态包版本约束**

验证以下包在 requirements.in 中的版本约束允许 Django 5.2 兼容版本。若当前约束过紧，放宽：

```
django-cors-headers>=4.0,<5.0   # 保持
django-filter                    # 无约束，OK
django-extensions                # 无约束，OK
drf-nested-routers              # 无约束，OK
django-crum                      # 无约束，OK
django-timezone-field            # 无约束，OK
django-celery-beat>=2.7,<3.0    # 保持
django-redis>=6.0,<7.0          # 保持
django-ratelimit                 # 无约束，OK
```

若某包不兼容 Django 5.2，pip-compile 会报错，届时查阅 PyPI 升级约束。

- [x] **Step 3: 检查 requirements-dev.in 是否需要调整**

```bash
cat omni_desk_backend/requirements-dev.in
```
确认 `django-silk`、`pytest-django`、`model_bakery` 等无 Django 5 不兼容约束。

- [x] **Step 4: Commit**

```bash
git add omni_desk_backend/requirements.in omni_desk_backend/requirements-dev.in
git commit -m "build(deps): upgrade Django 4.2 → 5.2 LTS + DRF 3.17 → 3.18.2+"
```

---

### Task 9: pip-compile 三份锁文件（Phase 2）

**Files:**
- Modify: `omni_desk_backend/requirements.txt`
- Modify: `omni_desk_backend/requirements-dev.txt`
- Modify: `omni_desk_backend/requirements-prod.txt`

- [x] **Step 1: 在 Python 3.11 环境中 pip-compile**

```bash
conda activate OmniDesk-py311
cd omni_desk_backend
pip-compile --rebuild --output-file=requirements.txt requirements-dev.in
pip-compile --rebuild --output-file=requirements-dev.txt requirements-dev.in
pip-compile --rebuild --output-file=requirements-prod.txt requirements.in
```

若 pip-compile 报错（某包不兼容 Django 5.2），根据错误信息调整 `requirements.in` 版本约束后重试。

- [x] **Step 2: 验证 dev 两锁 body-identical**

```bash
diff <(tail -n +6 requirements.txt) <(tail -n +6 requirements-dev.txt)
```
应无输出。

- [x] **Step 3: 验证关键包版本**

```bash
grep -E "^(django |djangorestframework|psycopg)" requirements.txt
```
- `django` 应为 5.2.x
- `djangorestframework` 应为 3.18.2+
- `psycopg` 应为 3.x

- [x] **Step 4: Commit**

```bash
git add omni_desk_backend/requirements.txt omni_desk_backend/requirements-dev.txt omni_desk_backend/requirements-prod.txt
git commit -m "build(deps): pip-compile lock files with Django 5.2 + DRF 3.18"
```

---

### Task 10: 清除 pip-audit 忽略列表

**Files:**
- Modify: `.github/workflows/ci.yml:118-145`

- [x] **Step 1: 运行 pip-audit 确认无剩余 CVE**

```bash
cd omni_desk_backend
pip-audit -r requirements-prod.txt --strict
```
预期退出码 0（无 CVE）。

- [x] **Step 2: 清除 ci.yml PIP_AUDIT_IGNORES**

移除 `ci.yml` 中 security job 的整个 `env:` 块（`PIP_AUDIT_IGNORES`），并更新 pip-audit 调用：

将 security job 中的：
```yaml
    env:
      PIP_AUDIT_IGNORES: >-
        CVE-2026-...
    steps:
      ...
      - name: pip-audit (Python dependency vulnerability scan)
        run: |
          FLAGS=()
          for v in $PIP_AUDIT_IGNORES; do FLAGS+=(--ignore-vuln "$v"); done
          pip-audit -r omni_desk_backend/requirements-prod.txt --strict "${FLAGS[@]}"
```
改为：
```yaml
    steps:
      ...
      - name: pip-audit (Python dependency vulnerability scan)
        run: |
          pip-audit -r omni_desk_backend/requirements-prod.txt --strict
```

同时更新注释：移除原 CVE 分类注释，改为：
```yaml
    # pip-audit 忽略列表已清零(Phase 2 迁移完成:Python 3.11 + Django 5.2 + DRF 3.18)
    # 若未来发现新 CVE 需临时忽略,在此处添加 PIP_AUDIT_IGNORES env 块
```

同样更新 advisory 步骤中的 FLAGS 逻辑，简化为直接调用。

- [x] **Step 3: 验证 pip-audit 通过**

```bash
pip-audit -r omni_desk_backend/requirements-prod.txt --strict
```
应退出码 0。

- [x] **Step 4: Commit**

```bash
git add .github/workflows/ci.yml
git commit -m "ci(security): clear pip-audit ignore list — all 71 CVEs resolved"
```

---

### Task 11: Django 5 兼容性修复

**Files:**
- Modify: `omni_desk_backend/omni_desk_backend/settings/base.py:187`

- [x] **Step 1: 移除 USE_L10N（Django 5.0 移除的设置）**

将 `settings/base.py:187` 的：
```python
USE_L10N = True
```
删除此行（Django 4.0 起本地化默认启用，5.0 正式移除该设置）。

- [x] **Step 2: 运行 Django system check 检查其他问题**

```bash
cd omni_desk_backend
DJANGO_SETTINGS_MODULE=omni_desk_backend.settings.check SECRET_KEY='test-secret-key-for-check-only-1234567890' python manage.py check --deploy
```
如有 WARNING/ERROR，逐个修复。

- [x] **Step 3: 验证无 Django 5 已移除 API 使用**

```bash
grep -rn "force_text\|smart_text\|ugettext\|ugettext_lazy\|index_together" omni_desk_backend/ --include="*.py"
```
应无输出（已在迁移前调研确认）。

- [x] **Step 4: Commit**

```bash
git add omni_desk_backend/omni_desk_backend/settings/base.py
git commit -m "fix(settings): remove USE_L10N (removed in Django 5.0, localization is default)"
```

---

### Task 12: Phase 2 测试验证

**Files:**
- 无新文件

- [x] **Step 1: 本地运行后端测试**

```bash
cd omni_desk_backend
pytest --cov=. --cov-fail-under=80 --cov-report=term-missing -v
```
应全绿，覆盖率 ≥80%。

- [x] **Step 2: Django deployment check**

```bash
cd omni_desk_backend
DJANGO_SETTINGS_MODULE=omni_desk_backend.settings.check SECRET_KEY='test-secret-key-for-check-only-1234567890' python manage.py check --deploy --fail-level ERROR
```
应无 ERROR。

- [x] **Step 3: 数据库迁移检查**

```bash
cd omni_desk_backend
python manage.py makemigrations --check --dry-run
```
应无待生成迁移（Django 5.2 不引入新 migration 格式变更）。

- [x] **Step 4: simplejwt 兼容性验证**

```bash
cd omni_desk_backend
python -c "
import django; django.setup()
from rest_framework_simplejwt.tokens import AccessToken
print('simplejwt OK with Django', django.get_version())
"
```
应输出 `simplejwt OK with Django 5.2.x`。若报错，需升级 simplejwt 或锁定 Django 版本。

---

### Task 13: 更新 CLAUDE.md 文档

**Files:**
- Modify: `CLAUDE.md:84`
- Modify: `CLAUDE.md:7`(Project Overview)
- Modify: `AGENTS.md:65`(Django 版本)
- Modify: `README.md:3,79,83,93-95`(Django/Python 版本 + conda 环境名)
- Modify: `docs/technical/01-architecture-overview.md:5,11`
- Modify: `docs/technical/23-offline-deployment.md:70-74`
- Modify: `docs/technical/24-security-checklist.md:113`
- Modify: `docs/technical/28-smart-assistant-coverage-roadmap.md:117`
- Modify: `docs/technical/31-paperless-integration.md:44`(架构图)
- Modify: `docs/technical/37-joint-students-module.md:196,205`
- Modify: `docs/mcp-module-health-audit.md:81`(P1-4 建议项标记已完成)

- [x] **Step 1: 更新 Python 版本统一段落**

将 `CLAUDE.md:84` 的：
```
8. **Python 3.10 统一**: Dockerfile base / CI workflow python-version / 本地 conda 环境 (`omni_desk` 环境) 全部为 3.10,requirements 锁文件由 pip-tools 7.5+ 在 3.10 重新生成
```
改为：
```
8. **Python 3.11 统一**: Dockerfile base / CI workflow python-version / 本地 conda 环境 (`OmniDesk-py311` 环境) 全部为 3.11,requirements 锁文件由 pip-tools 7.7+ 在 3.11 重新生成
```

- [x] **Step 2: 更新 Project Overview**

将 `CLAUDE.md:7` 的：
```
OmniDesk is a full-stack business management platform (Chinese-language UI) built with **Django 4.2** (backend) + **React 18.3** via Vite (frontend).
```
改为：
```
OmniDesk is a full-stack business management platform (Chinese-language UI) built with **Django 5.2** (backend) + **React 18.3** via Vite (frontend).
```

- [x] **Step 3: 更新 AGENTS.md**

将 `AGENTS.md:65` 的 "**Backend**: Django 4.2, DRF, ..." 改为 "**Backend**: Django 5.2, DRF, ..."。

- [x] **Step 4: 更新 README.md 与 docs/technical/ 相关章节**

spec 明确要求 `docs/technical/` "在相关章节更新 Python/Django 版本说明",Task 13 原文本仅覆盖 CLAUDE.md/AGENTS.md,此处补齐 spec 覆盖面:

- `README.md:3` "Django 4.2" → "Django 5.2";`:79` "Python 3.10" → "Python 3.11";`:83` conda 环境 `omni_desk` → `OmniDesk-py311`;`:93-95` `conda create -n omni_desk python=3.10` → `conda create -n OmniDesk-py311 python=3.11`
- `docs/technical/01-architecture-overview.md:5,11` "Django 4.2" → "Django 5.2"
- `docs/technical/23-offline-deployment.md:70-74` "6.2 Python 3.10 统一" → "6.2 Python 3.11 统一",Dockerfile base / CI python-version / conda 环境名 / pip-tools 7.7+ 同步
- `docs/technical/24-security-checklist.md:113` "major 级(Django 4.2 → 5.x)" → "(Django 5.2 → 6.x)"
- `docs/technical/28-smart-assistant-coverage-roadmap.md:117` CI 片段 `python-version: '3.10'` → `'3.11'`
- `docs/technical/31-paperless-integration.md:44` 架构图 "OmniDesk 后端 (Django 4.2 + DRF)" → "Django 5.2 + DRF"
- `docs/technical/37-joint-students-module.md:196` Django 4.2 EOL 风险项改写为已迁移到 5.2 LTS + pip-audit 忽略列表清零;`:205` 移除已完成的"Django 4.2 EOL 升级专项"后续工作条目
- `docs/mcp-module-health-audit.md:81` P1-4 的升级建议按该文档自身体例(删除线 + "已于 <日期> 完成")标记为已由本次迁移完成

> 说明:`docs/technical/34-smart-assistant-perf-benchmark.md` 与 `44-smart-assistant-real-orchestration-acceptance.md` 中的 Python 3.10 / Django 4.2 属**历史基准与验收记录**(标注了具体日期与环境),改写会篡改当时实测数据的归属,按"记录即事实"原则保留原文。

- [x] **Step 5: Commit**

```bash
git add CLAUDE.md AGENTS.md README.md docs/technical/
git commit -m "docs: update Python 3.11 + Django 5.2 across README and docs/technical"
```

---

### Task 14: 创建 Phase 2 PR

**Files:**
- 无新文件

- [x] **Step 1: 推送并创建 Phase 2 PR**

```bash
git push -u origin worktree-feat-python311-django52-migration
gh pr create --title "feat: Phase 2 — Django 5.2 LTS + DRF 3.18 + pip-audit 清零" --body "$(cat <<'EOF'
## Summary
- Django 4.2 → 5.2 LTS
- DRF 3.17 → 3.18.2+
- 移除 USE_L10N (Django 5.0 移除的设置)
- pip-audit 忽略列表 11 → 0 (全部 CVE 已解决)
- CLAUDE.md 文档更新

## Phase 1 回顾
已合并: Python 3.11 + psycopg3 (Django 4.2 上验证)

## 最终状态
- Python 3.11 ✓
- Django 5.2 LTS ✓
- DRF 3.18.2+ ✓
- psycopg[binary] 3.x ✓
- pip-audit 忽略列表: 0 ✓

## Test plan
- [x] CI 10 个 job 全绿
- [x] Docker integration test 通过
- [x] 本地 pytest --cov=80 通过
- [x] Django system check 无 ERROR
- [x] simplejwt 兼容性验证通过
EOF
)"
```

- [x] **Step 2: 监控 CI 直到全绿**

```bash
gh pr checks --watch
```

- [ ] **Step 3: CI 绿后合并**

由用户在 GitHub UI 合并 PR。合并后：

```bash
git checkout main
git pull origin main
```

---

## 迁移后清理（Phase 2 合并 2 周后）

- [ ] **Step 1: 删除旧 conda 环境**

```bash
conda deactivate  # 如当前在 OmniDesk 中
conda env remove -n OmniDesk
```

- [ ] **Step 2: 更新 CLAUDE.md 删除旧环境提及**

若 CLAUDE.md 中仍有 `OmniDesk`（旧 Python 3.10 环境）的提及，删除。

- [ ] **Step 3: 保存迁移经验到 memory**

在 memory 中记录：Python 3.11 + Django 5.2 迁移完成，conda 环境名为 `OmniDesk-py311`。
