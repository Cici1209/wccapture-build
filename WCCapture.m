// WCCapture.m
// 注入微信的轻量抓包 dylib：hook NSURLSession，把原生请求/响应写进
//   <WeChat Documents>/wccapture.jsonl（一行一个 JSON）
// v2: 启动 0.5s 后 dump keychain 里 LiquidUI 相关的条目（type=kx，含 data 的 base64）
// 启动约 3 秒后，若有新日志会弹窗：复制 / 分享（存文件或发微信）/ 清空。
//
// 只覆盖 App 进程内的 NSURLSession。H5 页面（WKWebView）的 fetch 走的是
// 独立进程，不在这个 hook 里 —— 那部分 Egern 已经能抓到。

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <zlib.h>
#import <Security/Security.h>

#pragma mark - 文件输出

static NSString *WCLogPath(void) {
    static NSString *path;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (docs.length == 0) docs = NSTemporaryDirectory();
        path = [docs stringByAppendingPathComponent:@"wccapture.jsonl"];
    });
    return path;
}

static NSObject *WCLock(void) {
    static NSObject *o;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ o = [NSObject new]; });
    return o;
}

static void WCWriteLine(NSString *line) {
    if (line.length == 0) return;
    @synchronized (WCLock()) {
        NSString *p = WCLogPath();
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:p]) [fm createFileAtPath:p contents:nil attributes:nil];
        NSError *szErr = nil;
        NSDictionary *attrs = [fm attributesOfItemAtPath:p error:&szErr];
        if ([attrs[NSFileSize] unsignedLongLongValue] > 64ULL * 1024 * 1024) {
            return; // 日志超过 64MB 就停写，等清空
        }
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:p];
        if (!fh) return;
        @try {
            [fh seekToEndOfFile];
            [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            [fh writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        } @catch (NSException *e) {
        }
    }
}

static void WCEmit(NSDictionary *event) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:event options:0 error:nil];
    if (!json) return;
    NSString *line = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    if (line) WCWriteLine(line);
}

#pragma mark - body 转文本

static NSData *WCGunzip(NSData *data) {
    if (data.length < 2) return nil;
    const uint8_t *bytes = data.bytes;
    if (bytes[0] != 0x1f || bytes[1] != 0x8b) return nil;
    z_stream strm;
    memset(&strm, 0, sizeof(strm));
    strm.next_in = (Bytef *)bytes;
    strm.avail_in = (uInt)data.length;
    if (inflateInit2(&strm, 16 + MAX_WBITS) != Z_OK) return nil;
    NSMutableData *out = [NSMutableData data];
    uint8_t buf[16384];
    int ret = Z_OK;
    while (ret == Z_OK) {
        strm.next_out = buf;
        strm.avail_out = (uInt)sizeof(buf);
        ret = inflate(&strm, Z_NO_FLUSH);
        if (ret != Z_OK && ret != Z_STREAM_END) break;
        [out appendBytes:buf length:sizeof(buf) - strm.avail_out];
        if (out.length > 8 * 1024 * 1024) break;
    }
    inflateEnd(&strm);
    return ret == Z_STREAM_END ? out : nil;
}

static NSString *WCBodyText(NSData *raw) {
    if (raw.length == 0) return nil;
    NSData *data = WCGunzip(raw) ?: raw;
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (text == nil) {
        return [NSString stringWithFormat:@"<binary %lu bytes>", (unsigned long)raw.length];
    }
    if (text.length > 12000) text = [text substringToIndex:12000];
    return text;
}

#pragma mark - 记录请求/响应

static void WCLogRequest(NSURLRequest *req) {
    if (req.URL.absoluteString.length == 0) return;
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"url"] = req.URL.absoluteString;
    d[@"method"] = req.HTTPMethod ?: @"GET";
    d[@"headers"] = req.allHTTPHeaderFields ?: @{};
    if (req.HTTPBody.length > 0) d[@"body"] = WCBodyText(req.HTTPBody) ?: @"";
    WCEmit(@{ @"t": @([[NSDate date] timeIntervalSince1970]), @"type": @"req", @"data": d });
}

static void WCLogResponse(NSURLRequest *req, NSData *data, NSURLResponse *resp, NSError *err) {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"url"] = req.URL.absoluteString ?: @"";
    if ([resp isKindOfClass:[NSHTTPURLResponse class]]) {
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)resp;
        d[@"status"] = @(http.statusCode);
        d[@"headers"] = http.allHeaderFields ?: @{};
    }
    if (data.length > 0) d[@"body"] = WCBodyText(data) ?: @"";
    if (err) d[@"error"] = err.localizedDescription ?: @"error";
    WCEmit(@{ @"t": @([[NSDate date] timeIntervalSince1970]), @"type": @"resp", @"data": d });
}

#pragma mark - hook

typedef id (*WCImp2)(id, SEL, id);
typedef id (*WCImp3)(id, SEL, id, id, id);
typedef id (*WCImp4)(id, SEL, id, id);   // (self, sel, arg, block)

static BOOL WCClassOwnsSelector(Class cls, SEL sel) {
    unsigned int count = 0;
    Method *list = class_copyMethodList(cls, &count);
    BOOL found = NO;
    for (unsigned int i = 0; i < count; i++) {
        if (method_getName(list[i]) == sel) { found = YES; break; }
    }
    if (list) free(list);
    return found;
}

static void WCInstallHooksOnClass(Class cls) {
    // dataTaskWithRequest:completionHandler:
    {
        SEL sel = @selector(dataTaskWithRequest:completionHandler:);
        if (WCClassOwnsSelector(cls, sel)) {
            Method m = class_getInstanceMethod(cls, sel);
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self_, NSURLRequest *req, void (^cb)(NSData *, NSURLResponse *, NSError *)) {
                WCLogRequest(req);
                if (!cb) return ((WCImp4)orig)(self_, sel, req, nil);
                void (^w)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *resp, NSError *err) {
                    WCLogResponse(req, data, resp, err);
                    cb(data, resp, err);
                };
                return ((WCImp4)orig)(self_, sel, req, w);
            }));
        }
    }
    // dataTaskWithRequest:
    {
        SEL sel = @selector(dataTaskWithRequest:);
        if (WCClassOwnsSelector(cls, sel)) {
            Method m = class_getInstanceMethod(cls, sel);
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self_, NSURLRequest *req) {
                WCLogRequest(req);
                return ((WCImp2)orig)(self_, sel, req);
            }));
        }
    }
    // dataTaskWithURL:completionHandler:
    {
        SEL sel = @selector(dataTaskWithURL:completionHandler:);
        if (WCClassOwnsSelector(cls, sel)) {
            Method m = class_getInstanceMethod(cls, sel);
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self_, NSURL *url, void (^cb)(NSData *, NSURLResponse *, NSError *)) {
                NSURLRequest *req = [NSURLRequest requestWithURL:url];
                WCLogRequest(req);
                if (!cb) return ((WCImp4)orig)(self_, sel, url, nil);
                void (^w)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *resp, NSError *err) {
                    WCLogResponse(req, data, resp, err);
                    cb(data, resp, err);
                };
                return ((WCImp4)orig)(self_, sel, url, w);
            }));
        }
    }
    // downloadTaskWithRequest:completionHandler:
    {
        SEL sel = @selector(downloadTaskWithRequest:completionHandler:);
        if (WCClassOwnsSelector(cls, sel)) {
            Method m = class_getInstanceMethod(cls, sel);
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self_, NSURLRequest *req, void (^cb)(NSURL *, NSURLResponse *, NSError *)) {
                WCLogRequest(req);
                if (!cb) return ((WCImp4)orig)(self_, sel, req, nil);
                void (^w)(NSURL *, NSURLResponse *, NSError *) = ^(NSURL *loc, NSURLResponse *resp, NSError *err) {
                    WCLogResponse(req, nil, resp, err);
                    cb(loc, resp, err);
                };
                return ((WCImp4)orig)(self_, sel, req, w);
            }));
        }
    }
    // uploadTaskWithRequest:fromData:completionHandler:
    {
        SEL sel = @selector(uploadTaskWithRequest:fromData:completionHandler:);
        if (WCClassOwnsSelector(cls, sel)) {
            Method m = class_getInstanceMethod(cls, sel);
            IMP orig = method_getImplementation(m);
            method_setImplementation(m, imp_implementationWithBlock(^id(id self_, NSURLRequest *req, NSData *payload, void (^cb)(NSData *, NSURLResponse *, NSError *)) {
                NSMutableURLRequest *mreq = [req mutableCopy];
                if (payload.length) mreq.HTTPBody = payload;
                WCLogRequest(mreq);
                if (!cb) return ((WCImp3)orig)(self_, sel, req, payload, nil);
                void (^w)(NSData *, NSURLResponse *, NSError *) = ^(NSData *data, NSURLResponse *resp, NSError *err) {
                    WCLogResponse(mreq, data, resp, err);
                    cb(data, resp, err);
                };
                return ((WCImp3)orig)(self_, sel, req, payload, w);
            }));
        }
    }
}

static void WCInstallHooks(void) {
    NSMutableArray *candidates = [NSMutableArray array];
    Class c1 = NSClassFromString(@"NSURLSession");
    if (c1) [candidates addObject:c1];
    Class c2 = NSClassFromString(@"__NSCFURLSession");
    if (c2 && c2 != c1) [candidates addObject:c2];
    for (Class cls in candidates) {
        WCInstallHooksOnClass(cls);
    }
}

#pragma mark - 读 keychain（LiquidUI 的 kx 私钥）

static void WCDumpKeychain(void) {
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    q[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
    q[(__bridge id)kSecReturnAttributes] = @YES;
    q[(__bridge id)kSecReturnData] = @YES;
    q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
    CFTypeRef result = NULL;
    OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &result);
    if (st != errSecSuccess || !result) {
        WCEmit(@{ @"t": @([[NSDate date] timeIntervalSince1970]), @"type": @"kx", @"data": @{ @"error": @(st) } });
        return;
    }
    NSArray *items = (__bridge_transfer NSArray *)result;
    for (NSDictionary *it in items) {
        if (![it isKindOfClass:[NSDictionary class]]) continue;
        NSString *svce = [it[(__bridge id)kSecAttrService] description] ?: @"";
        NSString *acct = [it[(__bridge id)kSecAttrAccount] description] ?: @"";
        NSString *low = [[svce stringByAppendingString:acct] lowercaseString];
        if (!([low containsString:@"liquidui"] || [low containsString:@"lui"]
              || [low containsString:@"store"] || [low containsString:@"kx"])) continue;
        NSData *d = it[(__bridge id)kSecValueData];
        NSString *b64 = d ? [d base64EncodedStringWithOptions:0] : @"";
        WCEmit(@{ @"t": @([[NSDate date] timeIntervalSince1970]), @"type": @"kx", @"data": @{ @"svce": svce, @"acct": acct, @"data": b64 } });
    }
}

#pragma mark - 启动弹窗（复制 / 分享 / 清空）

static UIViewController *WCTopViewController(void) {
    UIWindow *key = nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        if (w.isKeyWindow) { key = w; break; }
    }
    if (!key) key = UIApplication.sharedApplication.windows.firstObject;
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void WCPromptExport(void) {
    NSString *path = WCLogPath();
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
    if (size == 0) return;

    NSString *lastKey = @"wccapture.lastexportsize";
    unsigned long long last = (unsigned long long)[[NSUserDefaults standardUserDefaults] integerForKey:lastKey];
    if (last == size) return;
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)size forKey:lastKey];
    [[NSUserDefaults standardUserDefaults] synchronize];

    UIViewController *top = WCTopViewController();
    if (!top) return;

    NSString *msg = [NSString stringWithFormat:@"%llu 字节\n%@", size, path];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"WCCapture"
                                                                 message:msg
                                                          preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"复制全部" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (text) UIPasteboard.generalPasteboard.string = text;
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"分享日志文件" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIActivityViewController *av = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]]
                                                                        applicationActivities:nil];
        UIViewController *t = WCTopViewController();
        if (t) [t presentViewController:av animated:YES completion:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"清空" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        [[NSUserDefaults standardUserDefaults] setInteger:0 forKey:lastKey];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:ac animated:YES completion:nil];
}

__attribute__((constructor)) static void WCCaptureInit(void) {
    WCInstallHooks();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        WCDumpKeychain();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        WCPromptExport();
    });
}
