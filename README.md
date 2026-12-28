# WCCapture —— 微信原生请求监控 dylib

注入微信后，把 App 进程内 `NSURLSession` 发出的请求/响应写进一个 JSONL 日志文件，
走完流程后重新打开微信就会弹窗，可以「复制全部」或「分享日志文件」。

## 编译

- GitHub Actions（本仓库 push 会自动跑 macOS runner，见 `.github/workflows/build.yml`），
  构建成功会发一个 release，附件是 `WCCapture.dylib`。
- 本地：`make`（Theos）或 `sh build.sh`（Xcode clang）

## 注入

跟 LiquidUI 一样注入到微信主可执行文件：

1. `WCCapture.dylib` 放进 `WeChat.app/Frameworks/`
2. 主可执行文件加一条 `LC_LOAD_DYLIB`：`@executable_path/Frameworks/WCCapture.dylib`
3. 重签、装回手机

## 用法

1. 打开微信，等 3 秒 —— 有日志会弹 **WCCapture** 窗
2. 去商城走「下载」流程
3. 微信划掉重开 → 弹窗 → 「分享日志文件」存到文件，或「复制全部」

<!-- build trigger: v6b re-queue 12 -->
