#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
source /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_CODENAME" == noble && "$(dpkg --print-architecture)" == amd64 ]] || { echo "This build is for Ubuntu 24.04 amd64." >&2; exit 1; }
root="$HOME/.local/share/ubuntu-apps"
aptroot="$HOME/.cache/ubuntu-apps/apt"
install -d -m 700 "$root" "$root/runtime-7" "$aptroot" "$aptroot/lists/partial" "$aptroot/archives/partial" "$aptroot/sources.d" "$aptroot/gnupg"
export GNUPGHOME="$aptroot/gnupg"
curl -fsSL --retry 2 https://xpra.org/gpg.asc -o "$aptroot/xpra.asc"
fingerprint=$(gpg --batch --no-default-keyring --with-colons --show-keys "$aptroot/xpra.asc" | awk -F: '$1=="fpr" {print $10; exit}')
[[ "$fingerprint" == B4993B57323148E37977E5D873254CAD17978FAF ]]
gpg --batch --yes --dearmor -o "$aptroot/xpra.gpg" "$aptroot/xpra.asc"
cat > "$aptroot/sources.list" <<END
deb [arch=amd64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://archive.ubuntu.com/ubuntu noble main universe
deb [arch=amd64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://archive.ubuntu.com/ubuntu noble-updates main universe
deb [arch=amd64 signed-by=/usr/share/keyrings/ubuntu-archive-keyring.gpg] https://security.ubuntu.com/ubuntu noble-security main universe
deb [arch=amd64 signed-by=$aptroot/xpra.gpg] https://xpra.org/ noble main
END
cat > "$aptroot/private.conf" <<END
Dir::State::Lists "$aptroot/lists";
Dir::Etc::sourcelist "$aptroot/sources.list";
Dir::Etc::sourceparts "$aptroot/sources.d";
Dir::Cache::archives "$aptroot/archives";
Dir::Cache::pkgcache "$aptroot/pkgcache.bin";
Dir::Cache::srcpkgcache "$aptroot/srcpkgcache.bin";
Debug::NoLocking "true";
APT::Sandbox::User "$(id -un)";
Acquire::Languages "none";
Acquire::Retries "2";
END
apt=(apt-get -c "$aptroot/private.conf")
"${apt[@]}" update
packages=(xpra-common=7.0-r0-1 xpra-server=7.0-r0-1 xpra-x11=7.0-r0-1 xpra-codecs=7.0-r0-1 xpra-client=7.0-r0-1 xvfb cage)
if [[ "${UBUNTU_APPS_DIAGNOSTICS:-0}" == 1 ]]; then packages+=(weston xdotool); fi
"${apt[@]}" install -y --download-only --no-install-recommends --reinstall "${packages[@]}"
for pkg in "$aptroot"/archives/*.deb; do dpkg-deb -x "$pkg" "$root/runtime-7"; done
install -m 755 bridge.py xpra "$root/"
/usr/bin/python3 "$root/bridge.py" catalog | /usr/bin/python3 -c 'import json,sys; print(len(json.load(sys.stdin)["apps"]), "Ubuntu applications")'
