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
iland_prepare_bundle "$contents" "$iland_version" 1 '' --sign - --timestamp=none
mkdir "$work/AppIcon.iconset"
swift scripts/Icon.swift "$work/AppIcon.iconset"
iconutil -c icns "$work/AppIcon.iconset" -o "$contents/Resources/AppIcon.icns"
iland_compile_app "$iland_release_target" '' "${iland_product_flags[@]}" -o "$contents/MacOS/iLand"
iland_verify_targets "$contents"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --deep --strict "$app"

# Only replace our own previous local build, after the new app passes validation.
if [[ -e "$dist/$name" || -L "$dist/$name" ]]; then
  [[ ! -L "$dist/$name" && $(plutil -extract CFBundleIdentifier raw "$dist/$name/Contents/Info.plist") == \
     $(plutil -extract CFBundleIdentifier raw "$contents/Info.plist") ]] ||
     { echo "Refusing to replace an unrelated app in $dist" >&2; exit 1; }
  mv "$dist/$name" "$work/previous.app"
fi
if ! mv "$app" "$dist/$name"; then
  if [[ -d "$work/previous.app" ]]; then mv "$work/previous.app" "$dist/$name"; fi
  exit 1
fi
echo "$dist/$name"
