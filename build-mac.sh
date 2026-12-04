#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="${UBUNTU_APP_OUTPUT:-$HOME/Applications/Ubuntu 应用.app}"
parent=$(dirname "$app")
mkdir -p "$parent"
stage=$(mktemp -d "$parent/.ubuntu-apps-build.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
built="$stage/Ubuntu 应用.app"
contents="$built/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
xcrun swiftc -O -target arm64-apple-macosx15.0 mac/*.swift -o "$contents/MacOS/UbuntuApps"
install -m 644 mac/viewer.py mac/Resources/AppIcon.icns "$contents/Resources/"
python3 - "$contents/Info.plist" "$app/Contents/Info.plist" <<'PY'
import os, plistlib, sys
from pathlib import Path
previous = Path(sys.argv[2])
old = plistlib.loads(previous.read_bytes()) if previous.exists() else {}
if old and old.get("CFBundleExecutable") != "UbuntuApps":
    raise SystemExit("The output directory already contains a different application.")
keys = dict(CFBundleIdentifier=os.getenv("UBUNTU_BUNDLE_ID") or old.get("CFBundleIdentifier", "io.github.yunfengsay.UbuntuApps"),
            CFBundleDisplayName="Ubuntu 应用", CFBundleName="Ubuntu 应用", CFBundleExecutable="UbuntuApps",
            CFBundlePackageType="APPL", CFBundleIconFile="AppIcon", CFBundleShortVersionString="2.1.0",
            CFBundleVersion="3", LSMinimumSystemVersion="15.0", NSPrincipalClass="NSApplication",
            NSHighResolutionCapable=True, NSLocalNetworkUsageDescription="通过 SSH 连接你选择的 Ubuntu 工作站并显示其应用窗口。",
            NSNetworkVolumesUsageDescription="在 Finder 中打开、读取和写入你选择的 Ubuntu 文件夹。")
for key, env in (("UbuntuHost", "UBUNTU_HOST"), ("UbuntuUser", "UBUNTU_USER")):
    value = os.getenv(env, old.get(key, ""))
    if value:
        keys[key] = value
Path(sys.argv[1]).write_bytes(plistlib.dumps(keys))
PY
/usr/bin/codesign --force --sign "${UBUNTU_SIGN_IDENTITY:--}" "$built"
/usr/bin/codesign --verify --strict "$built"
# Keep the installed path live, including during an upgrade with open windows.
python3 - "$built" "$app" <<'PY'
import ctypes, os, sys
from pathlib import Path
src, dst = map(Path, sys.argv[1:])
if dst.exists():
    if not (dst / "Contents/Info.plist").is_file():
        raise SystemExit("Output is not an application bundle.")
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    if rename(os.fsencode(src), os.fsencode(dst), 0x00000002) != 0:  # RENAME_SWAP
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))
else:
    os.rename(src, dst)
PY
