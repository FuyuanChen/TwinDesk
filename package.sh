#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

# Pin the public certificate fingerprint, never a keychain display name.
signer="$(cat Tools/release-signing.sha1)"
if [[ ! "$signer" =~ ^[A-F0-9]{40}$ || "${CODE_SIGN_IDENTITY:-$signer}" != "$signer" ]]; then
    echo "发布签名身份不匹配，保留原安装包。" >&2
    exit 1
fi
export CODE_SIGN_IDENTITY="$signer"

# Stage on the same volume so a failed build never replaces the last good ZIP.
mkdir -p dist
scratch="$(mktemp -d "$PWD/dist/.package.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
bash build.sh "$scratch"
app="$scratch/TwinDesk Lab.app"
zip="$scratch/TwinDesk.zip"
/usr/bin/ditto -c -k --keepParent --sequesterRsrc "$app" "$zip"
/usr/bin/ditto -x -k "$zip" "$scratch/check"
checked="$scratch/check/TwinDesk Lab.app"
requirement="identifier \"local.twindesk.windowlab\" and certificate leaf = H\"$signer\""
/usr/bin/codesign --verify --strict --all-architectures -R "=$requirement" "$checked"
/usr/bin/lipo "$scratch/check/TwinDesk Lab.app/Contents/MacOS/TwinDeskLab" -verify_arch arm64 x86_64
# Both slices must retain the same certificate-based designated requirement.
for arch in arm64 x86_64; do
    dr="$(/usr/bin/codesign -d --arch "$arch" -r- "$checked" 2>&1 | sed -n 's/^designated => //p')"
    if [[ "$dr" != "identifier \"local.twindesk.windowlab\" and certificate root = H\"$(echo "$signer" | tr A-F a-f)\"" ]]; then
        echo "$arch 签名规则发生变化，保留原安装包。" >&2
        exit 1
    fi
done
mv -f "$zip" dist/TwinDesk.zip
echo "已更新 dist/TwinDesk.zip"
