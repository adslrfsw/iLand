#!/bin/zsh
# Build the pinned BSD-3-Clause adapter locally without requiring CMake.
set -eu
cd "${0:A:h}"
version=0.9.1
target="$PWD/.build/mediaremote-$version-$(uname -m)${MACOSX_DEPLOYMENT_TARGET:+-$MACOSX_DEPLOYMENT_TARGET}"
echo "$target"
[[ -f "$target/MediaRemoteAdapter.framework/MediaRemoteAdapter" ]] && exit 0
mkdir -p .build
stage=$(mktemp -d "$PWD/.build/media.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
cd "$stage"
curl --fail --silent --show-error --location --max-time 35 \
  "https://codeload.github.com/ungive/mediaremote-adapter/tar.gz/refs/tags/v$version" -o source.tgz
echo 'f8f5e10fe179740d33fe5f70742e8fd042a2879241877e750be6c74c13a0e385  source.tgz' | shasum -a 256 -c - >/dev/null
tar -xzf source.tgz
cd "mediaremote-adapter-$version"
mkdir -p out/MediaRemoteAdapter.framework
cp LICENSE bin/mediaremote-adapter.pl out/
xcrun clang -fobjc-arc -O2 -dynamiclib -Iinclude -Isrc src/{adapter,private,utility}/*.m \
  -framework Foundation -framework AppKit -framework UniformTypeIdentifiers \
  -o out/MediaRemoteAdapter.framework/MediaRemoteAdapter
mv out "$target"
