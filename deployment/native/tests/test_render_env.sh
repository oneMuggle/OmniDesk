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
