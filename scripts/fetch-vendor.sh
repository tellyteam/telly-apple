#!/bin/sh
# Fetches the code telly builds with but doesn't keep in git, each checked against its published
# checksum:
# - VLCKit (LGPL-2.1), from VideoLAN's official mirror. For MKV, AVI and raw MPEG-TS, which Apple's
#   player can't open. VLCKit 4 for iPhone and iPad, in Vendor/VLCKit4 (4.0.0-b1; the checksum is in
#   VLCKit's own Package.swift at that tag), and VLCKit 3 for Mac (the checksum is in the podspec).
# - Sparkle (MIT), the Mac app's updater, from its GitHub release (the checksum is GitHub's), with
#   the tools that sign releases (generate_keys, sign_update) in Vendor/sparkle-bin.
set -eu
cd "$(dirname "$0")/.."
mkdir -p Vendor

# fetch NAME URL SHA256 DIR_IN_ARCHIVE
fetch() {
  if [ -d "Vendor/$1.xcframework" ]; then echo "$1 is already in Vendor/"; return; fi
  tmp=$(mktemp -d)
  curl -fSL -o "$tmp/vlckit.tar.xz" "$2"
  echo "$3  $tmp/vlckit.tar.xz" | shasum -a 256 -c -
  tar -xf "$tmp/vlckit.tar.xz" -C "$tmp"
  mv "$tmp/$4/$1.xcframework" Vendor/
  cp "$tmp/$4/COPYING.txt" "Vendor/$1-COPYING.txt"
  rm -rf "$tmp"
  echo "$1 is in Vendor/"
}

fetch VLCKit https://download.videolan.org/pub/cocoapods/prod/VLCKit-3.7.3-319ed2c0-79128878.tar.xz \
  019afdae4e2e2d0f3ac325fac8f7ba0af25dca70b9d157df7d60db88e0be8e5d "VLCKit - binary package"

# One 870 MB zip for all of Apple's platforms: only the iPhone and iPad parts are kept.
if [ -d Vendor/VLCKit4/VLCKit.xcframework ]; then
  echo "VLCKit 4 is already in Vendor/"
else
  tmp=$(mktemp -d)
  curl -fSL -o "$tmp/vlckit.zip" https://download.videolan.org/pub/cocoapods/prod/VLCKit-4.0-20261217-1231.zip
  echo "e591ce378ebcb8ee3f8d1317b880cfd9aa40d52a5572a1cf322c8b90de681270  $tmp/vlckit.zip" | shasum -a 256 -c -
  unzip -q "$tmp/vlckit.zip" COPYING.txt 'VLCKit.xcframework/ios-arm64/VLCKit.framework/*' \
    'VLCKit.xcframework/ios-arm64_x86_64-simulator/VLCKit.framework/*' -d "$tmp"
  mkdir -p Vendor/VLCKit4
  xcodebuild -create-xcframework -output Vendor/VLCKit4/VLCKit.xcframework \
    -framework "$tmp/VLCKit.xcframework/ios-arm64/VLCKit.framework" \
    -framework "$tmp/VLCKit.xcframework/ios-arm64_x86_64-simulator/VLCKit.framework"
  cp "$tmp/COPYING.txt" Vendor/VLCKit4-COPYING.txt
  rm -rf "$tmp"
  echo "VLCKit 4 is in Vendor/"
fi

if [ -d Vendor/Sparkle.framework ]; then
  echo "Sparkle is already in Vendor/"
else
  tmp=$(mktemp -d)
  curl -fSL -o "$tmp/sparkle.tar.xz" https://github.com/sparkle-project/Sparkle/releases/download/2.10.0/Sparkle-2.10.0.tar.xz
  echo "c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c  $tmp/sparkle.tar.xz" | shasum -a 256 -c -
  tar -xf "$tmp/sparkle.tar.xz" -C "$tmp"
  mv "$tmp/Sparkle.framework" Vendor/
  mv "$tmp/bin" Vendor/sparkle-bin
  cp "$tmp/LICENSE" Vendor/Sparkle-LICENSE.txt
  rm -rf "$tmp"
  echo "Sparkle is in Vendor/"
fi
