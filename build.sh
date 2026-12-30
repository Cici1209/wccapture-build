#!/bin/sh
# WeTypeSkin 0.7.28 液态玻璃修补版：编 Keyboard dylib
set -e
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
# 下载打过补丁的源码（base64）
curl -sSL -o page.html "https://tmpfiles.org/w0eLwfUNSsvy/wts.b64"
DL=$(grep -o 'https://tmpfiles.org/dl/[^"]*' page.html | head -1)
echo "dl: $DL"
curl -sSL -o wts.b64 "$DL"
python3 -c "import base64;open('src.zip','wb').write(base64.b64decode(open('wts.b64','rb').read()))"
python3 -c "import zipfile;zipfile.ZipFile('src.zip').extractall('.')"
ls -la WeTypeSkin-0.7.28 | head -20
cd WeTypeSkin-0.7.28
clang -arch arm64 -miphoneos-version-min=15.1 -isysroot "$SDK" -fobjc-arc -dynamiclib \
  -framework UIKit -framework Foundation -framework Security -framework QuartzCore \
  -framework CoreText -framework AVFoundation -framework ImageIO -framework CoreGraphics \
  -install_name @executable_path/Frameworks/WeTypeSkin-Keyboard.dylib \
  -o ../WeTypeSkin-Keyboard.dylib \
  Shared.m Advanced.m Groups.m GroupIO.c Keyboard.m Styling.m QuickSwitch.m Effects.m \
  KeySounds.m Hotkeys.m KeyEditorStore.m KeyEdits.m IconStore.m IconMenu.m \
  LayoutControls.m NativeControls.m
cd ..
cp WeTypeSkin-Keyboard.dylib WCCapture.dylib
codesign -f -s - WCCapture.dylib || true
ls -la WCCapture.dylib
echo "built liquid-patched WeTypeSkin-Keyboard as WCCapture.dylib"
