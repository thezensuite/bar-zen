#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export LC_ALL=C
mode=${1:-dev}
out=dist
case "$mode" in
    dev) if [[ $# -gt 0 ]]; then unset SIGN_IDENTITY; fi ;;
    release)
        [[ "$(uname -m)" == arm64 ]] || { echo "Release on Apple silicon" >&2; exit 1; }
        ./notarize.sh check
        out=dist/release
        ;;
    *) echo "Usage: ./build.sh [dev|release]" >&2; exit 2 ;;
esac
mkdir -p "$out"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
app="$stage/image/BarZen.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
# Preserve each slice before SwiftPM reuses its products directory.
product=BarZen
minimum=$(plutil -extract LSMinimumSystemVersion raw Info.plist)
exe="$app/Contents/MacOS/$product"
for arch in arm64 x86_64; do
    triple="$arch-apple-macosx$minimum"
    swift build -c release --triple "$triple"
    bin=$(swift build -c release --triple "$triple" --show-bin-path)
    cp "$bin/$product" "$stage/$arch"
done
lipo -create "$stage/arm64" "$stage/x86_64" -output "$exe"
for arch in arm64 x86_64; do
    lipo "$exe" -verify_arch "$arch"
    target=$(xcrun vtool -arch "$arch" -show-build "$exe" | awk '$1 == "minos" {print $2}')
    echo "$product $arch minimum macOS $target (expected $minimum)"
    test "$target" = "$minimum"
done
sparkle=$(find .build/artifacts -type d -name Sparkle.xcframework -print -quit)
test -n "$sparkle"
mkdir -p "$app/Contents/Frameworks"
ditto "$sparkle/macos-arm64_x86_64/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp "$(dirname "$sparkle")/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
# Copy only the text. A hidden checkout flag becomes FinderInfo on HFS+ images.
cat .build/checkouts/zen-kit/LICENSE > "$app/Contents/Resources/ZenKit-LICENSE.txt"
chmod 0644 "$app/Contents/Resources/ZenKit-LICENSE.txt"
install -m 0644 LICENSE "$app/Contents/Resources/LICENSE.txt"
install -m 0644 NOTICE "$app/Contents/Resources/NOTICE.txt"
cp Info.plist "$app/Contents/"
icons="$stage/AppIcon.iconset"
mkdir -p "$icons" "$app/Contents/Resources"
for side in 16 32 128 256 512; do
    sips -z "$side" "$side" Resources/AppIcon.png --out "$icons/icon_${side}x${side}.png" >/dev/null
    sips -z "$((side*2))" "$((side*2))" Resources/AppIcon.png --out "$icons/icon_${side}x${side}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
cp Resources/MenuBarTemplate*.png "$app/Contents/Resources/"
xattr -cr "$app"
if [[ "$mode" == release ]]; then
    ./notarize.sh sign-app "$app"
else
    codesign --force --sign "${SIGN_IDENTITY:--}" "$app"
    codesign --verify --deep --all-architectures --strict "$app"
fi
ln -s /Applications "$stage/image/Applications"
version=$(plutil -extract CFBundleShortVersionString raw Info.plist)
name="BarZen-$version.dmg"
hdiutil create -volname BarZen -srcfolder "$stage/image" -format UDZO "$stage/$name"
if [[ "$mode" == release ]]; then
    ./notarize.sh submit "$stage/$name"
fi
hdiutil verify "$stage/$name"
mv "$stage/$name" "$out/"
if [[ -e "$out/BarZen.app" ]]; then mv "$out/BarZen.app" "$stage/old.app"; fi
mv "$app" "$out/"
(cd "$out" && shasum -a 256 "$name" > "$name.sha256")
