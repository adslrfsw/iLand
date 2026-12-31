# Shared by the package builder, offline regression tests and profiling tools.
iland_release_target=14.0
iland_swift_flags=(-swift-version 6 -warnings-as-errors)
iland_product_flags=(-O -whole-module-optimization)

iland_source=${${(%):-%x}:A:h:h}
iland_version=0.1.42

# Both distributions use the same Swift sources, media adapter and bundle layout.
# Distribution-specific signing and updater credentials stay with the caller.
iland_prepare_bundle() {
  local contents=$1 version=$2 build=$3 profile=$4
  shift 4
  local res="$contents/Resources" fw="$contents/Frameworks/MediaRemoteAdapter.framework"
  local a="$fw/Versions/A" media info
  mkdir -p "$contents/MacOS" "$res" "$a/Resources"
  local -a extra=()
  if [[ -n "$profile" ]]; then extra=("$profile"); fi
  "$iland_source/scripts/localize.command" --compile "$res" "${extra[@]}"
  cp "$iland_source/LICENSE" "$res/iLand-LICENSE.txt"
  media=$(zsh "$iland_source/NativeMenu/BuildMedia.command")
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
  codesign --force "$@" "$fw"

  info="$contents/Info.plist"
  cp "${profile:-$iland_source/NativeMenu}/Info.plist" "$info"
  plutil -insert CFBundleExecutable -string iLand "$info"
  plutil -insert CFBundleIconFile -string AppIcon "$info"
  plutil -insert CFBundlePackageType -string APPL "$info"
  plutil -insert CFBundleShortVersionString -string "$version" "$info"
  plutil -insert CFBundleVersion -string "$build" "$info"
  plutil -insert LSMinimumSystemVersion -string "$MACOSX_DEPLOYMENT_TARGET" "$info"
  plutil -insert LSUIElement -bool YES "$info"
  plutil -insert LSMultipleInstancesProhibited -bool YES "$info"
}

iland_compile_app() {
  local target=$1 sdk=$2
  shift 2
  local -a flags=("${iland_swift_flags[@]}")
  if [[ -n "$target" ]]; then flags+=(-target "arm64-apple-macosx$target"); fi
  if [[ -n "$sdk" ]]; then
    flags+=(-F "$sdk" -framework Sparkle -Xlinker -rpath -Xlinker @executable_path/../Frameworks)
  fi
  swiftc "${flags[@]}" "$@" "$iland_source"/NativeMenu/*.swift
}

iland_verify_targets() {
  local contents=$1 binary minimum
  local a="$contents/Frameworks/MediaRemoteAdapter.framework/Versions/A"
  for binary in "$contents/MacOS/iLand" "$a/MediaRemoteAdapter"; do
    minimum=$(xcrun vtool -show-build "$binary" | awk '$1 == "minos" {print $2}')
    [[ $(xcrun lipo -archs "$binary") == arm64 && "$minimum" == "$MACOSX_DEPLOYMENT_TARGET" ]] ||
      { echo "Unexpected architecture or deployment target in $binary" >&2; exit 1; }
  done
}
