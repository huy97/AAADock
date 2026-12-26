#!/bin/bash
# ./build.sh                 build cho máy này rồi mở
# ./build.sh release 0.1.0   tạo dist/AAADock-0.1.0.zip để phát hành, không mở app
# Cần macOS 13+ và Xcode Command Line Tools.
set -euo pipefail
cd "$(dirname "$0")"
MODE=${1:-local}
VERSION=${2:-0.1.0}
if [ "$MODE" = release ]; then
  APP=dist/AAADock.app
  ARCHS="arm64 x86_64"
  # Ký ẩn danh: chứng chỉ cá nhân sẽ để lộ tên người build.
  IDENTITY=-
else
  APP=AAADock.app
  ARCHS=$(uname -m)
  # Ký bằng chứng chỉ cố định để macOS không hỏi lại quyền sau mỗi lần build.
  IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')
fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp AppIcon.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AAADock</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundleIdentifier</key><string>com.huylt.aaadock</string>
<key>CFBundleName</key><string>AAADock</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>$VERSION</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>LSUIElement</key><true/>
<key>UTExportedTypeDeclarations</key><array><dict>
<key>UTTypeIdentifier</key><string>com.huylt.aaadock.item</string>
<key>UTTypeDescription</key><string>AAADock item</string>
<key>UTTypeConformsTo</key><array><string>public.data</string></array>
</dict></array>
</dict></plist>
P
TEMP=$(mktemp -d)
BINARIES=()
for ARCH in $ARCHS; do
  swiftc -O -swift-version 5 -parse-as-library -module-name AAADock -target "$ARCH-apple-macos13.0" \
    -file-prefix-map "$PWD"=. ./*.swift -o "$TEMP/AAADock-$ARCH"
  BINARIES+=("$TEMP/AAADock-$ARCH")
done
lipo -create "${BINARIES[@]}" -output "$APP/Contents/MacOS/AAADock"
HELPER="$APP/Contents/Frameworks/NowPlayingHelper.dylib"
clang -dynamiclib -fobjc-arc -O2 -mmacosx-version-min=13.0 -arch arm64 -arch arm64e -arch x86_64 \
  -framework Foundation NowPlayingHelper.m -install_name @rpath/NowPlayingHelper.dylib -o "$HELPER"
codesign --force --sign "${IDENTITY:--}" "$HELPER"
codesign --force --sign "${IDENTITY:--}" "$APP"
if [ "$MODE" = release ]; then
  ditto -c -k --keepParent "$APP" "dist/AAADock-$VERSION.zip"
  shasum -a 256 "dist/AAADock-$VERSION.zip"
  exit
fi
pkill -x AAADock || true
sleep 0.5
open "$APP"
