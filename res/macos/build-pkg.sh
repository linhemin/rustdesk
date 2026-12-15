#!/bin/bash
# Usage: build-pkg.sh /path/to/signed/RustDesk.app output.pkg [VB-CABLE.zip]
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
app=${1:?Expected RustDesk.app}
output=${2:?Expected output.pkg}
work=$(mktemp -d "${TMPDIR:-/tmp}/rustdesk-pkg.XXXXXXXX")
cleanup() {
    if [[ -f "$work/mount/vb-cable-installer.pkg" ]]; then
        hdiutil detach -quiet "$work/mount" || return 1
    fi
    rm -rf "$work"
}
trap cleanup EXIT

info="$app/Contents/Info.plist"
test "$(plutil -extract CFBundleIdentifier raw "$info")" = com.carriez.rustdesk
version=$(plutil -extract CFBundleShortVersionString raw "$info")
build=$(plutil -extract CFBundleVersion raw "$info")
minimum=$(plutil -extract LSMinimumSystemVersion raw "$info")
arch=$(lipo -archs "$app/Contents/MacOS/RustDesk" | tr ' ' ',')
[[ "$arch" =~ ^(arm64|x86_64)(,(arm64|x86_64))?$ ]]
[[ "$version" =~ ^[0-9.]+$ && "$build" =~ ^[0-9.]+$ && "$minimum" =~ ^[0-9.]+$ ]]
test -x "$app/Contents/MacOS/service"
test -f "$app/Contents/Frameworks/liblibrustdesk.dylib"
codesign --verify --deep --strict "$app"

mkdir "$work/root" "$work/mount" "$work/components" "$work/vendor"
ditto --noextattr --noacl "$app" "$work/root/RustDesk.app"
# User-only modes from a drag installation would become root-only under Installer.
chmod -R u+rwX,go+rX,go-w "$work/root"
codesign --verify --deep --strict "$work/root/RustDesk.app"
pkgbuild --analyze --root "$work/root" "$work/app.plist"
plutil -replace 0.BundleIsRelocatable -bool false "$work/app.plist"
plutil -replace 0.BundleIsVersionChecked -bool true "$work/app.plist"
plutil -replace 0.BundleOverwriteAction -string upgrade "$work/app.plist"
pkgbuild --root "$work/root" --component-plist "$work/app.plist" --install-location /Applications \
    --scripts "$here/service" --ownership recommended --identifier com.carriez.rustdesk.app --version "$version.$build" \
    "$work/components/RustDesk.pkg"

zip=${3:-$work/VBCable.zip}
if [[ $# == 2 ]]; then
    curl -fsSL --retry 3 --proto '=https' --proto-redir '=https' \
        https://download.vb-audio.com/Download_MAC/VBCable_MACDriver_Pack108.zip -o "$zip"
fi
echo "e46b41c6876995403cb1da37d7c0d566f59edd83aa9fcbcdc3a205eb0b6e05c7  $zip" | shasum -a 256 -c
unzip -q "$zip" VBCable_MACDriver_Pack108.dmg -d "$work"
hdiutil attach -quiet -nobrowse -readonly -mountpoint "$work/mount" "$work/VBCable_MACDriver_Pack108.dmg"
vendor="$work/mount/vb-cable-installer.pkg"
pkgutil --check-signature "$vendor" | grep -F 'Vincent Burel (6K8JQXLBSY)'
# Use the original component (including scripts), never run a nested installer.
(cd "$work/vendor" && xar -xf "$vendor")
(cd "$work/vendor/vb-cable.pkg" && xar --compression=none -cf "$work/components/vb-cable.pkg" Bom PackageInfo Payload Scripts)
hdiutil detach -quiet "$work/mount"
cp "$here/welcome.html" "$work/vendor/Resources/"
pkgbuild --nopayload --scripts "$here/verify" --identifier com.carriez.rustdesk.audio-check \
    --version "$version.$build" "$work/components/verify.pkg"
sed -e "s/@ARCH@/$arch/g" -e "s/@MINIMUM@/$minimum/g" -e "s/@VERSION@/$version.$build/g" \
    "$here/Distribution.xml" > "$work/Distribution"
set --
if [[ -n "${MACOS_INSTALLER_IDENTITY:-}" ]]; then
    set -- --sign "$MACOS_INSTALLER_IDENTITY" --timestamp
fi
productbuild --distribution "$work/Distribution" --package-path "$work/components" \
    --resources "$work/vendor/Resources" "$@" "$output"

# Check the actual product. A readable distribution alone doesn't prove that
# Installer can decompress the component payload and postinstall scripts.
pkgutil --expand-full "$output" "$work/test"
codesign --verify --deep --strict "$work/test/RustDesk.pkg/Payload/RustDesk.app"
driver="$work/test/vb-cable.pkg/Payload/Library/Audio/Plug-Ins/HAL/VBCable.driver"
codesign --verify --deep --strict "$driver"
test -x "$work/test/RustDesk.pkg/Scripts/postinstall"
cmp "$here/service/postinstall" "$work/test/RustDesk.pkg/Scripts/postinstall"
test -x "$work/test/vb-cable.pkg/Scripts/postinstall"
test -x "$work/test/verify.pkg/Scripts/postinstall"
cmp "$here/verify/postinstall" "$work/test/verify.pkg/Scripts/postinstall"
