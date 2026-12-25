#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""汇美维修远程工具 - 构建期定制脚本（仅用于 GitHub Actions 云端构建）。"""

from pathlib import Path
import base64
import hashlib
import os
import re
import secrets
import shutil
import sys

if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
if hasattr(sys.stderr, "reconfigure"):
    sys.stderr.reconfigure(encoding="utf-8", errors="replace")

APP_NAME = "汇美维修远程工具"
ASSETS = Path("custom/assets")

REQUIRED_ASSETS = [
    "app.ico",
    "logo.png",
    "hymn.png",
    "app-16x16.png",
    "app-24x24.png",
    "app-32x32.png",
    "app-48x48.png",
    "app-64x64.png",
    "app-128x128.png",
    "app-256x256.png",
]

CUSTOM_OVERRIDE_RS = r'''use hbb_common::config;

pub const APP_DISPLAY_NAME: &str = "__APP_NAME__";
pub const REMOTE_CONTROL_DISABLED_MSG: &str =
    "本客户端仅支持被远程控制，不能主动控制其他设备";

const RENDEZVOUS_SERVER: &str = env!("CUSTOM_RENDEZVOUS_SERVER");
const RELAY_SERVER: &str = env!("CUSTOM_RELAY_SERVER");
const PUBLIC_KEY: &str = env!("CUSTOM_RS_PUB_KEY");
const PRESET_PASSWORD_STORAGE: &str = "__PRESET_HASH__";
const PRESET_PASSWORD_SALT: &str = "__PRESET_SALT__";

pub fn apply() {
    use std::sync::Once;
    static ONCE: Once = Once::new();

    ONCE.call_once(|| {
        *config::APP_NAME.write().unwrap() = APP_DISPLAY_NAME.to_owned();

        let mut hard = config::HARD_SETTINGS.write().unwrap();
        let mut overwrite = config::OVERWRITE_SETTINGS.write().unwrap();

        let locked: [(&str, &str); 17] = [
            ("custom-rendezvous-server", RENDEZVOUS_SERVER),
            ("relay-server", RELAY_SERVER),
            ("key", PUBLIC_KEY),
            ("api-server", ""),
            ("disable-change-permanent-password", "Y"),
            ("disable-change-id", "Y"),
            ("disable-unlock-pin", "Y"),
            ("disable-settings", "Y"),
            ("allow-command-line-settings-when-settings-disabled", "N"),
            ("allow-deep-link-password", "N"),
            ("allow-deep-link-server-settings", "N"),
            ("allow-remote-config-modification", "N"),
            ("enable-check-update", "N"),
            ("allow-auto-update", "N"),
            ("verification-method", "use-both-passwords"),
            ("approve-mode", "password"),
            ("conn-type", "incoming"),
        ];

        for (key, value) in locked {
            hard.insert(key.to_owned(), value.to_owned());
            overwrite.insert(key.to_owned(), value.to_owned());
        }

        hard.insert("password".to_owned(), PRESET_PASSWORD_STORAGE.to_owned());
        hard.insert("salt".to_owned(), PRESET_PASSWORD_SALT.to_owned());
    });
}

pub fn is_blocked_cli_command(arg: &str) -> bool {
    matches!(
        arg,
        "--connect"
            | "--play"
            | "--file-transfer"
            | "--view-camera"
            | "--port-forward"
            | "--terminal"
            | "--terminal-admin"
            | "--rdp"
            | "--cm"
            | "--whiteboard"
            | "--password"
            | "--set-id"
            | "--set-unlock-pin"
            | "--option"
            | "--config"
            | "--import-config"
            | "--assign"
            | "--deploy"
            | "--update"
            | "--install-idd"
            | "--install-remote-printer"
    )
}
'''


def fail(message: str) -> None:
    print("apply_custom.py: " + message, file=sys.stderr)
    sys.exit(1)


def read_text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except OSError as exc:
        fail(f"无法读取 {path}: {exc}")


def write_text(path: Path, text: str) -> None:
    path.write_text(text, encoding="utf-8")


def replace_once(path: Path, old: str, new: str) -> None:
    text = read_text(path)
    count = text.count(old)
    if count != 1:
        fail(f"{path} 中匹配到 {count} 处，预期 1 处")
    write_text(path, text.replace(old, new, 1))


def require_env(name: str) -> str:
    value = os.environ.get(name)
    if value is None or value.strip() == "":
        fail("缺少构建环境变量 " + name)
    value = value.strip()
    if "\r" in value or "\n" in value or '"' in value or "\\" in value:
        fail("构建环境变量格式不允许: " + name)
    return value


def copy_file(src: Path, dst: Path) -> None:
    if not src.is_file():
        fail(f"缺少素材文件: {src}")
    dst.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(src, dst)


def replace_rc_value(text: str, key: str, value: str) -> str:
    pattern = re.compile(r'(VALUE\s+"' + re.escape(key) + r'",\s*")[^"]*(")')
    result, count = pattern.subn(lambda m: m.group(1) + value + m.group(2), text)
    if count != 1:
        fail(f"Runner.rc 中 {key} 匹配到 {count} 处，预期 1 处")
    return result


def main() -> None:
    if not Path("src/lib.rs").is_file() or not Path("flutter").is_dir():
        fail("必须从 rustdesk 仓库根目录运行")

    missing = [name for name in REQUIRED_ASSETS if not (ASSETS / name).is_file()]
    if missing:
        fail("custom/assets 缺少文件: " + ", ".join(missing))

    # 只校验，不打印任何值
    require_env("CUSTOM_RENDEZVOUS_SERVER")
    require_env("CUSTOM_RELAY_SERVER")
    require_env("CUSTOM_RS_PUB_KEY")

    fixed_password = os.environ.get("CUSTOM_FIXED_PASSWORD", "")
    if fixed_password == "":
        fail("缺少构建环境变量 CUSTOM_FIXED_PASSWORD")

    salt = secrets.token_hex(16)
    h1 = hashlib.sha256((fixed_password + salt).encode("utf-8")).digest()
    preset_hash = "00" + base64.b64encode(h1).decode("ascii")

    # 1) 应用名默认值
    replace_once(
        Path("libs/hbb_common/src/config.rs"),
        'pub static ref APP_NAME: RwLock<String> = RwLock::new("RustDesk".to_owned());',
        'pub static ref APP_NAME: RwLock<String> = RwLock::new("汇美维修远程工具".to_owned());',
    )

    # 2) 编译期固化默认服务器与公钥，杜绝回退官方服务器
    replace_once(
        Path("libs/hbb_common/src/config.rs"),
        'pub const RENDEZVOUS_SERVERS: &[&str] = &["rs-ny.rustdesk.com"];',
        'pub const RENDEZVOUS_SERVERS: &[&str] = &[env!("CUSTOM_RENDEZVOUS_SERVER")];',
    )
    replace_once(
        Path("libs/hbb_common/src/config.rs"),
        'pub const RS_PUB_KEY: &str = "OeVuKk5nlHiXp+APNn0Y3pC1Iwpwn44JGqrQCsWqmBw=";',
        'pub const RS_PUB_KEY: &str = env!("CUSTOM_RS_PUB_KEY");',
    )

    # 3) 生成定制模块
    rust_source = (
        CUSTOM_OVERRIDE_RS
        .replace("__APP_NAME__", APP_NAME)
        .replace("__PRESET_HASH__", preset_hash)
        .replace("__PRESET_SALT__", salt)
    )
    write_text(Path("src/custom_override.rs"), rust_source)

    lib_rs = Path("src/lib.rs")
    lib_text = read_text(lib_rs)
    if "pub mod custom_override;" not in lib_text:
        write_text(lib_rs, lib_text.rstrip() + "\n\npub mod custom_override;\n")

    # 4) Flutter 初始化最前面应用定制配置
    replace_once(
        Path("src/flutter_ffi.rs"),
        "fn initialize(app_dir: &str, custom_client_config: &str) {",
        "fn initialize(app_dir: &str, custom_client_config: &str) {\n    crate::custom_override::apply();",
    )

    # 5) 核心入口最前面应用定制配置
    replace_once(
        Path("src/core_main.rs"),
        "pub fn core_main() -> Option<CoreMainAction> {",
        "pub fn core_main() -> Option<CoreMainAction> {\n    crate::custom_override::apply();",
    )

    # 6) 拦截 Flutter 新连接入口
    replace_once(
        Path("src/core_main.rs"),
        """    #[cfg(feature = "flutter")]
    if _is_flutter_invoke_new_connection {
        return core_main_invoke_new_connection(std::env::args()).map(CoreMainAction::StartUi);
    }""",
        """    #[cfg(feature = "flutter")]
    if _is_flutter_invoke_new_connection {
        println!("{}", crate::custom_override::REMOTE_CONTROL_DISABLED_MSG);
        return None;
    }""",
    )

    # 7) 拦截命令行管理/主动连接命令
    replace_once(
        Path("src/core_main.rs"),
        "    hbb_common::init_log(false, &log_name);",
        """    hbb_common::init_log(false, &log_name);

    if let Some(first) = args.first() {
        if crate::custom_override::is_blocked_cli_command(first) {
            println!("{}", crate::custom_override::REMOTE_CONTROL_DISABLED_MSG);
            return None;
        }
    }""",
    )

    # 8) 拦截 Flutter FFI 创建新会话
    replace_once(
        Path("src/flutter_ffi.rs"),
        """pub fn session_add_existed_sync(
    id: String,
    session_id: SessionID,
    displays: Vec<i32>,
    is_view_camera: bool,
) -> SyncReturn<String> {""",
        """pub fn session_add_existed_sync(
    id: String,
    session_id: SessionID,
    displays: Vec<i32>,
    is_view_camera: bool,
) -> SyncReturn<String> {
    return SyncReturn(crate::custom_override::REMOTE_CONTROL_DISABLED_MSG.to_owned());""",
    )
    replace_once(
        Path("src/flutter_ffi.rs"),
        "    let add_res = session_add(",
        """    return SyncReturn(crate::custom_override::REMOTE_CONTROL_DISABLED_MSG.to_owned());
    let add_res = session_add(""",
    )

    # 9) 替换品牌图标与 Logo
    asset_dir = Path("flutter/assets")
    if not asset_dir.is_dir():
        fail("未找到 flutter/assets 目录")

    copy_file(ASSETS / "app.ico", Path("res/icon.ico"))
    copy_file(ASSETS / "app.ico", Path("flutter/windows/runner/resources/app_icon.ico"))

    copy_file(ASSETS / "logo.png", asset_dir / "logo.png")
    copy_file(ASSETS / "logo.png", asset_dir / "logo_light.png")
    copy_file(ASSETS / "logo.png", asset_dir / "logo_dark.png")
    copy_file(ASSETS / "app.ico", asset_dir / "icon.ico")
    copy_file(ASSETS / "app-256x256.png", asset_dir / "icon.png")
    copy_file(ASSETS / "hymn.png", asset_dir / "hymn.png")

    for name in REQUIRED_ASSETS:
        copy_file(ASSETS / name, asset_dir / name)

    # 10) Windows 可执行文件属性
    rc_path = Path("flutter/windows/runner/Runner.rc")
    rc_text = read_text(rc_path)
    rc_text = replace_rc_value(rc_text, "CompanyName", "汇美")
    rc_text = replace_rc_value(rc_text, "FileDescription", APP_NAME)
    rc_text = replace_rc_value(rc_text, "InternalName", "hymnRustdesk")
    rc_text = replace_rc_value(rc_text, "OriginalFilename", "hymnRustdesk.exe")
    rc_text = replace_rc_value(rc_text, "ProductName", APP_NAME)
    write_text(rc_path, rc_text)

    print("apply_custom.py: 定制补丁已应用（未输出任何密钥或密码）")


if __name__ == "__main__":
    main()
