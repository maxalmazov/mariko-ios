#!/bin/bash
# Installs XcodeGen from its prebuilt release (seconds) instead of Homebrew, which on Intel runners
# builds it from source (about 8 minutes). Falls back to Homebrew if the download fails.
set -e
version="${XCODEGEN_VERSION:-2.46.0}"
dest="${1:-$HOME/.xcodegen}"
if [ -x "$dest/bin/xcodegen" ]; then
  echo "XcodeGen already in $dest"
  exit 0
fi
tmp=$(mktemp -d)
if curl -fsSL "https://github.com/yonaskolb/XcodeGen/releases/download/${version}/xcodegen.zip" -o "$tmp/xcodegen.zip"; then
  unzip -q "$tmp/xcodegen.zip" -d "$tmp"
  rm -rf "$dest"
  mv "$tmp/xcodegen" "$dest"
else
  echo "Prebuilt XcodeGen ${version} not available, using Homebrew"
  brew install xcodegen
  mkdir -p "$dest/bin"
  ln -sf "$(command -v xcodegen)" "$dest/bin/xcodegen"
fi
"$dest/bin/xcodegen" --version
