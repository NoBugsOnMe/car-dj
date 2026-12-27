#!/bin/bash
# XcodeGen and ldid as their projects publish them, pinned by checksum. (Homebrew has no ready-made XcodeGen for Intel
# Macs and would spend ten minutes compiling it.)
set -euo pipefail
mkdir -p "$HOME/tools"
cd "$HOME/tools"

get() { # address, file, sha256
  curl -fsSL --retry 4 -o "$2" "$1"
  echo "$3  $2" | shasum -a 256 -c -
}

get https://github.com/yonaskolb/XcodeGen/releases/download/2.49.1/xcodegen.zip xcodegen.zip \
  85a9fc411a8d0c1679093b9cd56f6cc4d6b360758eb8a0819cc730e10730f63b
unzip -qo xcodegen.zip

ldid=https://github.com/ProcursusTeam/ldid/releases/download/v2.1.5-procursus8
if [ "$(uname -m)" = arm64 ]; then
  get $ldid/ldid_macosx_arm64 ldid 99b8c3052c188184e259b9c512f8ceb7c40ca89e44c99bb96b38c4bd635ff4df
else
  get $ldid/ldid_macosx_x86_64 ldid d15baf446b7908b202210f3d852e8ba794c6fba4d7f83fe55f9db89b2a2ff9f6
fi
chmod +x ldid xcodegen/bin/xcodegen
printf '%s\n' "$HOME/tools" "$HOME/tools/xcodegen/bin" >> "$GITHUB_PATH"
