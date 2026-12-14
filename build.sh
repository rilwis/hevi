#!/bin/sh
# Build Hevi.app (ad-hoc signed). Usage: ./build.sh
set -e
cd "$(dirname "$0")"

# Some Command Line Tools installs keep a stale module.modulemap that clashes with bridging.modulemap
# ("redefinition of module 'SwiftBridging'"). Hide it instead of needing sudo.
CLT=/Library/Developer/CommandLineTools/usr/include/swift
FLAGS=""
if [ -f "$CLT/module.modulemap" ] && [ -f "$CLT/bridging.modulemap" ]; then
  mkdir -p .build
  : > .build/empty.modulemap
  printf '{"version":0,"roots":[{"type":"file","name":"%s/module.modulemap","external-contents":"%s/.build/empty.modulemap"}]}' "$CLT" "$(pwd)" > .build/overlay.yaml
  FLAGS="-vfsoverlay .build/overlay.yaml -Xcc -ivfsoverlay -Xcc .build/overlay.yaml"
fi

rm -rf Hevi.app
mkdir -p Hevi.app/Contents/MacOS
for arch in arm64 x86_64; do  # universal: Apple Silicon + Intel
  swiftc -O -target $arch-apple-macosx13.0 $FLAGS Sources/hevi/*.swift -o .build/hevi-$arch
done
lipo -create .build/hevi-arm64 .build/hevi-x86_64 -output Hevi.app/Contents/MacOS/hevi
Hevi.app/Contents/MacOS/hevi --selftest
cp Info.plist Hevi.app/Contents/
mkdir -p Hevi.app/Contents/Resources
cp Resources/AppIcon.icns Hevi.app/Contents/Resources/
# shortcut: ad-hoc signature changes every build, so macOS may ask for Accessibility again; use a self-signed cert if that gets annoying.
codesign --force --sign - Hevi.app
rm -f Hevi.zip
ditto -c -k --keepParent Hevi.app Hevi.zip
echo "Built $(pwd)/Hevi.app and Hevi.zip"
