#!/bin/zsh
# Only --sync updates the source catalog. Builds validate it without rewriting it.
set -euo pipefail
case "${1:-}:$#" in
  --sync:1|--check:1|--sync:2|--check:2) profile=${2:-} ;;
  --compile:2|--compile:3) destination=${2:A}; profile=${3:-} ;;
  *) echo "用法: $0 (--sync | --check | --compile <输出目录>) [资源配置目录]" >&2; exit 1 ;;
esac
if [[ -n "$profile" ]]; then profile=${profile:A}; fi
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
resources=${profile:-NativeMenu}
catalog="$resources/Localizable.xcstrings"
titles=()
if [[ -n "$profile" ]]; then titles+=("$(plutil -extract CFBundleName raw "$resources/Info.plist")"); fi
flags=(-swift-version 6 -warnings-as-errors)
mkdir "$work/keys"
swiftc "${flags[@]}" NativeMenu/PetAssets.swift scripts/CheckPetAssets.swift -o "$work/check-pets"
"$work/check-pets" "$resources/Assets/Kitten" "${titles[@]}" > "$work/PetTitles.swift"
swiftc "${flags[@]}" -emit-localized-strings -emit-localized-strings-path "$work/keys" \
  -emit-module -module-name iLand -emit-module-path "$work/iLand.swiftmodule" NativeMenu/*.swift "$work/PetTitles.swift"
if [[ "$1" == --sync ]]; then
  xcrun xcstringstool sync "$catalog" --stringsdata "$work/keys/"*.stringsdata
fi
swiftc "${flags[@]}" NativeMenu/Localization.swift scripts/CheckLocalizations.swift -o "$work/check"
"$work/check" "$resources" "$work/keys" "${destination:-}" "$work/Localizable.xcstrings"
if [[ "$1" == --compile ]]; then
  xcrun xcstringstool compile "$work/Localizable.xcstrings" --output-directory "$destination" --serialization-format binary
  mkdir -p "$destination/Kitten"
  cp "$resources"/Assets/Kitten/{layers.png,catalog.json} "$destination/Kitten/"
fi
