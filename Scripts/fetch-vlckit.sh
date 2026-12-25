#!/bin/bash
# Downloads VideoLAN's official MobileVLCKit build into Vendor/.
set -euo pipefail
cd "$(dirname "$0")/.."
NAME=MobileVLCKit-3.7.5-a213fd11-6de05adc.tar.xz
SHA256=a76f7a6cfcde4209b56f943e6e18400659d8a7a93ff482f8b1d059468d11e6be
[ -d Vendor/MobileVLCKit.xcframework ] && { echo "VLCKit already present"; exit 0; }
mkdir -p Vendor && cd Vendor
curl -fsSL --retry 3 -o vlckit.tar.xz "https://download.videolan.org/pub/cocoapods/prod/$NAME"
ACTUAL=$(shasum -a 256 vlckit.tar.xz | cut -d' ' -f1)
echo "sha256 $ACTUAL"
if [ "$ACTUAL" != "$SHA256" ]; then echo "Checksum mismatch, refusing to use this file"; rm vlckit.tar.xz; exit 1; fi
tar xJf vlckit.tar.xz
FOUND=$(find . -name MobileVLCKit.xcframework -type d | head -1)
[ "$FOUND" = ./MobileVLCKit.xcframework ] || mv "$FOUND" .
find . -name 'COPYING*' -exec cp {} ./VLCKit-LICENSE.txt \; 2>/dev/null || true
rm vlckit.tar.xz
ls MobileVLCKit.xcframework
