#!/bin/zsh
# Build a self-contained development app without a signing account or an update feed.
set -euo pipefail
cd "${0:A:h:h}"
source scripts/app-build.zsh
case "${1:-}:$#" in
  :0|--adhoc:1) ;;
  *) echo 'Usage: ./scripts/package.command [--adhoc]' >&2; exit 1 ;;
esac
[[ $(uname -m) == arm64 ]] || { echo 'Apple silicon is required.' >&2; exit 1; }
export MACOSX_DEPLOYMENT_TARGET=$iland_release_target
name='iLand Community.app'
dist="$PWD/dist"
mkdir -p "$dist"
work=$(mktemp -d "$dist/.build.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
app="$work/$name"
contents="$app/Contents"
res="$contents/Resources"
fw="$contents/Frameworks/MediaRemoteAdapter.framework"
a="$fw/Versions/A"
mkdir -p "$contents/MacOS" "$res" "$a/Resources" "$work/AppIcon.iconset"

./scripts/localize.command --compile "$res"
cp LICENSE "$res/iLand-LICENSE.txt"
media=$(zsh NativeMenu/BuildMedia.command)
cp "$media/MediaRemoteAdapter.framework/MediaRemoteAdapter" "$a/"
cp "$media/mediaremote-adapter.pl" "$res/"
cp "$media/LICENSE" "$res/MediaRemoteAdapter-LICENSE.txt"
ln -s A "$fw/Versions/Current"
ln -s Versions/Current/MediaRemoteAdapter "$fw/"
ln -s Versions/Current/Resources "$fw/"
info="$a/Resources/Info.plist"
plutil -create xml1 "$info"
plutil -insert CFBundleIdentifier -string org.ungive.MediaRemoteAdapter "$info"
plutil -insert CFBundlePackageType -string FMWK "$info"
plutil -insert CFBundleExecutable -string MediaRemoteAdapter "$info"
plutil -insert CFBundleVersion -string 0.9.1 "$info"
codesign --force --sign - --timestamp=none "$fw"

swift scripts/Icon.swift "$work/AppIcon.iconset"
iconutil -c icns "$work/AppIcon.iconset" -o "$res/AppIcon.icns"
info="$contents/Info.plist"
cp NativeMenu/Info.plist "$info"
plutil -insert CFBundleExecutable -string iLand "$info"
plutil -insert CFBundleIconFile -string AppIcon "$info"
plutil -insert CFBundlePackageType -string APPL "$info"
plutil -insert CFBundleShortVersionString -string 0.1.42 "$info"
plutil -insert CFBundleVersion -string 1 "$info"
plutil -insert LSMinimumSystemVersion -string "$MACOSX_DEPLOYMENT_TARGET" "$info"
plutil -insert LSUIElement -bool YES "$info"
plutil -insert LSMultipleInstancesProhibited -bool YES "$info"
swiftc "${iland_swift_flags[@]}" "${iland_product_flags[@]}" -target "arm64-apple-macosx$iland_release_target" \
  NativeMenu/*.swift -o "$contents/MacOS/iLand"
for binary in "$contents/MacOS/iLand" "$a/MediaRemoteAdapter"; do
  minimum=$(xcrun vtool -show-build "$binary" | awk '$1 == "minos" {print $2}')
  [[ $(xcrun lipo -archs "$binary") == arm64 && "$minimum" == "$MACOSX_DEPLOYMENT_TARGET" ]] ||
    { echo "Unexpected architecture or deployment target in $binary" >&2; exit 1; }
done
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"

# Only replace our own previous local build, after the new app passes validation.
if [[ -e "$dist/$name" || -L "$dist/$name" ]]; then
  [[ ! -L "$dist/$name" && $(plutil -extract CFBundleIdentifier raw "$dist/$name/Contents/Info.plist") == \
     $(plutil -extract CFBundleIdentifier raw "$info") ]] ||
     { echo "Refusing to replace an unrelated app in $dist" >&2; exit 1; }
  mv "$dist/$name" "$work/previous.app"
fi
if ! mv "$app" "$dist/$name"; then
  if [[ -d "$work/previous.app" ]]; then mv "$work/previous.app" "$dist/$name"; fi
  exit 1
fi
echo "$dist/$name"
