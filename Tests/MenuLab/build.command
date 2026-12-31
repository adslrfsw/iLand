#!/bin/zsh
# Portable, offline test app. No iLand signing identities or release scripts.
set -euo pipefail
cd "${0:A:h}"
dist="${PWD:h:h}/dist"
mkdir -p "$dist"
work=$(mktemp -d "$dist/.lab.XXXXXXXX")
trap 'rm -rf "$work"' EXIT
name="iLand Community Menu Lab.app"
app="$work/$name"
id=io.github.adslrfsw.iland.community.menulab
if [[ -e "$dist/$name" ]]; then
  [[ $(plutil -extract CFBundleIdentifier raw "$dist/$name/Contents/Info.plist") == "$id" ]]
  if pgrep -fx "$dist/$name/Contents/MacOS/MenuLab" >/dev/null; then
    echo "请先退出构建目录中的 iLand Community Menu Lab"
    exit 1
  fi
fi
flags=(-swift-version 6 -target arm64-apple-macosx14.0 -warnings-as-errors -O)
prepare_app() {
  local contents="$1/Contents" info="$1/Contents/Info.plist"
  mkdir -p "$contents/MacOS" "$contents/Resources"
  plutil -create xml1 "$info"
  plutil -insert CFBundlePackageType -string APPL "$info"
  plutil -insert CFBundleIdentifier -string "$2" "$info"
  plutil -insert CFBundleExecutable -string "$3" "$info"
  plutil -insert CFBundleName -string "$4" "$info"
  plutil -insert CFBundleDisplayName -string "$4" "$info"
  plutil -insert CFBundleVersion -string 1 "$info"
  plutil -insert CFBundleShortVersionString -string 1.0 "$info"
  plutil -insert LSMinimumSystemVersion -string 14.0 "$info"
  plutil -insert LSMultipleInstancesProhibited -bool YES "$info"
}

prepare_app "$app" "$id" MenuLab "iLand Community Menu Lab"
mkdir "$work/Lab.iconset"
swift Artwork.swift "$work"
iconutil -c icns "$work/Lab.iconset" -o "$app/Contents/Resources/Lab.icns"
plutil -insert CFBundleIconFile -string Lab "$app/Contents/Info.plist"
swiftc "${flags[@]}" Sample.swift Fixture.swift -o "$work/Sample"
typeset -A labels=(menu 菜单 popover 弹窗 meter 用量 pair 双图标)
for kind in menu popover meter pair; do
  helper="$app/Contents/Helpers/$kind.app"
  prepare_app "$helper" "$id.$kind" "$kind" "$labels[$kind]样本"
  cp "$work/Sample" "$helper/Contents/MacOS/$kind"
  for suffix in '' '@2x'; do
    cp "$work/$kind$suffix.png" "$helper/Contents/Resources/StatusIconTemplate$suffix.png"
  done
  codesign --force --sign - --timestamp=none "$helper"
done
swiftc "${flags[@]}" Sample.swift Lab.swift Dashboard.swift -o "$app/Contents/MacOS/MenuLab"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"
archive=iLand-MenuLab-arm64.zip
ditto -c -k --keepParent "$app" "$work/$archive"
if [[ -e "$dist/$name" ]]; then mv "$dist/$name" "$work/previous.app"; fi
mv "$app" "$dist/$name"
mv "$work/$archive" "$dist/$archive"
echo "$dist/$name"
echo "$dist/$archive"
