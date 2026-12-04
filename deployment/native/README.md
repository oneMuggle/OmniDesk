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
