#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(uname -s)/$(uname -m)" == Darwin/arm64 ]] || { echo 'This build is for Apple Silicon macOS.' >&2; exit 1; }
cache="$HOME/Library/Caches/ubuntu-apps-download"
runtime="$HOME/Library/Application Support/Ubuntu Apps"
mkdir -p "$cache" "$runtime"
xpra_sha=5b2d0e3f853c8d9d18b7476ceeba37e265649a4f439e05e0d9f67110ee2ba7b2
rclone_sha=e72dc90b70f4947a7b72b61bde4a4fbba5777b2874fb448951ffdde67ebd0ab7
fetch() {
    local url="$1" file="$2" hash="$3" part
    if [[ -f "$file" && "$(shasum -a 256 "$file" | cut -d ' ' -f1)" == "$hash" ]]; then return; fi
    part=$(mktemp "$cache/download.XXXXXXXX")
    curl -fLsS --retry 2 "$url" -o "$part"
    [[ "$(shasum -a 256 "$part" | cut -d ' ' -f1)" == "$hash" ]] || { rm -f "$part"; echo 'Checksum mismatch.' >&2; return 1; }
    mv "$part" "$file"
}
fetch https://xpra.org/stable/MacOS/arm64/Xpra-Light-arm64-7.0.1-r0.dmg "$cache/Xpra-Light.dmg" "$xpra_sha"
fetch https://downloads.rclone.org/v1.76.0/rclone-v1.76.0-osx-arm64.zip "$cache/rclone-v1.76.0-osx-arm64.zip" "$rclone_sha"
check_xpra() {
    codesign --verify --strict --deep --requirement='=anchor apple generic and certificate leaf[subject.OU] = "YP7MH6R5DZ" and identifier "org.xpra.xpra-client"' "$1"
}
if ! check_xpra "$runtime/Xpra.app" >/dev/null 2>&1 || [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$runtime/Xpra.app/Contents/Info.plist")" != 7.0.1 ]]; then
    volume=$(mktemp -d /private/tmp/ubuntu-apps-xpra.XXXXXXXX)
    trap 'hdiutil detach "$volume" >/dev/null 2>&1 || true; rmdir "$volume" 2>/dev/null || true' EXIT
    hdiutil attach "$cache/Xpra-Light.dmg" -mountpoint "$volume" -readonly -nobrowse >/dev/null
    source_app=$(find "$volume" -maxdepth 1 -type d -name '*.app' -print -quit)
    check_xpra "$source_app"
    stage_dir=$(mktemp -d "$runtime/.xpra-install.XXXXXXXX")
    ditto "$source_app" "$stage_dir/Xpra.app"
    check_xpra "$stage_dir/Xpra.app"
    if [[ -e "$runtime/Xpra.app" ]]; then mv "$runtime/Xpra.app" "$stage_dir/old.app"; fi
    if ! mv "$stage_dir/Xpra.app" "$runtime/Xpra.app"; then
        if [[ -d "$stage_dir/old.app" ]]; then mv "$stage_dir/old.app" "$runtime/Xpra.app"; fi
        exit 1
    fi
    if [[ -d "$stage_dir/old.app" ]]; then rm -r "$stage_dir/old.app"; fi
    rmdir "$stage_dir"
fi
check_xpra "$runtime/Xpra.app"
stage=$(mktemp "$cache/rclone.XXXXXXXX")
unzip -p "$cache/rclone-v1.76.0-osx-arm64.zip" rclone-v1.76.0-osx-arm64/rclone > "$stage"
chmod 755 "$stage"
mv "$stage" "$runtime/rclone"
unzip -p "$cache/rclone-v1.76.0-osx-arm64.zip" rclone-v1.76.0-osx-arm64/README.txt > "$runtime/rclone-README.txt"
./build-mac.sh
