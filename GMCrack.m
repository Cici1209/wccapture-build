// WTIniSkin.m — 让微信输入法(WeType) 直接读 .ini 皮肤。
// 注入: com.tencent.wetype (wxkb) + com.tencent.wetype.keyboard (wxkb_plugin)
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>

static NSString *gSkin = nil;
static NSString *gSkinDir = nil;
static IMP oInit1, oInit2, oImg1, oImg2;

static NSString *WTGroupRoot(void) {
    static NSString *root; static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSFileManager *fm = [NSFileManager defaultManager];
        NSURL *u = [fm containerURLForSecurityApplicationGroupIdentifier:@"group.com.tencent.wetype"];
        if (!u) u = [fm containerURLForSecurityApplicationGroupIdentifier:@"group.com.tencent.xin"];
        root = u ? u.path : NSHomeDirectory();
    });
    return root;
}
static NSString *WTThemesRoot(void) {
    return [WTGroupRoot() stringByAppendingPathComponent:@"Library/Application Support/WeTypeTheme"];
}
static void WTLoadSelection(void) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *f = [WTThemesRoot() stringByAppendingPathComponent:@"ini_skin.txt"];
    NSString *name = [NSString stringWithContentsOfFile:f encoding:NSUTF8StringEncoding error:nil];
    name = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!name.length) name = [[NSUserDefaults standardUserDefaults] stringForKey:@"wti.skin"];
    if (!name.length) { gSkin = nil; gSkinDir = nil; return; }
    NSString *dir = [WTThemesRoot() stringByAppendingPathComponent:
                     [@"WeTypeThemeAssets/ini_skins/" stringByAppendingString:name]];
    BOOL isDir = NO;
    gSkin = [name copy];
    if ([fm fileExistsAtPath:dir isDirectory:&isDir] && isDir) { gSkinDir = [dir copy]; return; }
    // 兜底：文件 app 可见的 Documents/ini_skins/<name>
    NSString *dd = [[NSHomeDirectory() stringByAppendingPathComponent:@"Documents"]
                    stringByAppendingPathComponent:[@"ini_skins/" stringByAppendingString:name]];
    if ([fm fileExistsAtPath:dd isDirectory:&isDir] && isDir) { gSkinDir = [dd copy]; return; }
    gSkinDir = nil;
}
static void WTSyncFromDocuments(void) {
    // 仅在主 app (bundle=com.tencent.wetype) 里把 Documents/ini_skins 搬到共享目录
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *docs = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    NSString *src = [docs stringByAppendingPathComponent:@"ini_skins"];
    NSString *dst = [WTThemesRoot() stringByAppendingPathComponent:@"WeTypeThemeAssets/ini_skins"];
    BOOL d=NO; if (![fm fileExistsAtPath:src isDirectory:&d] || !d) return;
    if (![fm fileExistsAtPath:dst]) [fm createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:nil];
    for (NSString *n in [fm contentsOfDirectoryAtPath:src error:nil]) {
        NSString *s2=[src stringByAppendingPathComponent:n], *d2=[dst stringByAppendingPathComponent:n];
        BOOL isD=NO; if (![fm fileExistsAtPath:s2 isDirectory:&isD] || !isD) continue;
        [fm removeItemAtPath:d2 error:nil];
        [fm copyItemAtPath:s2 toPath:d2 error:nil];
    }
    NSString *tf=[docs stringByAppendingPathComponent:@"ini_skin.txt"];
    if ([fm fileExistsAtPath:tf]) {
        [fm removeItemAtPath:[WTThemesRoot() stringByAppendingPathComponent:@"ini_skin.txt"] error:nil];
        [fm copyItemAtPath:tf toPath:[WTThemesRoot() stringByAppendingPathComponent:@"ini_skin.txt"] error:nil];
    }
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
static UIImage *WTMapImage(NSString *name) {
    if (!name.length) return nil;
    WTMaybeReload();
    if (!gSkinDir) return nil;
    NSString *stem = [name stringByDeletingPathExtension];
    NSArray *tries = @[ [gSkinDir stringByAppendingPathComponent:[name stringByAppendingString:@".png"]],
                        [gSkinDir stringByAppendingPathComponent:[name stringByAppendingString:@"@3x.png"]],
                        [gSkinDir stringByAppendingPathComponent:[name stringByAppendingString:@"@2x.png"]],
                        [gSkinDir stringByAppendingPathComponent:name],
                        [gSkinDir stringByAppendingPathComponent:[stem stringByAppendingString:@".png"]] ];
    for (NSString *p in tries)
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) {
            UIImage *i = [UIImage imageWithContentsOfFile:p];
            if (i) return i;
        }
    return nil;
}
static id wt_initWithPath(id self, SEL _cmd, NSString *path) {
    return ((id(*)(id,SEL,NSString*))oInit1)(self, _cmd, WTMapIniPath(path));
}
static id wt_initWithPath2(id self, SEL _cmd, NSString *path, BOOL flag) {
    return ((id(*)(id,SEL,NSString*,BOOL))oInit2)(self, _cmd, WTMapIniPath(path), flag);
}
static UIImage *wt_imageNamed(Class self, SEL _cmd, NSString *name) {
    UIImage *i = WTMapImage(name);
    if (i) return i;
    return ((UIImage*(*)(Class,SEL,NSString*))oImg1)(self, _cmd, name);
}
static UIImage *wt_imageNamed2(Class self, SEL _cmd, NSString *name, NSBundle *b, id tc) {
    UIImage *i = WTMapImage(name);
    if (i) return i;
    return ((UIImage*(*)(Class,SEL,NSString*,NSBundle*,id))oImg2)(self, _cmd, name, b, tc);
}
__attribute__((constructor)) static void WTIniSkinInit(void) {
    WTSyncFromDocuments();
    Class p = NSClassFromString(@"WBINIParser");
    Method m;
    if (p && (m = class_getInstanceMethod(p, NSSelectorFromString(@"initWithPath:")))) {
        oInit1 = method_getImplementation(m); method_setImplementation(m, (IMP)wt_initWithPath);
    }
    if (p && (m = class_getInstanceMethod(p, NSSelectorFromString(@"initWithPath:parseImmediately:")))) {
        oInit2 = method_getImplementation(m); method_setImplementation(m, (IMP)wt_initWithPath2);
    }
    Class img = NSClassFromString(@"UIImage");
    if (img && (m = class_getClassMethod(img, NSSelectorFromString(@"imageNamed:")))) {
        oImg1 = method_getImplementation(m); method_setImplementation(m, (IMP)wt_imageNamed);
    }
    if (img && (m = class_getClassMethod(img, NSSelectorFromString(@"imageNamed:inBundle:compatibleWithTraitCollection:")))) {
        oImg2 = method_getImplementation(m); method_setImplementation(m, (IMP)wt_imageNamed2);
    }
}
