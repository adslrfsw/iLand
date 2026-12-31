#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
source scripts/app-build.zsh
case "${1:-}:$#" in
  :0|--quick:1) targets=("$iland_release_target") ;;
  --compat:1) targets=(14.0 15.0 26.0 27.0) ;;
  *) echo 'Usage: ./Tests/run.command [--quick|--compat]' >&2; exit 1 ;;
esac
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
./scripts/localize.command --compile "$work"
for version in "${targets[@]}"; do
  swiftc "${iland_swift_flags[@]}" -target "arm64-apple-macosx$version" -typecheck NativeMenu/*.swift
  echo "PASS: arm64 macOS $version"
done
echo "在本机 macOS $(sw_vers -productVersion) 运行回归测试"
# The lab is compiled separately. Live status items are opt-in via MenuLab/check.command.
labFlags=("${iland_swift_flags[@]}" -typecheck -target "arm64-apple-macosx$iland_release_target")
swiftc "${labFlags[@]}" Tests/MenuLab/{Sample,Fixture}.swift
swiftc "${labFlags[@]}" Tests/MenuLab/{Sample,Lab,Dashboard}.swift

run_suite() {
  local suite=$1
  shift
  swiftc "${iland_swift_flags[@]}" "$@" "Tests/$suite/main.swift" -o "$work/$suite"
  "$work/$suite"
}

run_suite IconResources NativeMenu/IconResources.swift
run_suite Updates NativeMenu/AppUpdates.swift
run_suite PixelPet NativeMenu/{Preferences,Localization,PixelPet,PetAssets,PetPortrait,PetPhone}.swift
run_suite Playback NativeMenu/{Preferences,AudioObservation,Playback,Lyrics,PlayerGesture}.swift
run_suite AudioPulse NativeMenu/{Preferences,Localization,AudioObservation,Playback,AudioPulse}.swift
setopt extendedglob
run_suite Reorder NativeMenu/*.swift~NativeMenu/main.swift
run_suite MenuRecovery NativeMenu/*.swift~NativeMenu/main.swift Tests/MenuRecovery/*.swift~Tests/MenuRecovery/main.swift
