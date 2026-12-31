#!/bin/zsh
# Only --sync updates the source catalog. Builds validate it without rewriting it.
set -euo pipefail
case "${1:-}:$#" in
  --sync:1|--check:1) ;;
  --compile:2) destination=${2:A} ;;
  *) echo "用法: $0 --sync | --check | --compile <资源目录>" >&2; exit 1 ;;
esac
cd "${0:A:h:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
catalog=NativeMenu/Localizable.xcstrings
flags=(-swift-version 6 -warnings-as-errors)
mkdir "$work/keys"
swiftc "${flags[@]}" NativeMenu/PetAssets.swift scripts/CheckPetAssets.swift -o "$work/check-pets"
"$work/check-pets" > "$work/PetTitles.swift"
swiftc "${flags[@]}" -emit-localized-strings -emit-localized-strings-path "$work/keys" \
  -emit-module -module-name iLand -emit-module-path "$work/iLand.swiftmodule" NativeMenu/*.swift "$work/PetTitles.swift"
if [[ "$1" == --sync ]]; then
  xcrun xcstringstool sync "$catalog" --stringsdata "$work/keys/"*.stringsdata
fi
swiftc "${flags[@]}" NativeMenu/Localization.swift scripts/CheckLocalizations.swift -o "$work/check"
"$work/check" "$catalog" "$work/keys" "${destination:-}"
if [[ "$1" == --compile ]]; then
  xcrun xcstringstool compile "$catalog" --output-directory "$destination" --serialization-format binary
  mkdir -p "$destination/Kitten"
  cp NativeMenu/Assets/Kitten/{layers.png,catalog.json} "$destination/Kitten/"
fi
