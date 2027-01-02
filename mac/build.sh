#!/bin/zsh
# ./build.sh        builds ../dist/Hevi.app
# ./build.sh test   runs the tests
# ./build.sh dmg    builds the app, then .build/Hevi.dmg, used to download and to update
set -euo pipefail
cd "${0:A:h}"
export MACOSX_DEPLOYMENT_TARGET=13.0
mkdir -p .build ../dist

flags=(-swift-version 5)
# A leftover file from an old Command Line Tools install breaks `import Foundation`.
# Hide it from the compiler instead of touching the system.
dir=/Library/Developer/CommandLineTools/usr/include/swift
if [[ -f $dir/module.modulemap && -f $dir/bridging.modulemap ]]; then
  : > .build/empty.modulemap
  print -r -- "{\"version\":0,\"case-sensitive\":false,\"roots\":[{\"type\":\"file\",\"name\":\"$dir/module.modulemap\",\"external-contents\":\"$PWD/.build/empty.modulemap\"}]}" > .build/overlay.yaml
  flags+=(-vfsoverlay .build/overlay.yaml -Xcc -ivfsoverlay -Xcc .build/overlay.yaml)
fi

# TinyASR, the speech recognition that runs on this Mac.
../shared/tinyasr.sh
tinyasr=../shared/tinyasr
library=$tinyasr/target/aarch64-apple-darwin/release/libtinyasr.a
if [[ ! -f $library ]]; then
  rustup target add aarch64-apple-darwin
  cargo build --quiet --release --features c-api --manifest-path $tinyasr/Cargo.toml --target aarch64-apple-darwin
fi
flags+=(-import-objc-header Sources/Core/Bridge.h -Xcc -I$tinyasr/include)

if [[ ${1:-} == test ]]; then
  swiftc $flags -O Sources/Core/*.swift Tests/main.swift $library -o .build/tests
  exec .build/tests
fi

if [[ ! -f Resources/AppIcon.icns || ! -f ../win/icon.ico || ! -f ../win/icons/ready.ico ]]; then
  swiftc $flags -parse-as-library ../shared/icon/icon.swift -o .build/icon
  .build/icon Resources/AppIcon.icns ../win/icon.ico ../win/icons
fi

app=../dist/Hevi.app
out=$app/Contents
rm -rf $app
mkdir -p $out/{MacOS,Resources}
# Apple Silicon only: an Intel version would double the size.
swiftc $flags -target arm64-apple-macosx13.0 -Osize -wmo -Xlinker -dead_strip Sources/*/*.swift $library -o $out/MacOS/Hevi
strip -x $out/MacOS/Hevi
cp Resources/Info.plist $out/
cp Resources/AppIcon.icns $out/Resources/

# A fixed self-signed certificate: updates are accepted only when signed with the same one,
# and macOS keeps folder permissions between versions. Back up .signing; it is never committed.
kc=${PWD:h}/.signing/hevi.keychain-db
if [[ ! -f $kc ]]; then
  mkdir -p ../.signing && chmod 700 ../.signing
  pass=$(uuidgen); (umask 077; print -r -- $pass > ../.signing/password)
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -subj "/CN=Hevi Local" \
    -keyout ../.signing/key.pem -out ../.signing/cert.pem \
    -config <(printf '[req]\ndistinguished_name=d\nx509_extensions=e\n[d]\n[e]\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=critical,codeSigning\nbasicConstraints=critical,CA:false\n') 2>/dev/null
  /usr/bin/openssl pkcs12 -export -inkey ../.signing/key.pem -in ../.signing/cert.pem -out ../.signing/id.p12 -passout pass:$pass
  security create-keychain -p $pass $kc
  security import ../.signing/id.p12 -k $kc -P $pass -T /usr/bin/codesign >/dev/null
  security set-key-partition-list -S apple-tool:,apple: -s -k $pass $kc >/dev/null
  rm ../.signing/key.pem ../.signing/id.p12
fi
security unlock-keychain -p "$(<../.signing/password)" $kc
hash=$(/usr/bin/openssl x509 -in ../.signing/cert.pem -noout -fingerprint -sha1 | cut -d= -f2 | tr -d :)
# codesign only sees keychains on the search list: add ours, then restore the list.
old=("${(@f)$(security list-keychains -d user | sed -E 's/^ *"(.*)"$/\1/')}")
trap 'security list-keychains -d user -s $old' EXIT
security list-keychains -d user -s $old $kc
codesign --force --sign $hash --keychain $kc $app
du -sh $app

if [[ ${1:-} == dmg ]]; then
  # Resources/dmg-window is the .DS_Store with the window size and the place of the two icons.
  rm -rf .build/dmg .build/Hevi.dmg
  mkdir .build/dmg
  ditto $app .build/dmg/Hevi.app
  ln -s /Applications .build/dmg/Applications
  cp Resources/dmg-window .build/dmg/.DS_Store
  hdiutil create -quiet -volname Hevi -srcfolder .build/dmg -fs HFS+ -format ULMO .build/Hevi.dmg
  ls -l .build/Hevi.dmg
fi
