#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""汇美维修远程工具 - Sciter x86 构建期定制脚本（仅用于 GitHub Actions 云端构建）。"""

from pathlib import Path
import base64
import hashlib
import os
import re
import secrets
import shutil
import struct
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
    print("apply_custom_sciter.py: " + message, file=sys.stderr)
    sys.exit(1)


def read_text(path: Path) -> str:
    try:
        return path.read_text(encoding="utf-8")
    except OSError as exc:
        fail(f"无法读取 {path}: {exc}")


def write_text(path: Path, text: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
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


def replace_winres_metadata() -> None:
    """尽量同步 Windows 可执行文件属性；不同小版本 build.rs 写法不同，匹配不到不报错。"""
    metadata = [
        ("CompanyName", "汇美"),
        ("FileDescription", APP_NAME),
        ("InternalName", "hymnRustdesk"),
        ("OriginalFilename", "hymnRustdesk.exe"),
        ("ProductName", APP_NAME),
    ]

    for path in (Path("build.rs"), Path("src/build.rs")):
        if not path.is_file():
            continue

        text = read_text(path)
        original = text

        for key, value in metadata:
            pattern = re.compile(
                r'((?:\.set|set)\s*\(\s*"'
                + re.escape(key)
                + r'"\s*,\s*")[^"]*(")'
            )
            text = pattern.sub(
                lambda m: m.group(1) + value + m.group(2),
                text,
            )

        if text != original:
            write_text(path, text)


def replace_sciter_titles() -> None:
    ui_dir = Path("src/ui")
    if not ui_dir.is_dir():
        return

    for pattern in ("*.html", "*.htm"):
        for path in ui_dir.rglob(pattern):
            text = read_text(path)
            new_text = re.sub(
                r"(<title>\s*)RustDesk(\s*</title>)",
                lambda m: m.group(1) + APP_NAME + m.group(2),
                text,
            )
            if new_text != text:
                write_text(path, new_text)


def replace_sciter_assets() -> None:
    res_dir = Path("res")
    ui_dir = Path("src/ui")

    if not res_dir.is_dir():
        print("apply_custom_sciter.py: 警告: 找不到 res，跳过图标/Logo 替换", file=sys.stderr)
        return

    icon = ASSETS / "app.ico"
    logo_png = ASSETS / "logo.png"

    # 1) Windows 图标
    copy_file(icon, res_dir / "icon.ico")

    bases = [res_dir]
    if ui_dir.is_dir():
        bases.append(ui_dir)
    else:
        print("apply_custom_sciter.py: 警告: 找不到 src/ui，跳过 UI 资源替换", file=sys.stderr)

    for base in bases:
        for path in base.rglob("*.ico"):
            if path.name.lower() in ("icon.ico", "app.ico", "favicon.ico"):
                copy_file(icon, path)

    # 2) PNG Logo
    png_targets = {
        res_dir / "logo.png",
        res_dir / "logo_light.png",
        res_dir / "logo_dark.png",
    }
    for base in bases:
        for path in base.rglob("logo*.png"):
            png_targets.add(path)

    for dst in sorted(png_targets):
        copy_file(logo_png, dst)

    # 3) SVG Logo：只替换已存在的 logo*.svg，不碰 scalable.svg
    svg_targets = set()
    for base in bases:
        for path in base.rglob("logo*.svg"):
            svg_targets.add(path)

    if svg_targets:
        png = logo_png.read_bytes()
        width, height = struct.unpack(">II", png[16:24])
        b64 = base64.b64encode(png).decode("ascii")
        logo_svg = (
            f'<svg xmlns="http://www.w3.org/2000/svg" '
            f'width="{width}" height="{height}" viewBox="0 0 {width} {height}">'
            f'<image width="{width}" height="{height}" '
            f'href="data:image/png;base64,{b64}"/></svg>'
        )
        for dst in sorted(svg_targets):
            write_text(dst, logo_svg)
    else:
        print("apply_custom_sciter.py: 提示: 没有找到 logo*.svg，跳过 SVG 替换", file=sys.stderr)


def main() -> None:
    if not Path("src/lib.rs").is_file():
        fail("必须从 rustdesk 仓库根目录运行")

    if not Path("res").is_dir():
        print("apply_custom_sciter.py: 警告: 找不到 res，资源替换将跳过", file=sys.stderr)
    if not Path("src/ui").is_dir():
        print("apply_custom_sciter.py: 警告: 找不到 src/ui，UI 资源替换将跳过", file=sys.stderr)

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

    # 4) 核心入口最前面应用定制配置
    replace_once(
        Path("src/core_main.rs"),
        "pub fn core_main() -> Option<CoreMainAction> {",
        "pub fn core_main() -> Option<CoreMainAction> {\n    crate::custom_override::apply();",
    )

    # 5) 拦截命令行主动控制/管理命令（注意：不拦截 --cm）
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

    # 6) Sciter 品牌资源
    replace_sciter_assets()
    replace_sciter_titles()
    replace_winres_metadata()

    print("apply_custom_sciter.py: Sciter 定制补丁已应用（未输出任何密钥或密码）")


if __name__ == "__main__":
    main()
