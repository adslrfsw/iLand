#!/bin/zsh
# Explicit integration check only. Starts and closes just the lab's samples.
set -euo pipefail
cd "${0:A:h:h:h}"
setopt extendedglob
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
app="/Applications/iLand Community Menu Lab.app"
if [[ ! -d "$app" ]]; then echo "请先把 iLand Community Menu Lab 拷贝到「应用程序」。"; exit 1; fi
codesign --verify --strict --deep "$app"
./scripts/localize.command --compile "$work"
swiftc -swift-version 6 -warnings-as-errors NativeMenu/*.swift~NativeMenu/main.swift \
  Tests/MenuRecovery/RecordingPolicy.swift Tests/MenuLab/{Sample,Lab,Check}.swift -o "$work/check"
"$work/check" "$app" "$@"
