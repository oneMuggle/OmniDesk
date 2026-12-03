# OmniDesk 原生部署（可改源码）方案设计

- 日期：2026-12-03
- 状态：设计已确认，待实施
- 相关：`docs/technical/02-deployment-guide.md`、`docs/technical/30-release-channels.md`

## 1. 背景与目标

### 1.1 问题

现有部署链路全部基于 Docker 镜像：

- `deployment/docker/package_offline_bundle.sh` 打出的是 `docker save` 的镜像 tar，不含源码。
- `deployment/docker/docker-compose.prod.yml` 把 backend / frontend / worker 都跑在镜像里。
- `deployment/docker/upgrade.sh` 的升级动作是 `docker load` + `compose down` + `compose up -d`。

由此产生两个现场痛点：

1. **改不了源码**。现场出问题只能改镜像 → 重新构建 → 重新打包 → 重新分发，链路长、周期长。日志说"改一行配置"实际要重走整条发布流水线。
2. **问题定位困难**。故障发生在镜像内部的进程里，现场没有源码、没有 pip 环境、无法本地复现、无法直接打日志、断点调试。

### 1.2 目标

新增一条**原生部署链路**，与现有 Docker 链路并存（不替换、不废弃）：

| 目标 | 验收标准 |
|---|---|
| 部署后可改源码 | 现场直接编辑 `/opt/omnidesk/current/backend/` 下的 `.py`，重启 systemd 服务即生效，无需重新打包 |
| 前端可改可重建 | 现场编辑 `src/*.jsx` 后执行 `npm run build`，nginx 即提供新产物 |
| 离线可交付 | 一个 tar 包内含全部运行时（Python / Node / 依赖），目标机无需联网 |
| 升级可回滚 | 升级 = 切换 `current` 软链；回滚 = 切回旧版本目录，秒级 |
| 数据不丢 | 升级不触碰数据库与 media；回滚不删数据 |
| 与现网并行 | `deployment/docker/` 全量保留，不做修改 |

### 1.3 非目标

- 不废弃 Docker 链路，不改 `deployment/docker/` 下任何现有文件。
- 不把 RAGFlow / paperless 原生化（继续用官方镜像）。
- 不支持 Windows 部署（目标平台为 Linux）。
- 不做多节点 / 高可用。
- 不做自动化的版本号推导与发布（沿用现有 `manage.py generate_release`）。

## 2. 关键调研结论

### 2.1 应用层本身与 Docker 无耦合

`omni_desk_backend/omni_desk_backend/settings/base.py` + `production.py` 的所有生产配置都是环境变量驱动的：`POSTGRES_*` / `DB_HOST` / `DB_PORT` / `SECRET_KEY` / `DJANGO_ALLOWED_HOSTS` / `CORS_ALLOWED_ORIGINS` / `CSRF_TRUSTED_ORIGINS` / `USE_HTTPS` / `CELERY_BROKER_URL` / `CACHE_REDIS_URL` / `PAPERLESS_URL` / `RAGFLOW_API_ENDPOINT`。

真正与 Docker 绑定的只有 4 处：

| # | 位置 | 内容 | 处理方式 |
|---|---|---|---|
| C1 | `.env.production` | `DB_HOST=db` / `REDIS_HOST=redis` / `CELERY_BROKER_URL=redis://…@redis:6379/0` 等服务名 | 原生链路改用 `127.0.0.1` + 端口映射 |
| C2 | `omni_desk_frontend/nginx.conf` | `proxy_pass http://backend:8000` | 新建 native 版 nginx 模板，指向 `127.0.0.1:8000` |
| C3 | `deployment/docker/*.sh` | `docker compose` / `docker load` / `docker inspect` | 新建 `deployment/native/scripts/`，不复用这些脚本 |
| C4 | `deployment/docker/*.sh` | `compose exec backend python manage.py …` | 改为 `cd current/backend && shared/venv/bin/python manage.py …` |

### 2.2 需要一处 settings 改动

`base.py` / `production.py` 中：

```python
STATIC_ROOT = os.path.join(BASE_DIR, "staticfiles")   # BASE_DIR = <backend 源码根>
MEDIA_ROOT  = os.path.join(BASE_DIR, "media")
```

在版本目录方案下 `BASE_DIR` = `/opt/omnidesk/current/backend`，`MEDIA_ROOT` 会跟着版本走 —— **用户上传的文件会在升级时"消失"**（实际是被遗弃在新版本目录里）。

处理方式：给 `MEDIA_ROOT` 加环境变量覆盖，默认值不变。

```python
# base.py 与 production.py 同步
MEDIA_ROOT = os.environ.get("OMNIDESK_MEDIA_ROOT", os.path.join(BASE_DIR, "media"))
```

`STATIC_ROOT` **不覆盖**：静态文件是版本相关的（与该版本前端/后端代码匹配），留在版本目录内由 `collectstatic` 生成即可；nginx 的 `/django-static/` 反代给 Django（whitenoise 从 `STATIC_ROOT` 提供），位置对 nginx 透明。

该改动向后兼容：未设置 `OMNIDESK_MEDIA_ROOT` 时行为完全不变，Docker 链路零影响。

### 2.3 可直接复用的既有资产

| 资产 | 复用方式 |
|---|---|
| `deployment/docker/upgrade_state.sh` | 状态机 + 升级锁 + `SAFE_STOPPED` 守卫，**原样复制**到 native 链路（`compose` 调用点需替换为 systemd） |
| `upgrade.sh` 的 10 步流程 | 步骤骨架照搬，Step 3（load 镜像）与 Step 7（compose up）换成"解包 + 切软链" |
| `manage.py backup_db / restore_db / check_migrations / list_versions` | 原样使用（本来就在 backend 源码里） |
| `smoke_tests.sh` 的 HTTP 探针（阶段 2+） | 原样复用，只改阶段 1 与非 HTTP 阶段的执行方式 |
| `docker-compose.offline.yml` | 精简为只含中间件（db / redis / ragflow / ragflow-mysql / paperless*） |
| 渠道与版本校验逻辑 | 照搬 `package_offline_bundle.sh` 的 version format guard 与 channel↔branch guard |

### 2.4 仓库中不存在的资产（需新建）

全仓库没有任何 `*.service`、`gunicorn*.py`、`supervisord*` 文件。原生进程管理层是全新建设。

## 3. 总体架构

### 3.1 分层

```
┌─────────────────────────────────────────────────────────┐
│ 宿主机                                                 │
│                                                         │
│  nginx (宿主机)  :80 ──┬── /                → current/frontend/build (静态)│
│                        ├── /api/ /admin/   → 127.0.0.1:8000 (gunicorn)    │
│                        ├── /django-static/ → 127.0.0.1:8000 (whitenoise)  │
│                        └── /media/         → 127.0.0.1:8000 (Django 媒体) │
│                                                         │
│  systemd                                                 │
│    omnidesk-backend.service → gunicorn 127.0.0.1:8000   │
│    omnidesk-worker.service  → celery -A omni_desk_backend worker │
│    omnidesk-beat.service    → celery -A omni_desk_backend beat   │
│                                                         │
│  /opt/omnidesk/  (源码,可编辑)                          │
│    current → versions/0.7.0-alpha.3                      │
│    versions/<ver>/backend/  <py 源码>                    │
│    versions/<ver>/frontend/ <jsx 源码> + build/          │
│    shared/venv  shared/media  shared/static  shared/env   │
└─────────────────────────────────────────────────────────┘
┌─────────────────────────────────────────────────────────┐
│ Docker (仅中间件)  docker compose -f compose/docker-compose.middleware.yml│
│    db (postgres:14-alpine)      redis (redis:7-alpine)   │
│    ragflow + ragflow-mysql                                  │
│    端口: PG 5432 → 宿主 5432, Redis 6379 → 宿主 6379      │
└─────────────────────────────────────────────────────────┘
```

> **paperless 不进 compose**：现有生产链路（`docker-compose.prod.yml` / `docker-compose.offline.yml`）都不含 paperless 服务，`PAPERLESS_URL` 指向运维方自建的外部实例。原生链路沿用此约定 —— paperless 是**可选外部服务**，不参与 `doctor.sh` 的必检项。

**为什么中间件留 Docker**：RAGFlow（`infiniflow/ragflow:v0.16.0`）依赖特定 MySQL / ES / MinIO 组合，原生化成本极高且无收益；paperless 同理。把 Docker 限制在"难原生化的重服务"，应用层完全裸奔。

### 3.2 目录布局

```
/opt/omnidesk/
├── current -> versions/0.7.0-alpha.3        # 软链，指向当前生效版本
├── versions/
│   ├── 0.7.0-alpha.3/
│   │   ├── backend/          # Django 源码（可编辑）
│   │   └── frontend/         # 前端源码（可编辑）+ build/ 产物
│   └── 0.7.0-alpha.2-frozen-20261203T101500Z/   # 升级时归档的旧版本（保留现场改动）
├── shared/                   # 跨版本共享，升级不覆盖
│   ├── venv/                 # Python 虚拟环境（依赖）
│   ├── node/                 # 便携 Node 20 运行时
│   ├── node_modules/         # 前端依赖（跨版本共享）
│   ├── media/                # 用户上传文件（数据，升级不动）
│   ├── env/
│   │   ├── omnidesk.env      # systemd 扁平 env（无 ${} 展开）
│   │   └── compose.env       # compose 格式 env（保留 ${}）
│   ├── backups/              # 备份归档
│   └── runtime/              # 日志、升级状态机 state.json、celerybeat-schedule
└── bin/                      # 运维脚本（deploy/rollback/status/doctor/backup）
```

> `STATIC_ROOT`（collectstatic 产物）**留在版本目录内**（`versions/<ver>/backend/staticfiles/`），不放入 `shared/`。理由见 §2.2：静态文件与该版本代码强相关，不应跨版本共享。

**版本目录 + 软链**（已确认的方案 B）带来的三个直接好处：

1. **回滚 = 切软链**（秒级），旧版本目录原样保留。
2. **现场改动不会被升级覆盖**：升级时旧版本目录先"冻结改名"（`versions/<old>-frozen-<ts>/`），新版本解包到新目录。改动留在归档目录里，不会被删。
3. **依赖只装一次**：`shared/venv` 与 `shared/node_modules` 跨版本共享，避免每次升级重装依赖（Docker 链路里这是镜像层的天然优势，原生需要显式做）。

## 4. 离线包结构

```
omnidesk-native-<channel>-v<version>.tar.gz
└── omnidesk-native-<channel>-v<version>/
    ├── app/
    │   ├── backend/              # Django 源码（不含 .git / __pycache__ / node_modules）
    │   ├── frontend/             # 前端源码
    │   ├── VERSION
    │   └── CHANGELOG.md
    ├── runtime/
    │   ├── python/               # 便携 CPython 3.10 (python-build-standalone)
    │   ├── node/                 # 便携 Node 20 (官方 tar.xz)
    │   ├── wheelhouse/           # pip wheelhouse（requirements-prod.txt 的全部 wheel）
    │   └── npm-cache/            # npm 离线缓存（npm ci --offline 可用）
    ├── compose/
    │   ├── docker-compose.middleware.yml
    │   └── .env.production       # compose 格式 env（由模板生成）
    ├── scripts/                  # deploy / install / rollback / status / doctor / backup
    ├── systemd/                  # 三个 .service 文件
    ├── nginx/omnidesk.conf       # 宿主机 nginx 站点配置模板
    ├── env/
    │   └── omnidesk.env.example  # systemd 扁平 env 模板
    ├── BUILD-MANIFEST.json       # 版本 / 渠道 / 校验和（复用现有 manifest 结构）
    ├── CHECKSUMS.sha256
    └── INSTALL.md                # 现场安装步骤
```

### 4.1 便携运行时的取舍

| 运行时 | 方案 | 理由 |
|---|---|---|
| Python 3.10 | `python-build-standalone` 的 `cpython-3.10.*-x86_64-unknown-linux-gnu-install_only.tar.gz` | 自带 glibc 兼容 shim，不依赖系统 Python；版本与 CI 一致（3.10） |
| Node 20 | 官方 `node-v20.*-linux-x64.tar.xz` | 与前端 `package.json` engines / `node:20-alpine` 对齐；npm 版本与 npm-cache 强耦合，必须同版本 |
| Python 依赖 | `pip wheel --wheel-dir=runtime/wheelhouse -r requirements-prod.txt` | 目标机 `pip install --no-index --find-links=wheelhouse` 完全离线 |
| 前端依赖 | 打包机执行 `npm ci` 填充 `~/.npm/_cacache`，随包分发 | 目标机 `npm ci --offline --cache runtime/npm-cache` |

**glibc 约束**：Node 20 官方二进制要求 glibc ≥ 2.28。目标机 Ubuntu 22.04（glibc 2.35）满足；CentOS 7（glibc 2.17）**不满足**。`doctor.sh` 必须在安装前检测并明确报错。

### 4.2 打包流程

`deployment/native/build_native_bundle.sh`：

1. 读取 `deployment/docker/VERSION`，做版本格式校验（`MAJOR.MINOR.PATCH[-alpha.N|-beta.N|-rc.N]`）。
2. 校验渠道 ↔ 分支对应（alpha↔main / beta↔beta / preview↔rc / stable+hotfix↔release），`SKIP_GUARD=1` 可跳过。
3. 复制 `omni_desk_backend/`（排除 `.git` / `__pycache__` / `*.pyc` / `node_modules` / `.pytest_cache` / `media` / `staticfiles`）与 `omni_desk_frontend/`（同上 + 排除 `build/`）到 `app/`。
4. 生成 wheelhouse（`pip wheel`）；若已有则复用（可跳过，参数 `--skip-wheels`）。
5. 下载便携 Python / Node 到 `runtime/`（离线环境可用 `--runtime-dir <已下载目录>` 注入）。
6. 填充 npm cache（`npm ci` 在打包机执行，cache 随包分发）。
7. 生成 `BUILD-MANIFEST.json`（复用现有字段 + `channel` / `python_version` / `node_version` / `glibc_min`）与 `CHECKSUMS.sha256`。
8. 打包 tar.gz。

## 5. 配置管理

### 5.1 两份 env 文件

systemd 的 `EnvironmentFile` **不支持 `${}` 展开**，compose 支持。两者语义必须一致，但格式不同。

| 文件 | 使用方 | 格式 | 来源 |
|---|---|---|---|
| `shared/env/omnidesk.env` | systemd 三个 unit | 扁平 `KEY=value`，值已展开 | 由 `env/native.env.template` 渲染 |
| `compose/.env.production` | docker compose 中间件 | 保留 `${VAR}` 引用 | 由 `env/native.env.template` 渲染 |

**单一真源**：两份都由 `scripts/render_env.sh` 从同一份 `env/native.env.template` 生成 —— 该模板使用 `{{VAR}}` 占位符，渲染时展开为两份格式。`doctor.sh` 会比对两边的 `POSTGRES_PASSWORD` / `REDIS_PASSWORD` 是否一致，不一致则报错。

### 5.2 关键变量差异（原生 vs Docker）

| 变量 | Docker 链路 | 原生链路 |
|---|---|---|
| `DB_HOST` | `db` | `127.0.0.1` |
| `REDIS_HOST` | `redis` | `127.0.0.1` |
| `CELERY_BROKER_URL` | `redis://:${REDIS_PASSWORD}@redis:6379/0` | `redis://:${REDIS_PASSWORD}@127.0.0.1:6379/0` |
| `CACHE_REDIS_URL` | `redis://:${REDIS_PASSWORD}@redis:6379/1` | `redis://:${REDIS_PASSWORD}@127.0.0.1:6379/1` |
| `RAGFLOW_API_ENDPOINT` | `http://ragflow:80` | `http://127.0.0.1:<映射端口>` |
| `PAPERLESS_URL` | `http://paperless:8000` | 运维方自建的外部实例地址（不变） |
| `DJANGO_SETTINGS_MODULE` | entrypoint 导出 | 写进 `omnidesk.env` |
| `OMNIDESK_MEDIA_ROOT` | 不设置（默认 `BASE_DIR/media`） | `/opt/omnidesk/shared/media` |
| `COMPOSE_PROJECT_NAME` | `omnidesk-${CHANNEL}` | 保留（中间件 compose 仍需要） |
| `BACKEND_IMAGE_TAG` / `FRONTEND_IMAGE_TAG` | 需要 | 不需要（原生链路不用镜像） |

### 5.3 中间件端口映射

中间件 compose 用 `ports:` 把服务暴露到宿主机：

| 服务 | 容器内 | 宿主机 | 用途 |
|---|---|---|---|
| db | 5432 | 5432 | Django / pg_dump |
| redis | 6379 | 6379 | Celery broker + Django cache |
| ragflow | 80 | 9380 | `RAGFLOW_API_ENDPOINT` |
| ragflow-mysql | 3306 | 不暴露 | 内部 |
| paperless（可选外部服务） | — | 由运维方指定 | `PAPERLESS_URL` |

## 6. 进程管理（systemd）

### 6.1 三个 unit

```
omnidesk-backend.service   gunicorn omni_desk_backend.wsgi:application --bind 127.0.0.1:8000 --workers 3 --timeout 120
omnidesk-worker.service    celery -A omni_desk_backend worker -l info
omnidesk-beat.service      celery -A omni_desk_backend beat -l info --schedule=/opt/omnidesk/shared/runtime/celerybeat-schedule
```

要点：

- `WorkingDirectory=/opt/omnidesk/current/backend`（worker / beat 需要能 import `manage.py` 所在包）。
- `EnvironmentFile=/opt/omnidesk/shared/env/omnidesk.env`。
- `ExecStart` 用 `shared/venv/bin/...` 的绝对路径，不依赖 PATH。
- `User=omnidesk` / `Group=omnidesk`（安装时创建的系统用户，非 root）。
- `Restart=always` + `RestartSec=5`。
- `After=network-online.target docker.service`，`Requires=docker.service`（中间件依赖 Docker）。
- `UMask=0027`。
- beat 的 `--schedule` 文件放 `shared/runtime/`，避免版本目录被写脏。
- `KillSignal=SIGTERM` + `TimeoutStopSec=30`（让 gunicorn 优雅退出）。

**软链语义**：`WorkingDirectory` 在服务启动时解析一次。切换 `current` 后必须 `systemctl restart` 才生效 —— 升级脚本负责在切链后统一 restart。

### 6.2 nginx

宿主机 nginx 站点配置（`/etc/nginx/conf.d/omnidesk.conf`）由包内模板渲染：

```nginx
server {
    listen 80;
    server_name _;
    client_max_body_size 100m;

    root /opt/omnidesk/current/frontend/build;
    index index.html;

    location / {
        try_files $uri $uri/ /index.html;
    }

    location /api/    { proxy_pass http://127.0.0.1:8000; proxy_set_header Host $host; proxy_set_header X-Real-IP $remote_addr; proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for; proxy_set_header X-Forwarded-Proto $scheme; }
    location /admin/  { proxy_pass http://127.0.0.1:8000; ... 同上 }
    location /django-static/ { proxy_pass http://127.0.0.1:8000; ... 同上 }
    location /media/  { proxy_pass http://127.0.0.1:8000; ... 同上 }
}
```

与 `omni_desk_frontend/nginx.conf` 的差异：去掉 `http://backend:8000`，改为 `127.0.0.1:8000`；`root` 指向 `current/frontend/build` 而非容器内 `/usr/share/nginx/html`。

nginx 默认跟随软链（`disable_symlinks off`），所以切 `current` 后前端产物自动切换。

**HTTPS**：包内模板保留一个注释掉的 443 server 段（与现有 `nginx.conf` 风格一致），证书路径通过模板变量注入。

## 7. 部署 / 升级 / 回滚流程

### 7.1 首次安装 `scripts/install.sh`

1. `doctor.sh` 预检（见 §9）。
2. 创建系统用户 `omnidesk` 与目录骨架（`/opt/omnidesk/{versions,shared,bin,runtime}`）。
3. 解包离线包到 `versions/<ver>/`。
4. 安装共享运行时：
   - `shared/venv` ← `runtime/python/bin/python -m venv` + `pip install --no-index --find-links=runtime/wheelhouse -r backend/requirements-prod.txt`。
   - `shared/node_modules` ← `cd current/frontend && npm ci --offline --cache <pkg>/runtime/npm-cache`（或 `npm install --offline`）。
5. 渲染两份 env（`omnidesk.env` + `compose/.env.production`）。
6. 写 `shared/media` / `shared/static` 目录并授权。
7. 安装 systemd unit（`/etc/systemd/system/`）+ `systemctl daemon-reload` + `enable`。
8. 渲染并安装 nginx 站点配置 + `nginx -t` + `systemctl reload nginx`。
9. 启动中间件 compose（`docker compose -f compose/docker-compose.middleware.yml up -d`）。
10. `manage.py migrate` + `collectstatic`。
11. `systemctl start` 三个服务。
12. 跑冒烟测试。

### 7.2 升级 `scripts/deploy.sh`

复用 `upgrade.sh` 的 10 步骨架与 `upgrade_state.sh` 状态机：

| 步 | Docker 链路 | 原生链路 |
|---|---|---|
| 1 | 读当前版本 | `readlink current` |
| 1.5 | 写 INIT 状态 + 取锁 + SAFE_STOPPED 守卫 | 同（`upgrade_state.sh` 原样复制） |
| 2 | 主版本兼容性检查 | 同 |
| 2.5 | 渠道跳级校验 | 同 |
| 3 | `docker load` | 解包新版本到 `versions/<new>/`（不动 `current`） |
| 4 | `check_migrations` | 同（`current/backend/manage.py check_migrations`） |
| 5 | 人工确认 `yes` | 同 |
| 6 | `backup_db --verify` | 同（`shared/venv/bin/python manage.py backup_db --output-dir shared/backups`） |
| 7 | `compose down && up -d` | **切链 + 冻结旧版本目录**（顺序见下方）+ `systemctl restart` 三个服务 |
| 8 | `migrate` | 同 |
| 9 | 健康检查 | `systemctl is-active` + HTTP 探针 |
| 9.5 | 冒烟测试（gate） | 同（native 版 smoke） |
| 10 | 记录 upgrade.log | 同 |

**冻结旧目录**是原生链路的关键差异：Docker 链路切镜像 tag 时现场改动无处可去，原生链路通过保留旧目录让现场改动"可找回"。

**步骤 7 的执行顺序**（不可颠倒，否则 `current` 软链会短暂悬空）：

```bash
# 1) 原子替换软链：ln -sfn 到临时名，再 mv -T 覆盖（POSIX 原子）
ln -sfn "versions/${TARGET_VERSION}" "$OMNIDESK_ROOT/current.tmp"
mv -Tf "$OMNIDESK_ROOT/current.tmp" "$OMNIDESK_ROOT/current"

# 2) 冻结旧版本目录（软链已指向新目录，此时改名不影响 current）
mv "$OMNIDESK_ROOT/versions/${OLD_VERSION}" \
   "$OMNIDESK_ROOT/versions/${OLD_VERSION}-frozen-$(date -u +%Y%m%dT%H%M%SZ)"

# 3) 重启服务（WorkingDirectory 在启动时解析，必须重启才生效）
systemctl restart omnidesk-backend omnidesk-worker omnidesk-beat
```

回滚（§7.3）只做第 1 步与第 3 步，不冻结任何目录。

### 7.3 回滚 `scripts/rollback.sh`

1. 列出 `versions/` 下的候选版本。
2. 切 `current` 软链到目标版本。
3. `systemctl restart` 三个服务。
4. **不自动回滚数据库**（数据库迁移不可逆）。若新版本有破坏性迁移，提示管理员用 `manage.py restore_db <backup>`。
5. 跑冒烟测试。

与现有 `deployment/docker/rollback.sh` 的差异：Docker 链路回滚会同时回退镜像 tag 并可选恢复 DB；原生链路回滚只切软链（数据层交由管理员决策）。

### 7.4 现场改代码

| 改动 | 操作 | 耗时 |
|---|---|---|
| 后端 `.py` | `systemctl restart omnidesk-backend`（worker 也要重启：`systemctl restart omnidesk-worker`） | ~2s |
| 后端 `.py`（仅影响定时任务） | `systemctl restart omnidesk-worker omnidesk-beat` | ~2s |
| 前端 `.jsx` | `cd /opt/omnidesk/current/frontend && /opt/omnidesk/shared/node/bin/npm run build` | ~30s |
| 新增后端依赖 | `shared/venv/bin/pip install <pkg>`（离线环境需先补 wheel） | — |

`bin/dev.sh` 封装以上操作（`dev.sh restart backend` / `dev.sh rebuild frontend`）。

**重要约束**：现场改动写在 `current` 指向的版本目录里。下次升级时该目录被"冻结改名"，改动保留在 `versions/<old>-frozen-<ts>/` 里，但新版本不含这些改动 —— 需要人工合并。这是"可改源码"与"可升级"的固有张力，通过冻结归档让冲突可见而非静默丢失。

## 8. 冒烟测试改造

现有 `deployment/docker/smoke_tests.sh`（55KB）的阶段 1 与非 HTTP 阶段与 Docker 绑定，HTTP 探针可原样复用。

### 8.1 阶段 1：服务健康

| 服务 | Docker 链路 | 原生链路 |
|---|---|---|
| backend | `docker inspect --format Health.Status` | `systemctl is-active omnidesk-backend` |
| worker | `docker inspect` | `systemctl is-active omnidesk-worker` |
| beat | — | `systemctl is-active omnidesk-beat` |
| db | `docker inspect` | `pg_isready -h 127.0.0.1 -p 5432` |
| redis | `docker inspect` | `redis-cli -a $REDIS_PASSWORD ping` |
| ragflow / paperless | `docker inspect` | `docker inspect`（仍在 Docker） |
| frontend | `docker inspect` | `curl -fsS http://127.0.0.1:<port>/` |

### 8.2 阶段 2+：HTTP 探针（原样复用）

`/`、`/api/health/`、`/api/system/version/`、`/api/auth/guest-login/`、`/api/auth/login/`、`/api/system/migrations/` —— 探针路径与断言不变，仅 `BASE_URL` 指向宿主机 nginx（默认 `http://localhost`）。

### 8.3 非 HTTP 阶段

`compose exec backend python manage.py xxx` → `cd /opt/omnidesk/current/backend && /opt/omnidesk/shared/venv/bin/python manage.py xxx`。

### 8.4 实现方式

`deployment/native/scripts/smoke_native.sh` 独立实现，不改 `deployment/docker/smoke_tests.sh`。HTTP 探针逻辑通过 source 共享，或直接复制（native 文件独立、docker 文件不动）。

## 9. 环境预检 `scripts/doctor.sh`

安装前必须全部通过：

| 检查 | 失败后果 | 提示 |
|---|---|---|
| glibc ≥ 2.28 | Node 20 无法运行 | CentOS 7 等 glibc 2.17 的机器不受支持 |
| 可用磁盘 ≥ 6 GB | 解包 / venv / node_modules / build 不下 | `df -h` |
| `pg_dump --version` ≥ 14 | `backup_db` 失败 | `apt install postgresql-client-14` |
| `docker` 可用 + daemon 运行中 | 中间件起不来 | `systemctl start docker` |
| 80 / 5432 / 6379 端口空闲 | nginx / 中间件起不来 | 可改 `FRONTEND_HOST_PORT` |
| `systemctl` 可用 | 无法管理服务 | 非 systemd 主机不受支持 |
| 便携 Python 可执行 | venv 建不了 | 重新打包 |
| 便携 Node 可执行 + npm 版本匹配 cache | 前端装不上 | 重新打包 |
| `current` 软链有效且指向含 `backend/manage.py` 的目录 | 服务起不来 | 修复软链 |

## 10. 风险清单

| # | 风险 | 影响 | 缓解 |
|---|---|---|---|
| R1 | glibc 版本过低（CentOS 7 = 2.17） | Node 20 无法运行 | `doctor.sh` 启动即检测；文档明确只支持 Ubuntu 22.04 / Debian 12 等 glibc ≥ 2.28 的系统 |
| R2 | npm 离线缓存与 npm 版本不匹配 | `npm ci --offline` 失败 | 便携 Node 固定版本，打包机与目标机共用同一份 `runtime/node/` |
| R3 | `pg_dump` 版本 < PostgreSQL 服务端版本 | `manage.py backup_db` 直接失败 | `doctor.sh` 检测 `pg_dump --version` ≥ 14 |
| R4 | 磁盘空间不足（约需 3–4 GB） | 部署中途失败 | `doctor.sh` 预检 ≥ 6 GB |
| R5 | `current` 软链被删 / 指向失效 | 三个 systemd 服务全部起不来 | `doctor.sh` + `status.sh` 每次校验软链指向含 `backend/manage.py` |
| R6 | 宿主机 80 端口已被占用 | nginx 起不来 | `doctor.sh` 检测；支持 `FRONTEND_HOST_PORT` 改端口 |
| R7 | 两份 env 文件漂移 | 中间件与应用密码不一致，连不上 | 同一模板生成；`doctor.sh` 比对关键项 |
| R8 | SELinux / firewalld 拦截 nginx 反代 | 502 / 端口不通 | 文档给出 `setsebool -P httpd_can_network_connect 1` 与 `firewall-cmd` 放行 |
| R9 | 现场改源码后升级，改动被"冻结"但不自动合并 | 新版本不含现场改动 | 冻结归档目录保留改动并在升级输出中显式提示路径 |
| R10 | systemd `EnvironmentFile` 不支持 `${}` | 服务起不来 | native 链路使用独立的扁平 env 文件 |
| R11 | 软链切换后 systemd 未 restart，运行的是旧代码 | 版本与实际运行不一致 | `deploy.sh` / `rollback.sh` 强制 restart；`status.sh` 比对软链目标与实际进程 cwd |
| R12 | celery beat 的 schedule 文件写在版本目录 | 版本目录被写脏，升级冲突 | `--schedule` 指向 `shared/runtime/` |
| R13 | 两套链路同时指向同一数据库 | 数据互相干扰 | native 链路使用独立的 `COMPOSE_PROJECT_NAME` 与独立卷名，与 docker 链路隔离 |

## 11. 需要修改的既有文件

| 文件 | 改动 | 影响面 |
|---|---|---|
| `omni_desk_backend/omni_desk_backend/settings/base.py` | `MEDIA_ROOT` 支持 `OMNIDESK_MEDIA_ROOT` 环境变量覆盖 | 默认值不变 → Docker 链路零影响 |
| `omni_desk_backend/omni_desk_backend/settings/production.py` | 同上（保持与 base 一致） | 同上 |

其余既有文件**不修改**。新增文件全部位于 `deployment/native/`。

## 12. 实施步骤（里程碑）

| 里程碑 | 内容 | 验收 |
|---|---|---|
| M1 | `deployment/native/` 骨架 + settings 的 `MEDIA_ROOT` 覆盖 + systemd units + nginx 模板 + env 模板 | 文件齐全；`pytest` 全绿（settings 改动不破坏现有测试） |
| M2 | `scripts/doctor.sh` + `scripts/render_env.sh` | doctor 在缺依赖时给出明确报错；env 两份内容一致 |
| M3 | `scripts/install.sh` + `scripts/deploy.sh` + `scripts/rollback.sh` + `scripts/status.sh` + `scripts/backup.sh` | 幂等；失败可回滚 |
| M4 | `build_native_bundle.sh` 打包脚本 | 产出结构符合 §4；manifest + checksums 生成正确 |
| M5 | `scripts/smoke_native.sh` 冒烟测试 | 阶段 1 与 HTTP 探针全绿 |
| M6 | `bin/dev.sh` 现场改码辅助 + 文档（`deployment/native/README.md` + `docs/technical/` 章节） | 按 README 可从零部署成功 |

## 13. 验收方式

1. **打包**：在开发机执行 `build_native_bundle.sh`，产出 tar.gz，解压后结构与 §4 一致。
2. **安装**：在干净的 Ubuntu 22.04 上执行 `install.sh`，`status.sh` 全绿，冒烟测试通过。
3. **改源码**：在 `/opt/omnidesk/current/backend/` 改一处 `.py`（例如把某个返回值改成可见的标记），`systemctl restart omnidesk-backend` 后 HTTP 行为改变 → **证明源码可现场改**。
4. **改前端**：改一处 `.jsx`，`npm run build` 后浏览器看到新内容。
5. **升级**：打一个新版本包，`deploy.sh` 升级成功，版本目录多出一个、旧目录被冻结。
6. **回滚**：`rollback.sh` 切回旧版本，HTTP 行为回到旧版。
7. **Docker 链路不回归**：`deployment/docker/` 下所有文件 `git diff` 为空；现有 Docker 部署冒烟测试仍绿。
