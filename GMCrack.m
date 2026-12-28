// GMCrack.m — GIF Master 广告链路
// v9: probe only exact-160-hex tokens once (set dedupe, cap 3), first-byte dispatch scan, more needles
// v8b: fix link (CFAbsoluteTimeGetCurrent instead of CACurrentMediaTime)
// v8: time-sliced single-pass scan (all needles per chunk), in-process API probe with fresh token
// v7: keep mem timer alive (static strong), scan RW regions only, memscan heartbeat
// v6b: 修复 iOS SDK 编译（去掉 mach_vm.h / mach_vm_read_overwrite → 用 vm_read_overwrite）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <Block.h>
#include <mach/mach.h>
#include <mach/vm_region.h>
#include <string.h>
#include <stdint.h>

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

static NSString *GMChannelName(id ch) {
    @try {
        id n = [ch valueForKey:@"name"];
        if ([n isKindOfClass:[NSString class]]) return (NSString *)n;
    } @catch (NSException *e) {}
    return @"";
}

static id GMAdSink = nil;
static NSInteger GMAdGeneration = 0;

static BOOL GMShouldLog(NSString *name) {
    if (name.length == 0) return NO;
    NSString *low = name.lowercaseString;
    return [low containsString:@"gif_master"] || [low containsString:@"reward"] || [low containsString:@"ad"];
}

static void GMLogChannel(NSString *kind, NSString *name, NSString *method, id args) {
    if (!GMShouldLog(name)) return;
    GMEmit(@{@"t": @([[NSDate date] timeIntervalSince1970]),
             @"type": @"mcall",
             @"kind": kind,
             @"channel": name,
             @"method": method ?: @"",
             @"args": GMStringify(args)});
}

typedef void (^GMMethodHandler)(id, id);

typedef void (^GMResultHandler)(id);

@protocol GMStreamHandlerLike
- (id)onListenWithArguments:(id)arguments eventSink:(id)events;
- (id)onCancelWithArguments:(id)arguments;
@end

@interface GMStreamProxy : NSObject
@property (nonatomic, strong) id target;
@property (nonatomic, copy) NSString *channelName;
@end

@implementation GMStreamProxy
- (id)onListenWithArguments:(id)arguments eventSink:(id)events {
    NSString *name = self.channelName ?: @"";
    id sinkCopy = (__bridge_transfer id)Block_copy((__bridge const void *)events);
    id wrapped = ^(id event) {
        if (GMShouldLog(name)) {
            GMEmit(@{@"t": @([[NSDate date] timeIntervalSince1970]),
                     @"type": @"event",
                     @"channel": name,
                     @"event": GMStringify(event)});
        }
        ((void (^)(id))sinkCopy)(event);
    };
    if ([name isEqualToString:@"gif_ad_event"]) {
        GMAdSink = wrapped;
    }
    return [(id<GMStreamHandlerLike>)self.target onListenWithArguments:arguments eventSink:wrapped];
}
- (id)onCancelWithArguments:(id)arguments {
    return [(id<GMStreamHandlerLike>)self.target onCancelWithArguments:arguments];
}
@end

static void (*GM_orig_setStream)(id, SEL, id);
static char GMStreamKey;

static void GM_hook_setStreamHandler(id self, SEL _cmd, id handler) {
    if (handler) {
        GMStreamProxy *p = [GMStreamProxy new];
        p.target = handler;
        p.channelName = GMChannelName(self);
        objc_setAssociatedObject(self, &GMStreamKey, p, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        GM_orig_setStream(self, _cmd, p);
    } else {
        GM_orig_setStream(self, _cmd, nil);
    }
}


static BOOL GMIsRewardLoad(NSString *channel, NSString *method) {
    return [method isEqualToString:@"load"] && [channel hasPrefix:@"gif_ad_method_"];
}

static void GMFakeAdFlow(NSString *channel, NSString *method) {
    if (!GMIsRewardLoad(channel, method)) return;
    if (!GMAdSink) return;
    NSInteger gen = ++GMAdGeneration;
    void (^emit)(NSString *, double) = ^(NSString *ev, double delay) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            if (gen != GMAdGeneration) return;
            id sink = GMAdSink;
            if (!sink) return;
            ((void (^)(id))sink)(ev);
        });
    };
    emit(@"show", 0.2);
    emit(@"reward", 0.7);
    emit(@"close", 0.9);
}

static void (*GM_orig_setHandler)(id, SEL, id);
static void (*GM_orig_invoke1)(id, SEL, NSString*, id);
static void (*GM_orig_invoke2)(id, SEL, NSString*, id, id);

static void GM_hook_setHandler(id self, SEL _cmd, id handler) {
    NSString *name = GMChannelName(self);
    id wrapped = handler;
    if (handler) {
        id copied = (__bridge_transfer id)Block_copy((__bridge const void *)handler);
        wrapped = ^(id call, id result) {
            NSString *m = @"";
            id args = nil;
            @try {
                m = [call valueForKey:@"method"] ?: @"";
                args = [call valueForKey:@"arguments"];
            } @catch (NSException *e) {}
            GMLogChannel(@"dart->native", name, m, args);
            if ([name isEqualToString:@"gif_master/splash"] && [m isEqualToString:@"load"]) {
                return;
            }
            if (GMIsRewardLoad(name, m)) {
                GMFakeAdFlow(name, m);
                return;
            }
            if (result) {
                id resultCopied = (__bridge_transfer id)Block_copy((__bridge const void *)result);
                id resultLog = ^(id r) {
                    if (GMShouldLog(name)) {
                        GMEmit(@{@"t": @([[NSDate date] timeIntervalSince1970]),
                                 @"type": @"mresult",
                                 @"channel": name,
                                 @"method": m,
                                 @"result": GMStringify(r)});
                    }
                    ((GMResultHandler)resultCopied)(r);
                };
                ((GMMethodHandler)copied)(call, resultLog);
            } else {
                ((GMMethodHandler)copied)(call, result);
            }
        };
    }
    GM_orig_setHandler(self, _cmd, wrapped);
}

static void GM_hook_invoke1(id self, SEL _cmd, NSString *method, id arguments) {
    NSString *name = GMChannelName(self);
    GMLogChannel(@"native->dart", name, method, arguments);
    GM_orig_invoke1(self, _cmd, method, arguments);
}

static void GM_hook_invoke2(id self, SEL _cmd, NSString *method, id arguments, id result) {
    NSString *name = GMChannelName(self);
    GMLogChannel(@"native->dart", name, method, arguments);
    GM_orig_invoke2(self, _cmd, method, arguments, result);
}


static NSMutableSet *GMMemSeen = nil;
static dispatch_source_t GMMemTimer = nil;
static vm_address_t GMScanCursor = 0;
static int GMScanRound = 0;
static uint8_t *GMScanBuf = NULL;
static NSMutableSet *GMProbedTokens = nil;
static NSInteger GMProbeCount = 0;

static void GMReportMemContext(const char *buf, size_t len, size_t pos, size_t ndlen, NSString *needle, NSMutableSet *seen) {
    if (!seen) return;
    size_t st = pos > 80 ? pos - 80 : 0;
    size_t en = pos + ndlen + 160;
    if (en > len) en = len;
    char tmp[512];
    size_t n = 0;
    for (size_t i = st; i < en && n < sizeof(tmp) - 1; i++) {
        unsigned char c = (unsigned char)buf[i];
        tmp[n++] = (c >= 0x20 && c != 0x7f) ? (char)c : ' ';
    }
    tmp[n] = 0;
    NSString *text = [NSString stringWithUTF8String:tmp];
    if (!text) return;
    if ([needle hasPrefix:@"access_token"] && ![text containsString:@"http"] && ![text containsString:@"/api"]) return;
    @synchronized (seen) {
        if ([seen containsObject:text]) return;
        if (seen.count > 300) return;
        [seen addObject:text];
    }
    GMEmit(@{@"t": @([[NSDate date] timeIntervalSince1970]),
             @"type": @"mem",
             @"needle": needle,
             @"text": text});
}

static void GMProbeAPIWithToken(NSString *token) {
    if (token.length != 160) return;
    @synchronized (GMLock()) {
        if (!GMProbedTokens) GMProbedTokens = [NSMutableSet set];
        if ([GMProbedTokens containsObject:token]) return;
        if (GMProbeCount >= 3) return;
        [GMProbedTokens addObject:token];
        GMProbeCount++;
    }
    NSString *tok8 = [token substringToIndex:8];
    NSArray<NSString *> *paths = @[@"ad-records?page=1", @"settings", @"vip-center", @"user/check"];
    for (NSString *p in paths) {
        NSString *sep = [p containsString:@"?"] ? @"&" : @"?";
        NSString *url = [NSString stringWithFormat:@"https://gif-master.nionco.com/api/v1/%@%@access_token=%@", p, sep, token];
        NSURL *u = [NSURL URLWithString:url];
        if (!u) continue;
        NSURLSessionDataTask *t = [[NSURLSession sharedSession] dataTaskWithURL:u completionHandler:^(NSData *data, NSURLResponse *resp, NSError *err) {
            NSString *body = data ? [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] : @"";
            NSInteger code = [resp isKindOfClass:[NSHTTPURLResponse class]] ? [(NSHTTPURLResponse *)resp statusCode] : 0;
            GMEmit(@{@"t": @([[NSDate date] timeIntervalSince1970]),
                     @"type": @"api",
                     @"path": p,
                     @"tok": tok8,
                     @"code": @(code),
                     @"err": err ? err.localizedDescription : @"",
                     @"body": body ?: @""});
        }];
        [t resume];
    }
}

static void GMCheckTokenAt(const char *buf, size_t len, size_t p) {
    size_t cnt = 0;
    while (p + cnt < len && cnt < 200) {
        char c = buf[p + cnt];
        BOOL isHex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (!isHex) break;
        cnt++;
    }
    if (cnt != 160) return;
    char tok[256];
    size_t m = cnt > 255 ? 255 : cnt;
    memcpy(tok, buf + p, m);
    tok[m] = 0;
    NSString *s = [NSString stringWithUTF8String:tok];
    if (s) GMProbeAPIWithToken(s.lowercaseString);
}

static void GMScanMemory(void) {
    @autoreleasepool {
        GMScanRound++;
        double t0 = CFAbsoluteTimeGetCurrent();
        const size_t CH = 1024 * 1024;
        if (!GMScanBuf) GMScanBuf = (uint8_t *)malloc(CH);
        NSMutableSet *seen = GMMemSeen;
        if (!seen) { seen = [NSMutableSet new]; GMMemSeen = seen; }
        NSArray<NSString *> *needleObjs = @[@"access_token=", @"access_token", @"vip_expired_at", @"ad-played", @"ad_records", @"today_watch", @"user/check", @"watch_times", @"watch_records", @"signin"];
        int nn = (int)needleObjs.count;
        const char *nds[16]; size_t ndl[16];
        uint16_t fmap[256]; memset(fmap, 0, sizeof(fmap));
        for (int k = 0; k < nn; k++) { const char *p = needleObjs[k].UTF8String; nds[k] = p; ndl[k] = p ? strlen(p) : 0; if (p) fmap[(unsigned char)p[0]] |= (uint16_t)(1u << k); }
        size_t totalBytes = 0; int hits = 0;
        int guard = 0;
        if (GMScanBuf) {
            while (guard++ < 20000) {
                vm_address_t addr = GMScanCursor;
                vm_size_t size = 0;
                vm_region_basic_info_data_64_t info;
                mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
                mach_port_t obj = MACH_PORT_NULL;
                kern_return_t kr = vm_region_64(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                                                (vm_region_info_t)&info, &count, &obj);
                if (kr != KERN_SUCCESS) { GMScanCursor = 0; break; }
                vm_address_t regionEnd = addr + size;
                if (regionEnd <= addr) { GMScanCursor = 0; break; }
                BOOL rw = (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE) && size > 4096;
                if (!rw) {
                    GMScanCursor = regionEnd;
                    if (GMScanCursor == 0) break;
                    continue;
                }
                vm_address_t cur = (GMScanCursor > addr && GMScanCursor < regionEnd) ? GMScanCursor : addr;
                BOOL stop = NO;
                while (cur < regionEnd) {
                    size_t chunk = (size_t)(regionEnd - cur) > CH ? CH : (size_t)(regionEnd - cur);
                    vm_size_t out = 0;
                    if (vm_read_overwrite(mach_task_self(), cur, (vm_size_t)chunk, (vm_address_t)GMScanBuf, &out) == KERN_SUCCESS && out >= 8) {
                        totalBytes += out;
                        size_t limit = (size_t)out;
                        for (size_t i = 0; i < limit; i++) {
                            uint16_t m = fmap[GMScanBuf[i]];
                            if (!m) continue;
                            for (int k = 0; k < nn; k++) {
                                if (!(m & (uint16_t)(1u << k))) continue;
                                if (ndl[k] && i + ndl[k] <= limit && memcmp(GMScanBuf + i, nds[k], ndl[k]) == 0) {
                                    GMReportMemContext((const char *)GMScanBuf, limit, i, ndl[k], needleObjs[k], seen);
                                    hits++;
                                    if (k == 0) GMCheckTokenAt((const char *)GMScanBuf, limit, i + ndl[k]);
                                }
                            }
                        }
                    }
                    cur += chunk;
                    if (CFAbsoluteTimeGetCurrent() - t0 > 0.45) { GMScanCursor = cur; stop = YES; break; }
                }
                if (stop) break;
                GMScanCursor = regionEnd;
                if (GMScanCursor == 0) break;
            }
        }
        GMEmit(@{@"t": @([[NSDate date] timeIntervalSince1970]),
                 @"type": @"memscan",
                 @"round": @(GMScanRound),
                 @"ms": @((int)((CFAbsoluteTimeGetCurrent() - t0) * 1000)),
                 @"mb": @(totalBytes / (1024 * 1024)),
                 @"hits": @(hits),
                 @"cursor": @(GMScanCursor)});
    }
}

static void GMInstallChannelHooks(void) {
    Class c = NSClassFromString(@"FlutterMethodChannel");
    if (!c) return;
    Method m;
    m = class_getInstanceMethod(c, NSSelectorFromString(@"setMethodCallHandler:"));
    if (m) { GM_orig_setHandler = (void *)method_getImplementation(m); method_setImplementation(m, (IMP)GM_hook_setHandler); }
    m = class_getInstanceMethod(c, NSSelectorFromString(@"invokeMethod:arguments:"));
    if (m) { GM_orig_invoke1 = (void *)method_getImplementation(m); method_setImplementation(m, (IMP)GM_hook_invoke1); }
    m = class_getInstanceMethod(c, NSSelectorFromString(@"invokeMethod:arguments:result:"));
    if (m) { GM_orig_invoke2 = (void *)method_getImplementation(m); method_setImplementation(m, (IMP)GM_hook_invoke2); }
    Class ec = NSClassFromString(@"FlutterEventChannel");
    if (ec) {
        Method ms = class_getInstanceMethod(ec, NSSelectorFromString(@"setStreamHandler:"));
        if (ms) { GM_orig_setStream = (void *)method_getImplementation(ms); method_setImplementation(ms, (IMP)GM_hook_setStreamHandler); }
    }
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
    GMMemTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_LOW, 0));
    if (GMMemTimer) {
        dispatch_source_set_timer(GMMemTimer, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)), (int64_t)(1 * NSEC_PER_SEC), (int64_t)(200 * NSEC_PER_MSEC));
        dispatch_source_set_event_handler(GMMemTimer, ^{ GMScanMemory(); });
        dispatch_resume(GMMemTimer);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.5 * NSEC_PER_SEC)), dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        GMDumpPrefs();
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        GMPromptExport();
    });
}
