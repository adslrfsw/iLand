#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h:h}"
source scripts/app-build.zsh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
setopt extendedglob
flags=("${iland_swift_flags[@]}" "${iland_product_flags[@]}")
case ${1:-} in
  --app)
    pid=$(pgrep -f '^/Applications/iLand( Community)?[.]app/Contents/MacOS/iLand( |$)' || true)
    [[ "$pid" == <1-> ]] || { echo '请先运行一个安装版 iLand。' >&2; exit 1; }
    swiftc "${flags[@]}" -D MEASURE_INSTALLED Tests/Performance/main.swift -o "$work/check"
    "$work/check" "$pid" "${2:-100}"
    ;;
  --suite|'')
    ./scripts/localize.command --compile "$work"
    swiftc "${flags[@]}" NativeMenu/*.swift~NativeMenu/main.swift \
      Tests/MenuRecovery/RecordingPolicy.swift Tests/Performance/main.swift -o "$work/check"
    "$work/check" "${2:-8}" "${3:-20}"
    ;;
  --audio)
    swiftc "${flags[@]}" NativeMenu/{Preferences,AudioObservation,Playback}.swift \
      Tests/Performance/AudioCheck.swift -parse-as-library -o "$work/check"
    "$work/check"
    ;;
  *) echo "用法: $0 [--app [秒数] | --suite [每项秒数] [开合次数] | --audio]" >&2; exit 1 ;;
esac
