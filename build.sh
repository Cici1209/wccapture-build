#!/bin/sh
# WeTypeSkin 0.7.28 液态玻璃修补版 v2（液态下不铺垫色，让 UIGlassEffect 透出后面）：编 Keyboard + Panel
set -e
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
curl -sSL -o page.html "https://tmpfiles.org/wreUwiHdFvom/wts2.b64"
DL=$(grep -o 'https://tmpfiles.org/dl/[^"]*' page.html | head -1)
echo "dl: $DL"
curl -sSL -o wts.b64 "$DL"
python3 -c "import base64;open('src.zip','wb').write(base64.b64decode(open('wts.b64','rb').read()))"
python3 -c "import zipfile;zipfile.ZipFile('src.zip').extractall('.')"
cd WeTypeSkin-0.7.28
clang -arch arm64 -miphoneos-version-min=15.1 -isysroot "$SDK" -fobjc-arc -dynamiclib \
  -framework UIKit -framework Foundation -framework Security -framework QuartzCore \
  -framework CoreText -framework AVFoundation -framework ImageIO -framework CoreGraphics \
  -install_name @executable_path/Frameworks/WeTypeSkin-Keyboard.dylib \
  -o ../WeTypeSkin-Keyboard.dylib \
  Shared.m Advanced.m Groups.m GroupIO.c Keyboard.m Styling.m QuickSwitch.m Effects.m \
  KeySounds.m Hotkeys.m KeyEditorStore.m KeyEdits.m IconStore.m IconMenu.m \
  LayoutControls.m NativeControls.m
clang -arch arm64 -miphoneos-version-min=15.1 -isysroot "$SDK" -fobjc-arc -dynamiclib \
  -framework WebKit -framework PhotosUI -framework UIKit -framework Foundation -framework Security \
  -framework UniformTypeIdentifiers -framework ImageIO -framework CoreGraphics -framework QuartzCore \
  -framework AVFoundation -framework CoreText -lz \
  -install_name @executable_path/Frameworks/WeTypeSkin-Panel.dylib \
  -o ../WeTypeSkin-Panel.dylib \
  ThemeMaker.m Shared.m Advanced.m Groups.m GroupIO.c ThemeGroups.c Zip.m ForeignTheme.m \
  Appearance.m Panel.m KeyEditorStore.m KeyEditorPanel.m IconStore.m IconPanel.m AdvancedPanel.m \
  Export.m LayoutControls.m StudioUI.m LayoutPanel.m Backup.m
cd ..
ls -la WeTypeSkin-Keyboard.dylib WeTypeSkin-Panel.dylib
tar czf WCCapture.dylib WeTypeSkin-Keyboard.dylib WeTypeSkin-Panel.dylib
ls -la WCCapture.dylib
echo "built liquid-patched WeTypeSkin v2 (tar)"
