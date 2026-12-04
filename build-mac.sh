#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
app="${UBUNTU_APP_OUTPUT:-$HOME/Applications/Ubuntu 应用.app}"
parent=$(dirname "$app")
runtime="$HOME/Library/Application Support/Ubuntu Apps"
windows="$runtime/Ubuntu 窗口.app"
mkdir -p "$parent" "$runtime"
stage=$(mktemp -d "$parent/.ubuntu-apps-build.XXXXXXXX")
host_stage=$(mktemp -d "$runtime/.ubuntu-windows-build.XXXXXXXX")
trap 'rm -rf "$stage" "$host_stage"' EXIT
built="$stage/Ubuntu 应用.app"
contents="$built/Contents"
host="$host_stage/Ubuntu 窗口.app"
mkdir -p "$contents/MacOS" "$contents/Resources" "$host/Contents/MacOS" "$host/Contents/Resources"
xcrun clang -O2 -fobjc-arc -target arm64-apple-macosx15.0 -framework Foundation \
    -Wl,-rpath,@executable_path/../../../Xpra.app/Contents/Frameworks mac/window-host.m -o "$host/Contents/MacOS/UbuntuWindows"
xcrun swiftc -O -target arm64-apple-macosx15.0 mac/*.swift -o "$contents/MacOS/UbuntuApps"
install -m 644 mac/viewer.py mac/Resources/AppIcon.icns "$contents/Resources/"
install -m 644 mac/Resources/AppIcon.icns "$host/Contents/Resources/"
python3 - "$contents/Info.plist" "$app/Contents/Info.plist" "$host/Contents/Info.plist" <<'PY'
import os, plistlib, sys
from pathlib import Path
previous = Path(sys.argv[2])
old = plistlib.loads(previous.read_bytes()) if previous.exists() else {}
if old and old.get("CFBundleExecutable") != "UbuntuApps":
    raise SystemExit("The output directory already contains a different application.")
keys = dict(CFBundleIdentifier=os.getenv("UBUNTU_BUNDLE_ID") or old.get("CFBundleIdentifier", "io.github.yunfengsay.UbuntuApps"),
            CFBundleDisplayName="Ubuntu 应用", CFBundleName="Ubuntu 应用", CFBundleExecutable="UbuntuApps",
            CFBundlePackageType="APPL", CFBundleIconFile="AppIcon", CFBundleShortVersionString="2.2.1",
            CFBundleVersion="5", LSMinimumSystemVersion="15.0", NSPrincipalClass="NSApplication",
            NSHighResolutionCapable=True, NSLocalNetworkUsageDescription="通过 SSH 连接你选择的 Ubuntu 工作站并显示其应用窗口。",
            NSNetworkVolumesUsageDescription="在 Finder 中打开、读取和写入你选择的 Ubuntu 文件夹。")
for key, env in (("UbuntuHost", "UBUNTU_HOST"), ("UbuntuUser", "UBUNTU_USER")):
    value = os.getenv(env, old.get(key, ""))
    if value:
        keys[key] = value
Path(sys.argv[1]).write_bytes(plistlib.dumps(keys))
windows = {k: keys[k] for k in ("CFBundlePackageType", "CFBundleIconFile", "CFBundleShortVersionString",
          "CFBundleVersion", "LSMinimumSystemVersion", "NSHighResolutionCapable", "NSPrincipalClass")}
windows.update(CFBundleIdentifier="io.github.yunfengsay.UbuntuApps.Windows", CFBundleName="Ubuntu 窗口",
               CFBundleDisplayName="Ubuntu 窗口", CFBundleExecutable="UbuntuWindows")
Path(sys.argv[3]).write_bytes(plistlib.dumps(windows))
PY
for bundle in "$host" "$built"; do
    /usr/bin/codesign --force --sign "${UBUNTU_SIGN_IDENTITY:--}" "$bundle"
    /usr/bin/codesign --verify --strict "$bundle"
done
# Keep the installed path live, including during an upgrade with open windows.
python3 - "$host" "$windows" "$built" "$app" <<'PY'
import ctypes, os, plistlib, sys
from pathlib import Path
pairs = [(Path(sys.argv[i]), Path(sys.argv[i + 1])) for i in (1, 3)]
for src, dst in pairs:
    if dst.exists():
        def executable(bundle):
            return plistlib.loads((bundle / "Contents/Info.plist").read_bytes())["CFBundleExecutable"]
        if dst.is_symlink() or executable(src) != executable(dst):
            raise SystemExit(f"Refusing to replace a different application at {dst}")
rename = ctypes.CDLL(None, use_errno=True).renamex_np
for src, dst in pairs:
    if not dst.exists():
        os.rename(src, dst)
    elif rename(os.fsencode(src), os.fsencode(dst), 0x00000002) != 0:  # RENAME_SWAP
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code))
PY
