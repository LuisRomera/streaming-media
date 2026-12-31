#!/usr/bin/env bash
# Puts the installers together, each with a name that says what it is for.
#   names.sh FOLDER_OF_THE_ARTIFACTS SIGNED_APK RESULT
set -euo pipefail
from=$1 apk=$2 to=$3
mkdir -p "$to"

put() { # artifact, extension, name
  local found
  found=$(find "$from/$1" -type f -name "*.$2")
  if [ -z "$found" ] || [ "$(wc -l <<<"$found")" -ne 1 ]; then
    echo "::error::One .$2 was expected in $1, and there is: ${found:-none}"
    exit 1
  fi
  cp "$found" "$to/$3"
}
put Windows exe Streaming-Media-Windows.exe
put macOS-Apple dmg Streaming-Media-macOS-Apple-Silicon.dmg
put macOS-Intel dmg Streaming-Media-macOS-Intel.dmg
put Linux deb Streaming-Media-Linux-x64.deb
put Linux rpm Streaming-Media-Linux-x64.rpm
put Linux AppImage Streaming-Media-Linux-x64.AppImage
put Linux-ARM deb Streaming-Media-Linux-ARM64.deb
put Linux-ARM rpm Streaming-Media-Linux-ARM64.rpm
put Televisions ipk Streaming-Media-LG.ipk
put Televisions wgt Streaming-Media-Samsung-unsigned.wgt
cp "$apk" "$to/Streaming-Media-Android.apk"
cd "$to"
sha256sum -- * > ../SHA256SUMS.txt
mv ../SHA256SUMS.txt .
ls -l
