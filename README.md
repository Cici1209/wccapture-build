# wccapture-build

构建 WeTypeSkin 0.7.28 液态玻璃修补版（Keyboard dylib），产物沿用 `WCCapture.dylib` 名（release 附件）。

- `build.sh`：下载打过补丁的源码（base64 临时站）→ clang -arch arm64 编 `WeTypeSkin-Keyboard` → 改名 `WCCapture.dylib`

rebuild trigger 15
