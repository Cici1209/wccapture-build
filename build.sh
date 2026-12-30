#!/bin/sh
# 构建 WTIniSkin 钩子（产物沿用 WCCapture.dylib 名字，workflow 的 release 会自动上传）
# rebuild trigger 11
set -e
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
clang -arch arm64 -arch arm64e -miphoneos-version-min=15.0 \
  -isysroot "$SDK" -fobjc-arc -dynamiclib \
  -framework Foundation -framework UIKit -framework Security -lz \
  -install_name @executable_path/Frameworks/GMCrack.dylib \
  -o WCCapture.dylib GMCrack.m
codesign -f -s - WCCapture.dylib
echo "built GMCrack.dylib (release asset name: WCCapture.dylib)"
