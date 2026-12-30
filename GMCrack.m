// WTIniSkin v4 — WeType .ini 皮肤：app 内主题库 + ZIP 直导入
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <zlib.h>
#import <Security/Security.h>

// 私有 API 声明（Security 框架里没公开头文件）
typedef struct __SecTask *SecTaskRef;
extern SecTaskRef SecTaskCreateFromSelf(CFAllocatorRef allocator);
extern CFTypeRef SecTaskCopyValueForEntitlement(SecTaskRef task, CFStringRef entitlement, CFErrorRef *error);

static NSString *gSkin = nil;
static NSString *gSkinDir = nil;
static IMP oInit1, oInit2;

static NSString *WTGroupRoot(void) {
    static NSString *root; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableArray *cands = [NSMutableArray array];
        SecTaskRef task = SecTaskCreateFromSelf(kCFAllocatorDefault);
        if (task) {
            CFTypeRef v = SecTaskCopyValueForEntitlement(task, CFSTR("com.apple.security.application-groups"), NULL);
            if (v) {
                if (CFGetTypeID(v) == CFArrayGetTypeID())
                    for (id g in (__bridge NSArray *)v)
                        if ([g isKindOfClass:NSString.class]) [cands addObject:g];
                CFRelease(v);
            }
            CFRelease(task);
        }
        [cands addObjectsFromArray:@[@"group.com.tencent.wetype", @"group.com.tencent.xin"]];
        NSFileManager *fm = [NSFileManager defaultManager];
        for (NSString *g in cands) {
            NSURL *u = [fm containerURLForSecurityApplicationGroupIdentifier:g];
            if (u) { root = u.path; break; }
        }
        if (!root) root = NSHomeDirectory();
    });
    return root;
}
static NSString *WTThemesRoot(void) {
    return [WTGroupRoot() stringByAppendingPathComponent:@"Library/Application Support/WeTypeTheme"];
}
static NSString *WTSkinRoot(void) {
    return [WTThemesRoot() stringByAppendingPathComponent:@"WeTypeThemeAssets/ini_skins"];
}

static void WTLoadSelection(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *f = [WTThemesRoot() stringByAppendingPathComponent:@"ini_skin.txt"];
    NSString *name = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil];
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!name.length) name = [[NSUserDefaults standardUserDefaults] stringForKey:@"wti.skin"];
    if (!name.length) { gSkin = nil; gSkinDir = nil; return; }
    NSString *dir = [WTSkinRoot() stringByAppendingPathComponent:name];
    BOOL isDir = NO;
    gSkin = [name copy];
    gSkinDir = ([fm fileExistsAtPath:dir isDirectory:&isDir] && isDir) ? [dir copy] : nil;
}
static void WTMaybeReload(void) {
    static NSDate *last = nil;
    NSString *f = [WTThemesRoot() stringByAppendingPathComponent:@"ini_skin.txt"];
    NSDate *m = [[[NSFileManager defaultManager] attributesOfItemAtPath:f error:nil] objectForKey:NSFileModificationDate];
    if (!gSkinDir || (m && ![m isEqualToDate:last])) { last = m; WTLoadSelection(); }
}
static NSString *WTMapIniPath(NSString *path) {
    if (!path.length) return path;
    WTMaybeReload();
    if (!gSkinDir) return path;
    NSString *cand = [gSkinDir stringByAppendingPathComponent:[path lastPathComponent]];
    return [[NSFileManager defaultManager] fileExistsAtPath:cand] ? cand : path;
}
static id wt_initWithPath(id self, SEL _cmd, NSString *path) {
    return ((id(*)(id,SEL,NSString*))oInit1)(self, _cmd, WTMapIniPath(path));
}
static id wt_initWithPath2(id self, SEL _cmd, NSString *path, BOOL flag) {
    return ((id(*)(id,SEL,NSString*,BOOL))oInit2)(self, _cmd, WTMapIniPath(path), flag);
}

#pragma mark - zip

static uint16_t wz16(const uint8_t *p){ return (uint16_t)(p[0] | (p[1]<<8)); }
static uint32_t wz32(const uint8_t *p){ return (uint32_t)p[0] | ((uint32_t)p[1]<<8) | ((uint32_t)p[2]<<16) | ((uint32_t)p[3]<<24); }

static NSData *WTInflateRaw(const uint8_t *src, NSUInteger len, NSUInteger outLen) {
    z_stream st; memset(&st, 0, sizeof(st));
    if (inflateInit2(&st, -15) != Z_OK) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:outLen ? outLen : 1];
    st.next_in = (Bytef *)src; st.avail_in = (uInt)len;
    st.next_out = (Bytef *)out.mutableBytes; st.avail_out = (uInt)out.length;
    int r = inflate(&st, Z_FINISH);
    NSUInteger got = st.total_out;
    inflateEnd(&st);
    if (r != Z_STREAM_END && r != Z_OK) return nil;
    out.length = got;
    return out;
}

// 把 zip 解到 dest 目录（返回写入的文件数，<0 失败）
static NSInteger WTUnzipTo(NSData *zip, NSString *dest) {
    const uint8_t *b = zip.bytes; NSUInteger n = zip.length;
    if (n < 22) return -1;
    NSInteger eocd = -1;
    for (NSInteger i = (NSInteger)n - 22; i >= 0 && i >= (NSInteger)n - 22 - 65535; i--)
        if (b[i]==0x50 && b[i+1]==0x4b && b[i+2]==0x05 && b[i+3]==0x06) { eocd = i; break; }
    if (eocd < 0) return -1;
    uint32_t total = wz16(b + eocd + 10);
    uint32_t cdOff = wz32(b + eocd + 16);
    NSFileManager *fm = [NSFileManager defaultManager];
    NSInteger count = 0;
    NSUInteger p = cdOff;
    for (uint32_t k = 0; k < total && p + 46 <= n; k++) {
        if (!(b[p]==0x50 && b[p+1]==0x4b && b[p+2]==0x01 && b[p+3]==0x02)) break;
        uint16_t method = wz16(b + p + 10);
        uint32_t csize = wz32(b + p + 20), usize = wz32(b + p + 24);
        uint16_t nlen = wz16(b + p + 28), elen = wz16(b + p + 30), clen = wz16(b + p + 32);
        uint32_t lho = wz32(b + p + 42);
        if (p + 46 + nlen > n) break;
        NSString *name = [[NSString alloc] initWithBytes:b + p + 46 length:nlen encoding:NSUTF8StringEncoding];
        if (!name.length) name = [[NSString alloc] initWithBytes:b + p + 46 length:nlen encoding:NSASCIIStringEncoding];
        p += 46 + nlen + elen + clen;
        if (!name.length || [name containsString:@".."] || [name hasPrefix:@"/"]) continue;
        NSString *full = [dest stringByAppendingPathComponent:name];
        if ([name hasSuffix:@"/"]) {
            [fm createDirectoryAtPath:full withIntermediateDirectories:YES attributes:nil error:nil];
            continue;
        }
        if (lho + 30 > n) continue;
        uint16_t ln = wz16(b + lho + 26), le = wz16(b + lho + 28);
        NSUInteger doff = lho + 30 + ln + le;
        if (doff + csize > n) continue;
        NSData *content = nil;
        if (method == 0) content = [NSData dataWithBytes:b + doff length:csize];
        else if (method == 8) content = WTInflateRaw(b + doff, csize, usize);
        if (!content) continue;
        [fm createDirectoryAtPath:[full stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:nil];
        if ([content writeToFile:full atomically:YES]) count++;
    }
    return count;
}

// 目录里有没有 style.ini（判断皮肤根）
static BOOL WTHasStyleIni(NSString *dir) {
    return [[NSFileManager defaultManager] fileExistsAtPath:[dir stringByAppendingPathComponent:@"style.ini"]];
}

static NSInteger WTImportZip(NSData *zip) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *root = WTSkinRoot();
    [fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:nil];
    NSString *tmp = [root stringByAppendingPathComponent:@".import"];
    [fm removeItemAtPath:tmp error:nil];
    if (WTUnzipTo(zip, tmp) <= 0) { [fm removeItemAtPath:tmp error:nil]; return -1; }
    NSInteger skins = 0;
    NSDirectoryEnumerator *en = [fm enumeratorAtPath:tmp];
    NSMutableArray *roots = [NSMutableArray array];
    for (NSString *rel in en) {
        NSString *full = [tmp stringByAppendingPathComponent:rel];
        BOOL isD = NO;
        if ([fm fileExistsAtPath:full isDirectory:&isD] && isD && WTHasStyleIni(full)) [roots addObject:full];
    }
    if (!roots.count && WTHasStyleIni(tmp)) [roots addObject:tmp];
    for (NSString *src in roots) {
        NSString *name = [src lastPathComponent];
        if ([name isEqualToString:@".import"] || !name.length) name = @"skin";
        NSString *dst = [root stringByAppendingPathComponent:name];
        [fm removeItemAtPath:dst error:nil];
        if ([fm moveItemAtPath:src toPath:dst error:nil]) skins++;
    }
    [fm removeItemAtPath:tmp error:nil];
    return skins;
}

#pragma mark - UI

@interface WTSkinLibraryVC : UITableViewController <UIDocumentPickerDelegate>
@property (nonatomic, strong) NSArray *skins;
@end

@implementation WTSkinLibraryVC
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"ini 皮肤库";
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(importTapped)];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(close)];
    self.tableView.tableFooterView = [UIView new];
    [self reloadSkins];
}
- (void)reloadSkins {
    WTLoadSelection();
    NSArray *a = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:WTSkinRoot() error:nil];
    NSMutableArray *arr = [NSMutableArray array];
    for (NSString *n in a) if (![n hasPrefix:@"."]) [arr addObject:n];
    self.skins = arr;
    [self.tableView reloadData];
}
- (void)close { [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)importTapped {
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initWithDocumentTypes:@[@"public.zip-archive", @"public.data"] inMode:UIDocumentPickerModeImport];
    p.delegate = self;
    [self presentViewController:p animated:YES completion:nil];
}
- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray *)urls {
    NSURL *u = urls.firstObject; if (!u) return;
    [u startAccessingSecurityScopedResource];
    NSData *zip = [NSData dataWithContentsOfURL:u];
    [u stopAccessingSecurityScopedResource];
    if (!zip) return;
    NSInteger skins = WTImportZip(zip);
    [self reloadSkins];
    UIAlertController *al = [UIAlertController alertControllerWithTitle:@"导入" message:[NSString stringWithFormat:@"导入完成：%ld 套皮肤", (long)skins] preferredStyle:UIAlertControllerStyleAlert];
    [al addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)c {}
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return self.skins.count + 1; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *c = [tv dequeueReusableCellWithIdentifier:@"c"];
    if (!c) c = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"c"];
    if (ip.row == 0) { c.textLabel.text = @"恢复原生外观"; c.detailTextLabel.text = @"不使用 ini 皮肤"; c.accessoryType = UITableViewCellAccessoryNone; return c; }
    NSString *n = self.skins[ip.row - 1];
    c.textLabel.text = n;
    NSUInteger cnt = [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:[WTSkinRoot() stringByAppendingPathComponent:n] error:nil] count];
    c.detailTextLabel.text = [NSString stringWithFormat:@"%lu 个文件", (unsigned long)cnt];
    c.accessoryType = [n isEqualToString:gSkin] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    return c;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    NSString *f = [WTThemesRoot() stringByAppendingPathComponent:@"ini_skin.txt"];
    if (ip.row == 0) {
        [[NSFileManager defaultManager] removeItemAtPath:f error:nil];
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:@"wti.skin"];
    } else {
        NSString *n = self.skins[ip.row - 1];
        [n writeToFile:f atomically:YES encoding:NSUTF8StringEncoding error:nil];
        [[NSUserDefaults standardUserDefaults] setObject:n forKey:@"wti.skin"];
    }
    [[NSUserDefaults standardUserDefaults] synchronize];
    WTLoadSelection();
    [tv reloadData];
    UIAlertController *al = [UIAlertController alertControllerWithTitle:@"已切换" message:@"重新打开键盘生效" preferredStyle:UIAlertControllerStyleAlert];
    [al addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
    [self presentViewController:al animated:YES completion:nil];
}
@end

static UIViewController *WTTopVC(void) {
    UIWindow *key = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class])
            for (UIWindow *w in ((UIWindowScene *)s).windows)
                if (w.isKeyWindow) key = w;
    UIViewController *vc = key.rootViewController;
    while (vc.presentedViewController) vc = vc.presentedViewController;
    return vc;
}
static void WTShowSkinLibrary(void) {
    WTSkinLibraryVC *vc = [[WTSkinLibraryVC alloc] initWithStyle:UITableViewStyleInsetGrouped];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    [WTTopVC() presentViewController:nav animated:YES completion:nil];
}
@interface WTSkinButtonTarget : NSObject
+ (instancetype)shared;
- (void)showSkinLibrary:(id)sender;
@end
@implementation WTSkinButtonTarget
+ (instancetype)shared { static id s; static dispatch_once_t o; dispatch_once(&o, ^{ s=[self new]; }); return s; }
- (void)showSkinLibrary:(id)sender { WTShowSkinLibrary(); }
@end
static void WTInstallEntryButton(void) {
    static BOOL done = NO; if (done) return; done = YES;
    UIWindow *key = nil;
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class])
            for (UIWindow *w in ((UIWindowScene *)s).windows)
                if (w.isKeyWindow) key = w;
    if (!key) return;
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:@"ini 皮肤" forState:UIControlStateNormal];
    b.backgroundColor = [UIColor colorWithWhite:1 alpha:0.9];
    b.layer.cornerRadius = 14; b.layer.borderWidth = 1; b.layer.borderColor = [UIColor colorWithWhite:0.8 alpha:1].CGColor;
    b.frame = CGRectMake(key.bounds.size.width - 96, 60, 84, 34);
    b.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleBottomMargin;
    [b addTarget:[WTSkinButtonTarget shared] action:@selector(showSkinLibrary:) forControlEvents:UIControlEventTouchUpInside];
    [key addSubview:b];
}

// v4: 捕获 WeType 启动时 -[NSData writeToFile:options:error:] 抛的 NSException（其自身 settings 写文件崩）
static IMP oDataWrite = NULL;
static BOOL wtDataWrite(id self, SEL _cmd, NSString *path, NSUInteger opts, NSError **err) {
    @try {
        return ((BOOL(*)(id,SEL,NSString*,NSUInteger,NSError**))oDataWrite)(self, _cmd, path, opts, err);
    } @catch (NSException *e) {
        NSString *msg = [NSString stringWithFormat:@"writeToFile exception\npath=%@\nreason=%@\n%@",
                         path, e.reason, [e.callStackSymbols componentsJoinedByString:@"\n"]];
        NSString *logp = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents/wt_error.log"];
        [msg writeToFile:logp atomically:YES encoding:NSUTF8StringEncoding error:nil];
        NSLog(@"[WTIniSkin] %@", msg);
        if (err) *err = [NSError errorWithDomain:@"WTIniSkin" code:1 userInfo:@{NSLocalizedDescriptionKey: (e.reason ?: @"exception")}];
        return NO;
    }
}

__attribute__((constructor)) static void WTIniSkinInit(void) {
    Class p = NSClassFromString(@"WBINIParser");
    Method m;
    if (p && (m = class_getInstanceMethod(p, NSSelectorFromString(@"initWithPath:")))) {
        oInit1 = method_getImplementation(m); method_setImplementation(m, (IMP)wt_initWithPath);
    }
    if (p && (m = class_getInstanceMethod(p, NSSelectorFromString(@"initWithPath:parseImmediately:")))) {
        oInit2 = method_getImplementation(m); method_setImplementation(m, (IMP)wt_initWithPath2);
    }
    Class nd = NSClassFromString(@"NSData");
    if (nd) {
        Method wm = class_getInstanceMethod(nd, NSSelectorFromString(@"writeToFile:options:error:"));
        if (wm) { oDataWrite = method_getImplementation(wm); method_setImplementation(wm, (IMP)wtDataWrite); }
    }
    [[NSNotificationCenter defaultCenter] addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n){ WTInstallEntryButton(); }];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ WTInstallEntryButton(); });
}
