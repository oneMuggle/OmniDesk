"""验证 OMNIDESK_MEDIA_ROOT 环境变量可覆盖 MEDIA_ROOT。

原生部署把各版本源码放在 /opt/omnidesk/versions/<ver>/backend/,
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
