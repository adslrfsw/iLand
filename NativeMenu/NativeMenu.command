#!/bin/zsh
set -eu
cd "${0:A:h}"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
../scripts/localize.command --compile "$work"
adapter=$(zsh BuildMedia.command) || echo "媒体组件暂不可用，继续启动菜单栏"
swiftc -swift-version 6 ./*.swift \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker Info.plist \
  -o "$work/iLand"
# Parse the exit before waiting so a live edit cannot append commands to this run.
{
  "$work/iLand" "$adapter"
  exit $?
}
