# Python 3.11 + Django 5.2 LTS 迁移设计

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task.

**Goal:** 将 OmniDesk 主栈从 Python 3.10 + Django 4.2 + psycopg2-binary 迁移到 Python 3.11 + Django 5.2 LTS + psycopg3,解锁 71 个已接受风险的 CVE 修复版。desktop_notifier 子项目保持 Python 3.8 不动。

**Architecture:** 两阶段 PR,每阶段独立可验证/回滚。Phase 1 在 Django 4.2 上先完成 Python 3.11 + psycopg3 迁移( Django 4.2 官方支持 psycopg3),解锁 Pillow/PyJWT/soupsieve 共 60 个 CVE。Phase 2 升级到 Django 5.2 LTS + DRF 3.18(要求 Django ≥5.2),同步清理剩余 11 个 CVE 忽略项。

**Tech Stack:** Python 3.11 / Django 5.2 LTS / DRF 3.18.2+ / psycopg[binary] 3.x / djangorestframework-simplejwt 5.5.x / Docker `python:3.11-slim-bookworm` / conda 环境 `OmniDesk-py311`(新建,与现有 `OmniDesk` 并行,迁移完成后删除旧环境)

**Spec 来源:** PR #544 合并遗留项 + 用户立项决策

## Global Constraints

- **desktop_notifier 子项目保持 Python 3.8** —— 独立 CI workflow(`desktop_notifier_ci.yml`)不动,依赖链单独评估
- **CI 必须全程保持绿** —— 每阶段 PR 合并时,所有 10 个 CI job 必须绿(check-lockfiles/lint-backend/test-backend/security/lint-frontend/test-frontend/build-frontend/typecheck/shell-tests/docker-integration)
- **pip-audit 忽略列表单调递减** —— Phase 1 完成后从 71 减到 ≤11(Django 4.2 EOL 8 + DRF 3),Phase 2 完成后到 0;任何阶段不允许新增忽略项
- **不污染 conda base** —— 新建 `OmniDesk-py311` 环境;迁移完成并验证 2 周后才删除旧 `OmniDesk` 环境
- **Docker 镜像增量构建友好** —— Dockerfile `FROM python:3.11-slim-bookworm` 改动会失效旧缓存,但这是必要变更;requirements 锁改动不触发 Dockerfile rebuild
- **Windows 7 兼容** —— Python 3.11 后端不影响前端浏览器兼容;前端仍走 Chrome 109/Edge 109 目标(本次迁移不涉及前端)

---

## 当前状态(2026-12-04)

| 组件 | 当前版本 | CVE 风险 | 修复版要求 |
|---|---|---|---|
| Python | 3.10.19 | — | 3.11+ |
| Django | 4.2.30(EOL 2026-04) | 8 个无补丁 CVE | 5.x |
| DRF | 3.17.2 | 3 个(GHSA-33wh/3547/xw6w) | 3.18.2+(要求 Django ≥5.2) |
| Pillow | 12.3.0 | 42 个 | 13.0.0+(要求 Python ≥3.11) |
| PyJWT | 2.13.0 | 15 个 | 2.14.0+(要求 Python ≥3.11) |
| soupsieve | 2.10 | 3 个 | 3.0.2+(要求 Python ≥3.11) |
| psycopg2-binary | 2.9.13 | 无已知 | 3.x(官方推荐,无 CVE 强制) |
| djangorestframework-simplejwt | 5.5.1 | 无已知 | 与 Django 5.2 兼容性待验证(5.2.7 有 timezone deprecation 报告) |
| celery | 5.7.0 | 无已知 | — |
| redis | 7.4.1 | 无已知 | — |

**pip-audit 忽略总数:71 个**(见 `.github/workflows/ci.yml` `PIP_AUDIT_IGNORES`)

## 目标状态

| 组件 | 目标版本 | 解锁效果 |
|---|---|---|
| Python | 3.11.x | 解锁 Pillow/PyJWT/soupsieve 升级 |
| Django | 5.2.x LTS(至 2029-04) | 解锁 DRF 3.18+;消除 EOL 风险 |
| DRF | 3.18.2+ | 修复 3 个 GHSA |
| Pillow | 13.x | 修复 42 个 CVE |
| PyJWT | 2.14+ | 修复 15 个 CVE |
| soupsieve | 3.0.2+ | 修复 3 个 CVE |
| psycopg[binary] | 3.x | 官方推荐;Django 5.x 默认路径 |
| pip-audit 忽略列表 | 0 | 完全干净 |

---

## 受影响文件盘点

### CI / Workflow

| 文件 | 改动 |
|---|---|
| `.github/workflows/ci.yml` | 7 处 `python-version: "3.10"` → `"3.11"`(check-lockfiles / lint-backend / test-backend / security / typecheck 等 job);pip-audit `PIP_AUDIT_IGNORES` 列表缩减 |
| `.github/workflows/smart-assistant-coverage.yml` | `python-version: '3.10'` → `'3.11'` |
| `.github/workflows/deploy-test.yml` | `python-version: '3.10'` → `'3.11'` |
| `.github/workflows/desktop_notifier_ci.yml` | **不动**(desktop_notifier 保持 Python 3.8) |

### Docker

| 文件 | 改动 |
|---|---|
| `deployment/docker/omni_desk_backend/Dockerfile` | `FROM python:3.10-slim-bookworm` → `FROM python:3.11-slim-bookworm` |

### 后端依赖

| 文件 | 改动 |
|---|---|
| `omni_desk_backend/requirements.in` | `psycopg2-binary>=2.9,<3.0` → `psycopg[binary]>=3.2`(`psycopg` 是 psycopg3 的包名,`[binary]` extra 安装预编译二进制);`django>=4.2,<5.0` → `django>=5.2,<5.3`(Phase 2);`djangorestframework>=3.17,<3.18` → `djangorestframework>=3.18.2,<3.19`(Phase 2);`pillow`、`pyjwt`、`soupsieve` 移除版本上限或升下限 |
| `omni_desk_backend/requirements-dev.in` | 同步调整(若有显式版本约束);`django-silk`、`model-bakery`、`pytest-django` 等需验证 Django 5 兼容 |
| `omni_desk_backend/requirements.txt` | pip-compile 重编译 |
| `omni_desk_backend/requirements-dev.txt` | pip-compile 重编译 |
| `omni_desk_backend/requirements-prod.txt` | pip-compile 重编译 |

### 后端代码

| 文件 | 改动 |
|---|---|
| `omni_desk_backend/omni_desk_backend/settings/*.py` | 检查 Django 5.x 不兼容项(详见风险);`DATABASES['default']['ENGINE']` 不变(`django.db.backends.postgresql` 自动检测 psycopg3);可能需加 `DEFAULT_AUTO_FIELD = 'django.db.models.BigAutoField'`(若未设置,4.0 起默认已是 BigAutoField,无影响) |
| `omni_desk_backend/` 下代码 | grep 检查 `django.utils.timezone` 旧 API、`force_text`、`smart_text`、`ugettext` 等 Django 5 移除的 API —— 初步盘点未命中(已在调研中确认) |

### 文档 / 配置

| 文件 | 改动 |
|---|---|
| `CLAUDE.md` | 更新"Python 3.10 统一"段落为"Python 3.11 统一";新增 conda 环境名 `OmniDesk-py311`(迁移期);迁移完成后删除旧环境名提及 |
| `docs/technical/` | 新增迁移章节或在相关章节更新 Python/Django 版本说明 |
| `omni_desk_backend/README.md`(若有) | 更新 Python 版本要求 |

---

## 推荐执行方案:两阶段 PR

### Phase 1:Python 3.11 + psycopg3(Django 4.2 上验证)

**目标:** 在 Django 4.2(仍 EOL,但已接受风险)上先完成 Python 3.11 + psycopg3 迁移,解锁 Pillow/PyJWT/soupsieve 共 60 个 CVE。过渡态合法 —— Django 4.2 官方支持 psycopg3。

**详细变更:**

1. **Dockerfile**
   - `FROM python:3.10-slim-bookworm` → `FROM python:3.11-slim-bookworm`
   - 验证:无其他 3.10 特定指令

2. **CI workflows**(除 `desktop_notifier_ci.yml`)
   - 所有 `python-version: "3.10"` → `"3.11"`
   - 涉及:`ci.yml`(7 处)、`smart-assistant-coverage.yml`(1 处)、`deploy-test.yml`(1 处)

3. **requirements.in**(仅改 psycopg + Python 版本相关的包)
   - `psycopg2-binary>=2.9,<3.0` → `psycopg[binary]>=3.2`
   - `pillow>=12.0` → `pillow>=13.0`(若有)
   - `pyjwt>=2.13` → `pyjwt>=2.14`(若有)
   - `soupsieve>=2.10` → `soupsieve>=3.0.2`(若有)
   - **Django 与 DRF 版本约束暂不动**(Phase 2 改)

4. **requirements-dev.in**(同步)

5. **pip-compile 重编译三份锁**
   - 在 `omni_desk_backend/` 目录下执行,确保 `# via -r requirements.in` 注释使用相对路径
   - `pip-compile --rebuild --output-file=requirements.txt requirements-dev.in`
   - `pip-compile --rebuild --output-file=requirements-dev.txt requirements-dev.in`
   - `pip-compile --rebuild --output-file=requirements-prod.txt requirements.in`
   - 验证 body-identical:`diff <(tail -n +6 requirements.txt) <(tail -n +6 requirements-dev.txt)` 应无输出

6. **pip-audit 忽略列表更新**
   - 移除 Pillow 42 个 + PyJWT 15 个 + soupsieve 3 个 = 60 个
   - 保留 Django 4.2 EOL 8 个 + DRF 3 个 = 11 个
   - 验证:`ci.yml` 中 `PIP_AUDIT_IGNORES` 列表更新

7. **本地 conda 环境**
   - 新建:`conda create -n OmniDesk-py311 python=3.11`
   - 安装开发依赖:`pip install -r requirements-dev.txt`
   - 验证:`python -c "import django; print(django.get_version())"` 应输出 4.2.x

8. **测试验证**
   - 本地:`pytest --cov=80` 跑通
   - CI:10 个 job 全绿
   - psycopg3 专项:连接 PostgreSQL、跑迁移、跑原始 SQL 查询(我们只有 4 处 raw SQL)

**Phase 1 完成状态:**
- Python 3.11 ✓
- psycopg3 ✓
- Django 4.2(仍 EOL)
- Pillow 13+ / PyJWT 2.14+ / soupsieve 3.0.2+
- pip-audit 忽略:11 个(Django 4.2 EOL 8 + DRF 3)

### Phase 2:Django 5.2 LTS + DRF 3.18 + 剩余 CVE 清理

**目标:** 在 Phase 1 基础上升级到 Django 5.2 LTS + DRF 3.18.2+,完全消除 CVE 接受风险。

**前置:** Phase 1 已合并,CI 全绿。

**详细变更:**

1. **requirements.in**(主框架升级)
   - `django>=4.2,<5.0` → `django>=5.2,<5.3`(锁定 LTS 系列)
   - `djangorestframework>=3.17,<3.18` → `djangorestframework>=3.18.2,<3.19`
   - 检查并升级相关 Django 生态包:
     - `django-celery-beat`、`django-cors-headers`、`django-crum`、`django-extensions`、`django-filter`、`django-ratelimit`、`django-redis`、`django-timezone-field`
     - `djangorestframework-simplejwt`(需验证 Django 5.2 兼容;若 5.5.1 不兼容,需升版本)
     - `drf-nested-routers`
   - 移除 `psycopg2-binary` 残留(若 Phase 1 未完全清理)

2. **requirements-dev.in**(同步)
   - `django-silk`、`model-bakery`、`pytest-django`、`pytest-factoryboy`、`pytest-cov` 等需验证 Django 5 兼容
   - 升级版本约束

3. **pip-compile 重编译三份锁**(同 Phase 1 步骤 5)

4. **pip-audit 忽略列表清空**
   - 移除 Django 4.2 EOL 8 个 + DRF 3 个 = 11 个
   - 验证:`PIP_AUDIT_IGNORES` 为空或移除整个 `env:` 块(若为空)

5. **Django 5.x 兼容性修复**
   - 跑 `python manage.py check --deploy` 看 warnings
   - 修可能出现的:
     - `django.utils.timezone` 旧 API 调用(Phase 1 调研未发现,但需复验)
     - `index_together` Meta 选项(5.1 移除,应已无)
     - 其他 deprecated API
   - 验证 simplejwt 与 Django 5.2 兼容(若 5.2.7 有时区问题,可能需要锁定 Django 5.2.0-5.2.6 或升级 simplejwt)

6. **测试验证**
   - 本地 pytest 全跑
   - CI 全绿
   - Docker integration test 跑通(已有 job 验证)
   - 冒烟测试:登录 API、受保护端点、前端代理

**Phase 2 完成状态:**
- Python 3.11 ✓
- Django 5.2 LTS ✓
- DRF 3.18.2+ ✓
- psycopg3 ✓
- pip-audit 忽略:0 个

### 替代方案(已评估,不推荐)

**方案 B:单 PR 一步到位**
- 所有改动合一个 PR
- 优点:原子
- 缺点:大,CI 红灯调试困难,回滚影响大,review 困难
- 不推荐:违背"保持 CI 绿"原则

**方案 C:三阶段拆分**
- PR1:Python 3.11 单独
- PR2:psycopg3 单独
- PR3:Django 5.2 + DRF 3.18
- 缺点:PR1/PR2 单独意义不大(DRF 升级必须等 PR3 才能解锁,拆不开);PR 多,协调成本高
- 不推荐:过细,违反 YAGNI

---

## 风险评估

| 风险 | 等级 | 缓解 |
|---|---|---|
| simplejwt 5.5.1 与 Django 5.2.7 不兼容(`django.utils.timezone` deprecation) | 中 | Phase 2 前验证;若不兼容,要么升级 simplejwt 到兼容版,要么锁定 Django 5.2.0-5.2.6;备选方案:临时保留 Django 4.2 EOL 风险,等 simplejwt 更新 |
| Django 生态包(共 11 个)与 Django 5.2 不兼容 | 低-中 | Phase 2 前逐个查 PyPI 页面 / changelog;若有不兼容,先升级到兼容版本;最坏情况:保留旧版本 + 接受风险 |
| psycopg3 与现有代码不兼容 | 低 | 调研已确认未使用 psycopg2 特有 API;4 处 raw SQL 需验证;psycopg3 与 psycopg2 在 Django ORM 层面 API 兼容 |
| CI 锁文件漂移 | 低 | 用 `pip-compile --rebuild` 重编译,CI 用相同命令验证;已建立门禁(check-lockfiles job) |
| conda 环境切换导致本地开发中断 | 低 | 新建 `OmniDesk-py311` 与旧 `OmniDesk` 并行;迁移完成验证 2 周后才删旧环境 |
| Docker 镜像缓存失效 | 低 | 必要变更;首次 build 慢,后续正常 |
| Windows 7 兼容性 | 无 | Python 3.11 后端不影响前端;前端仍走 Chrome 109/Edge 109 目标 |

---

## 回滚策略

**Phase 1 回滚:**
- 若 Phase 1 PR 合并后发现 psycopg3 严重问题:revert PR,恢复 psycopg2-binary + Python 3.10
- Docker 镜像回滚到上一个 tag:`docker pull ghcr.io/onemuggle/omnidesk-backend:<previous-tag>`
- conda 环境:旧 `OmniDesk` 仍保留(迁移完成后才删),可立即切换

**Phase 2 回滚:**
- 若 Django 5.2 严重问题:revert Phase 2 PR,保留 Phase 1(Python 3.11 + psycopg3 + Django 4.2)
- 回滚到 Phase 1 完成状态,而非 Phase 0
- 数据迁移:Django 4.2 → 5.2 若跑了 migration,回滚需 `python manage.py migrate <app> <previous_migration>`;Phase 2 前记录当前 migration 状态

**数据备份:**
- Phase 1/2 合并前各跑一次 `python manage.py backup_db`
- Docker compose 环境:`docker compose exec db pg_dump ...`

---

## 测试策略

**每阶段必须验证:**

1. **单元/集成测试**
   - `pytest --cov=80` 本地跑通
   - CI `test-backend` job 全绿
   - 覆盖率 ≥80%

2. **Django system check**
   - `python manage.py check --deploy` 无 ERROR
   - WARNING 记录并跟踪(非阻断)

3. **数据库迁移**
   - `python manage.py makemigrations --check --dry-run` 验证无未生成迁移
   - `python manage.py migrate` 跑通
   - 跑迁移前后 `python manage.py showmigrations` 对比

4. **psycopg3 专项**(Phase 1)
   - 连接 PostgreSQL:跑 `python manage.py dbshell` 验证
   - 4 处 raw SQL 验证:跑相关 API endpoint,确认返回正确
   - 连接池测试:并发请求,验证连接正确释放

5. **Django 5.x 专项**(Phase 2)
   - `python manage.py check --deploy` 无新 WARNING
   - 登录 API:`curl -X POST /api/auth/login/` 验证 JWT 签发
   - 受保护端点:`curl -H "Authorization: Bearer $TOKEN" /api/users/me/` 验证

6. **Docker integration**
   - CI `docker-integration` job 全绿
   - 后端/前端/数据库/Redis 健康检查通过
   - 登录 API + 受保护端点 + 前端代理测试通过

7. **冒烟测试**
   - CI `shell-tests` job 全绿
   - 部署现场脚本 `smoke_native.sh` 关键探测通过

**CI 门禁:**
- 每阶段 PR 合并时,所有 10 个 CI job 必须绿
- 任一 job 红,阻断合并,先修

---

## 里程碑

- [ ] **M1:** Phase 1 PR 创建(本地开发完成,CI 本地预跑通过)
- [ ] **M2:** Phase 1 PR 合并(CI 全绿,PR review 通过)
- [ ] **M3:** Phase 1 部署验证(Docker integration test 跑通,本地冒烟通过)
- [ ] **M4:** Phase 2 PR 创建
- [ ] **M5:** Phase 2 PR 合并
- [ ] **M6:** Phase 2 部署验证
- [ ] **M7:** 2 周观察期结束,删除旧 conda 环境 `OmniDesk`,更新文档

---

## 验收标准

- [ ] Python 3.11.x 在 Docker / CI / conda 三处统一
- [ ] Django 5.2.x LTS 在 Docker / CI / conda 三处统一
- [ ] DRF 3.18.2+ 在 Docker / CI / conda 三处统一
- [ ] psycopg[binary] 3.x 替换 psycopg2-binary,无代码层 psycopg2 特有 API 调用
- [ ] pip-audit 忽略列表清零(`PIP_AUDIT_IGNORES` 为空或移除)
- [ ] CI 10 个 job 全绿(除 `desktop_notifier_ci.yml` 保持 3.8)
- [ ] Docker integration test 全绿
- [ ] 本地 conda 环境 `OmniDesk-py311` 可正常开发,旧 `OmniDesk` 环境 2 周后删除
- [ ] CLAUDE.md / docs/technical/ 文档已更新
