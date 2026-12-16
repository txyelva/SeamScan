#!/usr/bin/env python3
"""Read-only checks for iOS and macOS release artifacts on a Mac with Xcode."""
import argparse
import datetime
import json
from pathlib import Path
import plistlib
import re
import stat
import struct
import subprocess
import sys
import tempfile
import zlib

ROOT = Path(__file__).resolve().parents[1]
ICON_SET = ROOT / "App/Resources/Assets.xcassets/AppIcon.appiconset"
GROUPS = "com.apple.security.application-groups"
VERSION_KEYS = ("CFBundleShortVersionString", "CFBundleVersion")
PERMISSION_KEYS = ("NSCameraUsageDescription", "NSPhotoLibraryUsageDescription",
                   "NSPhotoLibraryAddUsageDescription")
TEST_HOOK = re.compile(
    rb"XCTest|XCTRunner|AcceptanceFixture|SimAcceptanceUITests|"
    rb"resetLibraryForTesting|(?:--|SCANSEW_)(?:uitest|ui-test|test-reset|reset-for-testing|reset-library)",
    re.IGNORECASE,
)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def run(*args):
    return subprocess.run(args, check=True, capture_output=True).stdout


def plist(path):
    return plistlib.loads(path.read_bytes())


def check_icon(app, info):
    catalog = json.loads((ICON_SET / "Contents.json").read_text())["images"]
    sources = [entry["filename"] for entry in catalog
               if entry.get("size") == "1024x1024" and entry.get("platform") == "ios"
               and entry.get("idiom") == "universal" and not entry.get("appearances")]
    require(len(sources) == 1, "AppIcon 需要一张默认的 1024×1024 iOS 图标")
    png = (ICON_SET / sources[0]).read_bytes()
    require(len(png) >= 33 and png[:16] == b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR"
            and struct.unpack(">IIBB", png[16:26]) == (1024, 1024, 8, 2),
            "AppIcon 源文件须为 1024×1024 的 8 位 RGB PNG")
    offset = 8
    while offset + 12 <= len(png):
        size, kind = struct.unpack_from(">I4s", png, offset)
        offset += 12 + size
        require(kind != b"tRNS", "AppIcon 源文件包含透明色")
        if kind == b"IEND":
            break
    require(offset == len(png) and kind == b"IEND", "AppIcon PNG 数据不完整")

    primary = info["CFBundleIcons"]["CFBundlePrimaryIcon"]
    require(primary["CFBundleIconName"] == "AppIcon", "CFBundleIcons 未引用 AppIcon")
    names = primary["CFBundleIconFiles"]
    require(names and all(list(app.glob(f"{name}@*.png")) or (app / f"{name}.png").is_file()
                          for name in names), "CFBundleIcons 引用的系统兼容图标缺失")
    asset_car = str(app / "Assets.car")
    run("xcrun", "assetutil", "--validate-file", asset_car)
    renditions = json.loads(run("xcrun", "assetutil", "--info", asset_car))
    icons = [item for item in renditions if item.get("AssetType") == "Icon Image"
             and item.get("Name") == "AppIcon"
             and (item.get("PixelWidth"), item.get("PixelHeight")) == (1024, 1024)]
    require(icons and all(item.get("Opaque") is True and item.get("BitsPerComponent") == 8
                          and item.get("ColorModel") == "RGB" for item in icons),
            "Assets.car 缺少不透明的 1024×1024、8 位 RGB AppIcon")
    print("通过 AppIcon 源文件、Assets.car 与 CFBundleIcons")


def check_localization(bundle, info, names, is_app):
    keys = PERMISSION_KEYS if is_app else ()
    require(info.get("CFBundleDisplayName") == names[0], f"{bundle.name} 缺少中文显示名回退")
    for locale, name in zip(("zh-Hans", "en"), names):
        data = plistlib.loads(run("/usr/bin/plutil", "-convert", "xml1", "-o", "-",
                                  str(bundle / f"{locale}.lproj/InfoPlist.strings")))
        require(data.get("CFBundleDisplayName") == name
                and all(isinstance(data.get(key), str) and data[key].strip() for key in keys),
                f"{bundle.name} 的 {locale} 显示名或权限文案缺失")
    require(all(info.get(key) for key in keys), f"{bundle.name} 的默认权限文案缺失")


def check_privacy(bundle, binary, is_app, macos=False):
    data = plist(bundle / "PrivacyInfo.xcprivacy")
    require(data.get("NSPrivacyTracking") is False and data.get("NSPrivacyCollectedDataTypes") == []
            and data.get("NSPrivacyTrackingDomains", []) == [],
            f"{bundle.name} 隐私清单的追踪或收集字段不符")
    # Known uses from the shipping source audit. Static Swift packages can also retain
    # SharedKit's file-timestamp keys in an extension, depending on linker settings.
    imports = run("xcrun", "nm", "-u", str(binary)).decode(errors="replace")
    expected = {"UserDefaults": ["CA92.1"]} if is_app else {}
    if is_app or re.search(r"_NSURL(?:Creation|ContentModification)DateKey\b", imports):
        expected["FileTimestamp"] = ["C617.1"]
    if macos:
        expected["FileTimestamp"].append("3B52.1")
    rows = data["NSPrivacyAccessedAPITypes"]
    actual = {entry["NSPrivacyAccessedAPIType"]: entry["NSPrivacyAccessedAPITypeReasons"]
              for entry in rows}
    expected = {f"NSPrivacyAccessedAPICategory{api}": reasons for api, reasons in expected.items()}
    require(len(rows) == len(actual) and actual == expected,
            f"{bundle.name} 隐私原因不符，预期 {expected}，实际 {actual}")
    print(f"通过 {bundle.name} 隐私清单（{', '.join(expected) or '无受限 API'}）")


def check_signing(bundle, identifier, group):
    signed = plistlib.loads(run("/usr/bin/codesign", "-d", "--xml", "--entitlements", "-", str(bundle)))
    profile = plistlib.loads(run("/usr/bin/security", "cms", "-D", "-i",
                                 str(bundle / "embedded.mobileprovision")))
    allowed = profile["Entitlements"]
    team = signed["com.apple.developer.team-identifier"]
    require(re.fullmatch(r"[A-Z0-9]{10}", team), f"{bundle.name} 的签名团队 ID 无效")
    requirement = f'=anchor apple generic and certificate leaf[subject.OU] = "{team}"'
    run("/usr/bin/codesign", "--verify", "--strict", "-R", requirement, str(bundle))
    app_id = signed["application-identifier"]
    require(team in profile["TeamIdentifier"]
            and allowed.get("com.apple.developer.team-identifier") == team,
            f"{bundle.name} 签名团队与描述文件不符")
    require(app_id == allowed.get("application-identifier")
            and any(app_id == f"{prefix}.{identifier}" for prefix in profile["ApplicationIdentifierPrefix"]),
            f"{bundle.name} 缺少匹配的显式 App ID")
    require(signed.get(GROUPS) == [group] and group in allowed.get(GROUPS, []),
            f"{bundle.name} 的 App Group 签名授权不符")
    require(profile["ExpirationDate"] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None)
            and "iOS" in profile["Platform"], f"{bundle.name} 描述文件已过期或平台错误")
    require(signed.get("get-task-allow", False) == allowed.get("get-task-allow", False),
            f"{bundle.name} 签名与描述文件的调试授权不符")
    print(f"通过 {bundle.name} 签名与描述文件")
    return team


def check_product(path, expected_id, allow_unsigned):
    archive = path if path.suffix == ".xcarchive" else None
    if archive:
        apps = list((archive / "Products/Applications").glob("*.app"))
        require(len(apps) == 1, "归档应包含恰好一个主 App")
        path = apps[0]
    require(path.is_dir() and path.suffix == ".app", "请指定 Release .app 或 .xcarchive")
    info = plist(path / "Info.plist")
    identifier = info["CFBundleIdentifier"]
    require(re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", identifier)
            and identifier == expected_id, f"主 App Bundle ID 不符：预期 {expected_id}，实际 {identifier}")
    version, build = (info[key] for key in VERSION_KEYS)
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
            and re.fullmatch(r"[1-9][0-9]*(?:\.[0-9]+){0,2}", build), "版本号或构建号格式无效")
    platform = info["CFBundleSupportedPlatforms"]
    require(platform in (["iPhoneOS"], ["iPhoneSimulator"])
            and (not archive or platform == ["iPhoneOS"]), "产物不是 iOS 主 App 或设备归档")
    if archive:
        properties = plist(archive / "Info.plist")["ApplicationProperties"]
        require(properties["CFBundleIdentifier"] == identifier
                and [properties[key] for key in VERSION_KEYS] == [version, build]
                and properties.get("ApplicationPath") == f"Applications/{path.name}",
                "归档元数据与主 App 不一致")
    schemes = {scheme for entry in info["CFBundleURLTypes"] for scheme in entry["CFBundleURLSchemes"]}
    require(schemes == {"seamscan"} and info["SSBroadcastExtensionBundleID"] == identifier + ".broadcast",
            "主 App URL Scheme 或直播扩展 Bundle ID 不符")
    check_icon(path, info)

    extensions = {
        "BroadcastExtension.appex": (".broadcast", ("天衣无缝", "SeamScan"), "com.apple.broadcast-services-upload"),
        "ShareExtension.appex": (".share", ("拼长图", "Stitch"), "com.apple.share-services"),
    }
    require({item.name for item in (path / "PlugIns").iterdir()} == extensions.keys(),
            "主 App 应仅内嵌直播和分享扩展")
    products = [(path, "", ("天衣无缝", "SeamScan"), None)]
    products += [(path / "PlugIns" / name, *config) for name, config in extensions.items()]
    group = f"group.{identifier}"
    # Simulator builds never use device profiles. The explicit local-only mode also
    # accepts an unsigned device archive, while still checking any profiles present.
    device = platform == ["iPhoneOS"]
    profile_present = [(bundle / "embedded.mobileprovision").is_file() for bundle, *_ in products]
    verify_profile = device and (not allow_unsigned or any(profile_present))
    if verify_profile:
        require(all(profile_present), "设备产物缺少一个或多个描述文件")
    teams = set()
    for bundle, suffix, names, extension_point in products:
        metadata = plist(bundle / "Info.plist")
        require(metadata.get("UIDeviceFamily") == [1], f"{bundle.name} 的设备族须为 iPhone（UIDeviceFamily = [1]）")
        require(metadata["CFBundleIdentifier"] == identifier + suffix
                and metadata["SSAppGroupIdentifier"] == group
                and metadata["CFBundleSupportedPlatforms"] == platform
                and [metadata[key] for key in VERSION_KEYS] == [version, build],
                f"{bundle.name} 的 Bundle ID、App Group、平台或版本不一致")
        require(metadata.get("ITSAppUsesNonExemptEncryption") is False,
                f"{bundle.name} 缺少加密出口合规声明")
        if extension_point:
            require(metadata["NSExtension"]["NSExtensionPointIdentifier"] == extension_point,
                    f"{bundle.name} 扩展类型不符")
        check_localization(bundle, metadata, names, is_app=not suffix)
        binary = bundle / metadata["CFBundleExecutable"]
        require(binary.is_file() and not list(bundle.glob("*.debug.dylib"))
                and not (bundle / "__preview.dylib").exists(), f"{bundle.name} 缺少 Release 可执行文件")
        linked = run("xcrun", "otool", "-L", str(binary))
        require(not TEST_HOOK.search(linked) and not TEST_HOOK.search(binary.read_bytes()),
                f"{bundle.name} 含测试依赖、启动参数或测试重置钩子")
        check_privacy(bundle, binary, is_app=not suffix)
        if verify_profile:
            teams.add(check_signing(bundle, identifier + suffix, group))
    require(len(teams) <= 1, "三个目标使用了不同签名团队")
    if not verify_profile:
        print("跳过设备签名与描述文件检查（模拟器或显式未签名预检）")
    print(f"预检通过 {identifier} {version} ({build}) · {group}")


def check_mac_signing(app, identifier, distribution):
    run("codesign", "--verify", "--deep", "--strict", str(app))
    signed = plistlib.loads(run("codesign", "-d", "--xml", "--entitlements", "-", str(app)))
    profile = plistlib.loads(run("security", "cms", "-D", "-i",
                                 str(app / "Contents/embedded.provisionprofile")))
    allowed = profile["Entitlements"]
    team = signed["com.apple.developer.team-identifier"]
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "Mac 签名团队 ID 无效")
    requirement = f'=anchor apple generic and certificate leaf[subject.OU] = "{team}"'
    run("codesign", "--verify", "--strict", "-R", requirement, str(app))
    app_id = signed["com.apple.application-identifier"]
    require(team in profile["TeamIdentifier"]
            and allowed.get("com.apple.developer.team-identifier") == team
            and app_id == allowed.get("com.apple.application-identifier")
            and any(app_id == f"{prefix}.{identifier}" for prefix in profile["ApplicationIdentifierPrefix"])
            and "OSX" in profile["Platform"]
            and profile["ExpirationDate"] > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
            "Mac 描述文件的平台、有效期、团队或 App ID 不符")
    require(signed.get("com.apple.security.app-sandbox") is True, "Mac App 缺少沙盒授权")
    authorized_groups = {app_id, app_id.removesuffix(identifier) + "*"}
    require(signed.get("keychain-access-groups") == [app_id]
            and authorized_groups.intersection(allowed.get("keychain-access-groups", [])),
            "Mac 数据保护钥匙串访问组与描述文件不符")
    if distribution:
        require(not profile.get("ProvisionedDevices") and not profile.get("ProvisionsAllDevices")
                and not signed.get("com.apple.security.get-task-allow")
                and not allowed.get("com.apple.security.get-task-allow"),
                "导出的 Mac 商店包带有开发授权")
        details = subprocess.run(["codesign", "-dvv", str(app)], check=True, capture_output=True).stderr
        require(re.search(rb"^Authority=(Apple Distribution|3rd Party Mac Developer Application):",
                          details, re.MULTILINE), "Mac App 缺少商店分发签名")


def check_mac_permissions(app):
    # ASC 90255: the installer runs as root, but users must be able to read
    # the entire signed bundle. os.access would check the builder's identity.
    for path in (app, *app.rglob("*")):
        mode = path.lstat().st_mode
        if stat.S_ISLNK(mode):
            continue
        required = stat.S_IROTH
        if stat.S_ISDIR(mode):
            required |= stat.S_IXOTH
        require(mode & required == required,
                f"ASC 90255：普通用户无法读取 {path.relative_to(app.parent)} "
                f"（{stat.filemode(mode)}）。请用 umask 022 重新归档和导出。")


def check_mac_app(app, expected_id, allow_unsigned, archive=None, distribution=False):
    check_mac_permissions(app)
    contents = app / "Contents"
    resources = contents / "Resources"
    info = plist(contents / "Info.plist")
    identifier = info["CFBundleIdentifier"]
    version, build = (info[key] for key in VERSION_KEYS)
    require(identifier == expected_id and info["CFBundleSupportedPlatforms"] == ["MacOSX"],
            "Mac 平台或 Bundle ID 不符")
    require(re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", version)
            and re.fullmatch(r"[1-9][0-9]*(?:\.[0-9]+){0,2}", build), "Mac 版本号或构建号格式无效")
    if archive:
        metadata = plist(archive / "Info.plist")["ApplicationProperties"]
        require(metadata["CFBundleIdentifier"] == identifier
                and [metadata[key] for key in VERSION_KEYS] == [version, build]
                and metadata["ApplicationPath"] == f"Applications/{app.name}", "Mac 归档元数据不符")
    require(info.get("LSApplicationCategoryType") == "public.app-category.productivity"
            and info.get("ITSAppUsesNonExemptEncryption") is False
            and info.get("NSHumanReadableCopyright"), "Mac 分类、加密或版权声明缺失")
    binary = contents / "MacOS" / info["CFBundleExecutable"]
    require(binary.is_file() and not list(binary.parent.glob("*.debug.dylib"))
            and not TEST_HOOK.search(run("xcrun", "otool", "-L", str(binary)))
            and not TEST_HOOK.search(binary.read_bytes()), "Mac App 缺少 Release 二进制或包含测试钩子")
    check_privacy(resources, binary, is_app=True, macos=True)
    icon_file = Path(info["CFBundleIconFile"])
    if not icon_file.suffix:
        icon_file = icon_file.with_suffix(".icns")
    require(icon_file == Path(icon_file.name) and icon_file.suffix == ".icns"
            and (resources / icon_file).read_bytes()[:4] == b"icns", "Mac App 图标缺失")
    car = str(resources / "Assets.car")
    run("xcrun", "assetutil", "--validate-file", car)
    renditions = json.loads(run("xcrun", "assetutil", "--info", car))
    icons = {(item.get("PixelWidth"), item.get("PixelHeight"), item.get("Scale"))
             for item in renditions
             if item.get("AssetType") == "Icon Image" and item.get("Name") == "AppIcon"}
    expected_icons = {(points * scale, points * scale, scale)
                      for points in (16, 32, 128, 256, 512) for scale in (1, 2)}
    require(expected_icons <= icons, f"Assets.car 缺少 Mac AppIcon 规格：{sorted(expected_icons - icons)}")
    fonts = list(resources.glob("ScanSewKit_ScanKit.bundle/**/OFL.txt"))
    require(len(fonts) == 1 and b"SIL OPEN FONT LICENSE" in fonts[0].read_bytes(), "Mac 字体许可缺失")
    for weight in ("Regular", "SemiBold"):
        font = (fonts[0].parent / f"ScanSewNotoSerifSC-{weight}.ttf.deflate").read_bytes()
        decoded = zlib.decompress(font[4:], -15)
        require(decoded.startswith(b"\x00\x01\x00\x00")
                and len(decoded) == struct.unpack_from("<I", font)[0], f"Mac 字体 {weight} 无法解码")
    if distribution or not allow_unsigned or (contents / "embedded.provisionprofile").exists():
        check_mac_signing(app, identifier, distribution)
        print("通过 Mac 沙盒、钥匙串访问组、代码签名与描述文件")
    else:
        print("显式未签名模式，跳过 Mac 签名与描述文件")
    print(f"Mac 预检通过 {identifier} {version} ({build}) · 图标、字体及 OFL")


def check_mac_product(path, expected_id, allow_unsigned):
    if path.suffix == ".pkg":
        require(not allow_unsigned, ".pkg 必须严格验证商店分发签名")
        signature = run("pkgutil", "--check-signature", str(path))
        require(re.search(rb"(?:3rd Party Mac Developer Installer|Mac Installer Distribution):", signature),
                "安装包签名不是 Mac App Store Installer")
        with tempfile.TemporaryDirectory() as scratch:
            payload = Path(scratch) / "expanded"
            # Keep the caller's private umask from narrowing permissions during inspection.
            subprocess.run(["pkgutil", "--expand-full", str(path), str(payload)],
                           check=True, capture_output=True, umask=0o022)
            apps = [app for app in payload.rglob("*.app")
                    if not any(parent.suffix == ".app" for parent in app.parents)]
            require(len(apps) == 1, "Mac 安装包须包含恰好一个主 App")
            check_mac_app(apps[0], expected_id, False, distribution=True)
    elif path.suffix == ".xcarchive":
        apps = list((path / "Products/Applications").glob("*.app"))
        require(len(apps) == 1, "Mac 归档须包含恰好一个主 App")
        check_mac_app(apps[0], expected_id, allow_unsigned, archive=path)
    else:
        require(path.suffix == ".app" and path.is_dir(), "请指定 Mac Release .app、.xcarchive 或 .pkg")
        check_mac_app(path, expected_id, allow_unsigned)


def configured_bundle_id():
    # Match the documented literal override in Signing.local.xcconfig.
    config = ROOT / "XcodeConfig"
    values = []
    for file in (config / "Signing.xcconfig", config / "Signing.local.xcconfig"):
        if file.is_file():
            values.extend(re.findall(r"^\s*SS_BUNDLE_ID_PREFIX\s*=\s*([\w.-]+)[ \t]*(?://[^\n]*)?$",
                                     file.read_text(), re.MULTILINE))
    require(values, "请通过 --bundle-id 指定主 App Bundle ID")
    return values[-1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifact", type=Path, help="Release .app、.xcarchive 或 macOS 商店 .pkg")
    parser.add_argument("--platform", choices=("ios", "macos"), default="ios")
    parser.add_argument("--bundle-id", help="主 App Bundle ID，默认取本地 xcconfig 配置")
    parser.add_argument("--allow-unsigned", action="store_true", help="允许缺少设备签名，仅用于本地检查")
    args = parser.parse_args()
    try:
        check = check_mac_product if args.platform == "macos" else check_product
        check(args.artifact.resolve(), args.bundle_id or configured_bundle_id(), args.allow_unsigned)
    except subprocess.CalledProcessError as error:
        print(f"预检失败：{' '.join(error.cmd)}\n{error.stderr.decode(errors='replace')}", file=sys.stderr)
        return 1
    except (OSError, ValueError, KeyError, TypeError, struct.error, zlib.error) as error:
        print(f"预检失败：{error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
