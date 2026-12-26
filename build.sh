#!/bin/sh
# 没有 Theos 时用：在装了 Xcode 命令行工具（有 iphoneos SDK）的 Mac 上跑
set -e
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
clang -arch arm64 -arch arm64e -miphoneos-version-min=15.0 \
  -isysroot "$SDK" -fobjc-arc -dynamiclib \
  -framework Foundation -framework UIKit -framework Security -lz \
  -install_name @executable_path/Frameworks/WCCapture.dylib \
  -o WCCapture.dylib WCCapture.m
codesign -f -s - WCCapture.dylib
echo "built WCCapture.dylib"
