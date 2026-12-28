// GMCrack.m — GIF Master 广告链路诊断钩子（Flutter MethodChannel 记录）
// 注入后：通道名 / 方法 / 参数 → <Documents>/gmcrack.jsonl；启动 3 秒后弹窗（复制 / 分享 / 清空）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *GMLogPath(void) {
    static NSString *path;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (docs.length == 0) docs = NSTemporaryDirectory();
        path = [docs stringByAppendingPathComponent:@"gmcrack.jsonl"];
    });
    return path;
}

static NSObject *GMLock(void) {
    static NSObject *o;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ o = [NSObject new]; });
    return o;
}

static void GMLogLine(NSString *line) {
    if (line.length == 0) return;
    @synchronized (GMLock()) {
        NSString *p = GMLogPath();
        NSFileManager *fm = [NSFileManager defaultManager];
        if (![fm fileExistsAtPath:p]) [fm createFileAtPath:p contents:nil attributes:nil];
        NSFileHandle *fh = [NSFileHandle fileHandleForWritingAtPath:p];
        if (!fh) return;
        @try {
            [fh seekToEndOfFile];
            [fh writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
            [fh writeData:[@"\n" dataUsingEncoding:NSUTF8StringEncoding]];
            [fh closeFile];
        } @catch (NSException *e) {}
    }
}

static void GMEmit(NSDictionary *event) {
    NSData *json = [NSJSONSerialization dataWithJSONObject:event options:0 error:nil];
    if (!json) return;
    NSString *line = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    if (line) GMLogLine(line);
}

static NSString *GMStringify(id obj) {
    if (!obj) return @"";
    if ([obj isKindOfClass:[NSString class]]) return obj;
    @try {
        NSData *d = [NSJSONSerialization dataWithJSONObject:obj options:0 error:nil];
        if (d) {
            NSString *s = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
            if (s) return s;
        }
    } @catch (NSException *e) {}
    @try { return [obj description]; } @catch (NSException *e) { return @"?"; }
}

static char GMChanKey;

static void GMLogChannel(NSString *kind, NSString *name, NSString *method, id args) {
    if (name.length == 0) return;
    NSString *low = name.lowercaseString;
    if (!([low containsString:@"gif_master"] || [low containsString:@"reward"] || [low containsString:@"ad"])) return;
    GMEmit(@{@"t": @([[NSDate date] timeIntervalSince1970]),
             @"type": @"mcall",
             @"kind": kind,
             @"channel": name,
             @"method": method ?: @"",
             @"args": GMStringify(args)});
}

typedef void (^GMMethodHandler)(id, id);

static void (*GM_orig_setHandler)(id, SEL, id);
static void (*GM_orig_invoke1)(id, SEL, NSString*, id);
static void (*GM_orig_invoke2)(id, SEL, NSString*, id, id);
static id (*GM_orig_init3)(id, SEL, NSString*, id, id);
static id (*GM_orig_init4)(id, SEL, NSString*, id, id, id);

static void GM_hook_setHandler(id self, SEL _cmd, id handler) {
    NSString *name = objc_getAssociatedObject(self, &GMChanKey) ?: @"";
    id wrapped = handler;
    if (handler) {
        wrapped = ^(id call, id result) {
            NSString *m = @"";
            id args = nil;
            @try {
                m = [call valueForKey:@"method"] ?: @"";
                args = [call valueForKey:@"arguments"];
            } @catch (NSException *e) {}
            GMLogChannel(@"dart->native", name, m, args);
            ((GMMethodHandler)handler)(call, result);
        };
    }
    GM_orig_setHandler(self, _cmd, wrapped);
}

static void GM_hook_invoke1(id self, SEL _cmd, NSString *method, id arguments) {
    NSString *name = objc_getAssociatedObject(self, &GMChanKey) ?: @"";
    GMLogChannel(@"native->dart", name, method, arguments);
    GM_orig_invoke1(self, _cmd, method, arguments);
}

static void GM_hook_invoke2(id self, SEL _cmd, NSString *method, id arguments, id result) {
    NSString *name = objc_getAssociatedObject(self, &GMChanKey) ?: @"";
    GMLogChannel(@"native->dart", name, method, arguments);
    GM_orig_invoke2(self, _cmd, method, arguments, result);
}

static id GM_hook_init3(id self, SEL _cmd, NSString *name, id messenger, id codec) {
    id r = GM_orig_init3(self, _cmd, name, messenger, codec);
    if (r) objc_setAssociatedObject(r, &GMChanKey, name ?: @"", OBJC_ASSOCIATION_COPY_NONATOMIC);
    return r;
}

static id GM_hook_init4(id self, SEL _cmd, NSString *name, id messenger, id codec, id taskQueue) {
    id r = GM_orig_init4(self, _cmd, name, messenger, codec, taskQueue);
    if (r) objc_setAssociatedObject(r, &GMChanKey, name ?: @"", OBJC_ASSOCIATION_COPY_NONATOMIC);
    return r;
}

static void GMInstallChannelHooks(void) {
    Class c = NSClassFromString(@"FlutterMethodChannel");
    if (!c) return;
    Method m;
    m = class_getInstanceMethod(c, NSSelectorFromString(@"initWithName:binaryMessenger:codec:"));
    if (m) { GM_orig_init3 = (void *)method_getImplementation(m); method_setImplementation(m, (IMP)GM_hook_init3); }
    m = class_getInstanceMethod(c, NSSelectorFromString(@"initWithName:binaryMessenger:codec:taskQueue:"));
    if (m) { GM_orig_init4 = (void *)method_getImplementation(m); method_setImplementation(m, (IMP)GM_hook_init4); }
    m = class_getInstanceMethod(c, NSSelectorFromString(@"setMethodCallHandler:"));
    if (m) { GM_orig_setHandler = (void *)method_getImplementation(m); method_setImplementation(m, (IMP)GM_hook_setHandler); }
    m = class_getInstanceMethod(c, NSSelectorFromString(@"invokeMethod:arguments:"));
    if (m) { GM_orig_invoke1 = (void *)method_getImplementation(m); method_setImplementation(m, (IMP)GM_hook_invoke1); }
    m = class_getInstanceMethod(c, NSSelectorFromString(@"invokeMethod:arguments:result:"));
    if (m) { GM_orig_invoke2 = (void *)method_getImplementation(m); method_setImplementation(m, (IMP)GM_hook_invoke2); }
}

static void GMDumpPrefs(void) {
    NSDictionary *d = [[NSUserDefaults standardUserDefaults] dictionaryRepresentation];
    if (![d isKindOfClass:[NSDictionary class]]) return;
    NSMutableDictionary *kv = [NSMutableDictionary dictionary];
    for (id k in d) {
        if (![k isKindOfClass:[NSString class]]) continue;
        NSString *ks = (NSString *)k;
        NSString *low = ks.lowercaseString;
        if ([ks hasPrefix:@"flutter."] || [low containsString:@"watch"] || [low containsString:@"vip"] || [low containsString:@"ad_"]) {
            @try { kv[ks] = GMStringify(d[k]); } @catch (NSException *e) {}
        }
    }
    GMEmit(@{@"t": @([[NSDate date] timeIntervalSince1970]), @"type": @"prefs", @"data": kv});
}

static UIViewController *GMTopViewController(void) {
    UIWindow *key = nil;
    for (UIWindow *w in UIApplication.sharedApplication.windows) {
        if (w.isKeyWindow) { key = w; break; }
    }
    if (!key) key = UIApplication.sharedApplication.windows.firstObject;
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}

static void GMPromptExport(void) {
    NSString *path = GMLogPath();
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
    if (size == 0) return;
    NSString *lastKey = @"gmcrack.lastexportsize";
    unsigned long long last = (unsigned long long)[[NSUserDefaults standardUserDefaults] integerForKey:lastKey];
    if (last == size) return;
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)size forKey:lastKey];
    [[NSUserDefaults standardUserDefaults] synchronize];
    UIViewController *top = GMTopViewController();
    if (!top) return;
    NSString *msg = [NSString stringWithFormat:@"%llu 字节\n%@", size, path];
    UIAlertController *ac = [UIAlertController alertControllerWithTitle:@"GMCrack" message:msg preferredStyle:UIAlertControllerStyleAlert];
    [ac addAction:[UIAlertAction actionWithTitle:@"复制全部" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:nil];
        if (text) UIPasteboard.generalPasteboard.string = text;
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"分享日志文件" style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIActivityViewController *av = [[UIActivityViewController alloc] initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
        UIViewController *t = GMTopViewController();
        if (t) [t presentViewController:av animated:YES completion:nil];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"清空" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
        [[NSUserDefaults standardUserDefaults] setInteger:0 forKey:lastKey];
    }]];
    [ac addAction:[UIAlertAction actionWithTitle:@"关闭" style:UIAlertActionStyleCancel handler:nil]];
    [top presentViewController:ac animated:YES completion:nil];
}

__attribute__((constructor)) static void GMCrackInit(void) {
    GMInstallChannelHooks();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        GMDumpPrefs();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        GMPromptExport();
    });
}
