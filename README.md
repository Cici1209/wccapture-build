# wccapture-build

构建 WTIniSkin（微信输入法 .ini 皮肤支持）钩子。产物沿用 `WCCapture.dylib` 名（release 附件）。

- `build.sh`：clang -arch arm64 -arch arm64e … GMCrack.m → WCCapture.dylib
- `GMCrack.m`：当前为 WTIniSkin v3（App 内皮肤库 + ZIP 直导入 + App Group 动态获取 + WBINIParser 路径重定向）

rebuild trigger 12
