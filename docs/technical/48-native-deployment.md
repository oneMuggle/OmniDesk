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
