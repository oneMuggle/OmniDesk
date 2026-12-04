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
