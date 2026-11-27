// Native entry point of 苍之彼方的四重奏 EXTRA2.app.
// Mounts the original Windows game folder in place (symlinks, zero copies, read-only use), isolates saves
// and logs under ~/Library/Application Support/AokanaEXTRA2, localises the menu bar, then runs Unity's PlayerMain.
#import <AppKit/AppKit.h>

// UnityPlayer.dylib exports it with C++ linkage: PlayerMain(int, char const**).
int PlayerMain(int argc, const char *argv[]) __asm__("__Z10PlayerMainiPPKc");

static NSString *const kGameID = @"AokanaEXTRA2";
static NSString *const kDataDir = @"AokanaEXTRA2_Data";
static NSString *const kProbe = @"system.dat";            // an archive the game cannot start without
static NSString *const kFolderKey = @"GameFolder";
static NSString *const kDefaultFolder = @"~/Projects/Aokana EXTRA2";
static NSString *const kLimitKey = @"LimitFrameRate";        // read by libaokana's frame cap

static NSString *AppName(void) {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"] ?: kGameID;
}
// AOKANA_HOME (tests) stands in for ~/Library/Application Support/AokanaEXTRA2, so a test run gets its own mount,
// saves and logs. Unity's PlayerPrefs (window mode and size) still live in the app's defaults domain.
static NSString *SupportDir(void) {
    const char *home = getenv("AOKANA_HOME");
    if (home && *home) return @(home).stringByStandardizingPath;
    return [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]
            stringByAppendingPathComponent:kGameID];
}
static void InstallChineseMenu(void);
static BOOL IsGameFolder(NSString *dir) {
    if (!dir.length) return NO;
    NSString *probe = [[dir stringByAppendingPathComponent:kDataDir] stringByAppendingPathComponent:kProbe];
    return [NSFileManager.defaultManager isReadableFileAtPath:probe];
}
static void Fail(NSString *message) {
    NSAlert *a = [NSAlert new];
    a.messageText = @"无法启动"; a.informativeText = message; [a addButtonWithTitle:@"退出"];
    [a runModal];
    exit(1);
}
// Asks for the folder once if the remembered/default one is gone (moved disk, renamed folder).
static NSString *ResolveGameFolder(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *dir = [d stringForKey:kFolderKey] ?: kDefaultFolder.stringByExpandingTildeInPath;
    if (IsGameFolder(dir)) { [d setObject:dir forKey:kFolderKey]; return dir; }

    Class appClass = NSClassFromString(@"PlayerApplication") ?: NSApplication.class;  // keep Unity's principal class
    [appClass sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    InstallChineseMenu();                                          // ⌘V in the panel's path field; Unity replaces it later
    [NSApp activateIgnoringOtherApps:YES];
    for (;;) {
        NSOpenPanel *p = NSOpenPanel.openPanel;
        p.canChooseDirectories = YES; p.canChooseFiles = NO; p.allowsMultipleSelection = NO;
        p.prompt = @"选择";
        p.message = [NSString stringWithFormat:@"请选择《%@》的游戏文件夹（里面有 %@ 文件夹）。游戏文件只读挂载，不会被修改。", AppName(), kDataDir];
        if ([p runModal] != NSModalResponseOK || !p.URL) exit(0);
        NSString *picked = p.URL.path;
        if (!IsGameFolder(picked) && IsGameFolder(picked.stringByDeletingLastPathComponent))
            picked = picked.stringByDeletingLastPathComponent;      // the user picked AokanaEXTRA2_Data itself
        if (IsGameFolder(picked)) { [d setObject:picked forKey:kFolderKey]; return picked; }
        NSAlert *a = [NSAlert new];
        a.messageText = @"不是游戏文件夹";
        a.informativeText = [NSString stringWithFormat:@"所选文件夹里没有 %@/%@。", kDataDir, kProbe];
        [a addButtonWithTitle:@"重新选择"]; [a runModal];
    }
}
// Mount/<entry> -> <game>/AokanaEXTRA2_Data/<entry> for every top-level entry. Only symlinks in Mount are ever
// replaced; anything else there is left alone.
static NSString *BuildMount(NSString *support, NSString *gameFolder) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *mount = [support stringByAppendingPathComponent:@"Mount"];
    NSString *src = [gameFolder stringByAppendingPathComponent:kDataDir];
    NSError *err = nil;
    if (![fm createDirectoryAtPath:mount withIntermediateDirectories:YES attributes:nil error:&err])
        Fail([NSString stringWithFormat:@"无法创建挂载目录：%@", err.localizedDescription]);
    NSArray *wanted = [fm contentsOfDirectoryAtPath:src error:&err];
    if (!wanted) Fail([NSString stringWithFormat:@"无法读取游戏文件夹：%@", err.localizedDescription]);
    for (NSString *name in [fm contentsOfDirectoryAtPath:mount error:nil]) {
        NSString *path = [mount stringByAppendingPathComponent:name];
        NSDictionary *attr = [fm attributesOfItemAtPath:path error:nil];
        if (![attr.fileType isEqualToString:NSFileTypeSymbolicLink]) continue;
        NSString *target = [fm destinationOfSymbolicLinkAtPath:path error:nil];
        NSString *expect = [src stringByAppendingPathComponent:name];
        if (![wanted containsObject:name] || ![target isEqualToString:expect]) [fm removeItemAtPath:path error:nil];
    }
    for (NSString *name in wanted) {
        if ([name hasPrefix:@"."]) continue;
        NSString *link = [mount stringByAppendingPathComponent:name];
        if ([fm attributesOfItemAtPath:link error:nil]) continue;
        if (![fm createSymbolicLinkAtPath:link withDestinationPath:[src stringByAppendingPathComponent:name] error:&err])
            Fail([NSString stringWithFormat:@"无法挂载 %@：%@", name, err.localizedDescription]);
    }
    return mount;
}

static NSMenuItem *Item(NSString *title, SEL action, NSString *key, NSEventModifierFlags mods) {
    NSMenuItem *i = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:key ?: @""];
    if (key.length) i.keyEquivalentModifierMask = mods;
    return i;
}
static NSMenuItem *TopMenu(NSString *title, NSArray<NSMenuItem *> *items) {
    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:title action:nil keyEquivalent:@""];
    NSMenu *m = [[NSMenu alloc] initWithTitle:title];          // both titles, or AppKit falls back to English
    for (NSMenuItem *i in items) [m addItem:i];
    top.submenu = m;
    return top;
}
// Target of the port's own menu items; Unity's and AppKit's actions go down the responder chain (nil target).
@interface AokanaMenu : NSObject <NSMenuItemValidation>
@end
@implementation AokanaMenu
- (void)toggleFrameLimit:(id)sender {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:![d boolForKey:kLimitKey] forKey:kLimitKey];
}
- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(toggleFrameLimit:))
        item.state = [NSUserDefaults.standardUserDefaults boolForKey:kLimitKey] ? NSControlStateValueOn : NSControlStateValueOff;
    return YES;
}
@end
static AokanaMenu *gMenuTarget;

static void InstallChineseMenu(void) {
    NSString *n = AppName();
    if (!gMenuTarget) gMenuTarget = [AokanaMenu new];
    NSMenu *bar = [[NSMenu alloc] initWithTitle:@"主菜单"];
    [bar addItem:TopMenu(n, @[
        Item([NSString stringWithFormat:@"关于 %@", n], @selector(orderFrontStandardAboutPanel:), nil, 0),
        NSMenuItem.separatorItem,
        Item([NSString stringWithFormat:@"隐藏 %@", n], @selector(hide:), @"h", NSEventModifierFlagCommand),
        Item(@"隐藏其他", @selector(hideOtherApplications:), @"h", NSEventModifierFlagCommand | NSEventModifierFlagOption),
        Item(@"全部显示", @selector(unhideAllApplications:), nil, 0),
        NSMenuItem.separatorItem,
        Item([NSString stringWithFormat:@"退出 %@", n], @selector(terminate:), @"q", NSEventModifierFlagCommand),
    ])];
    // For the text fields of the file panels (Sprite Viewer export, the game-folder picker).
    [bar addItem:TopMenu(@"编辑", @[
        Item(@"撤销", @selector(undo:), @"z", NSEventModifierFlagCommand),
        Item(@"重做", @selector(redo:), @"z", NSEventModifierFlagCommand | NSEventModifierFlagShift),
        NSMenuItem.separatorItem,
        Item(@"剪切", @selector(cut:), @"x", NSEventModifierFlagCommand),
        Item(@"拷贝", @selector(copy:), @"c", NSEventModifierFlagCommand),
        Item(@"粘贴", @selector(paste:), @"v", NSEventModifierFlagCommand),
        Item(@"全选", @selector(selectAll:), @"a", NSEventModifierFlagCommand),
    ])];
    // Full screen goes through Unity's own toggle (PlayerAppDelegate; Unity's nib binds ⌘F to it).
    NSMenuItem *limit = Item(@"限 60 帧（省电）", @selector(toggleFrameLimit:), nil, 0);
    limit.target = gMenuTarget;
    [bar addItem:TopMenu(@"显示", @[
        Item(@"进入/退出全屏幕", NSSelectorFromString(@"ToggleFullscreen:"), @"f", NSEventModifierFlagCommand | NSEventModifierFlagControl),
        NSMenuItem.separatorItem,
        limit,
    ])];
    NSMenuItem *window = TopMenu(@"窗口", @[
        Item(@"最小化", @selector(performMiniaturize:), @"m", NSEventModifierFlagCommand),
        Item(@"缩放", @selector(performZoom:), nil, 0),
    ]);
    [bar addItem:window];
    NSApp.mainMenu = bar;
    NSApp.windowsMenu = window.submenu;
}

// Test hook: AOKANA_TEST_ACTIONS="8:ToggleFullscreen:;16:terminate:" sends each action the given number of seconds
// after launch, the way its menu item would, so tests never synthesise keystrokes.
static void ScheduleTestActions(void) {
    const char *spec = getenv("AOKANA_TEST_ACTIONS");
    if (!spec || !*spec) return;
    for (NSString *step in [@(spec) componentsSeparatedByString:@";"]) {
        NSRange r = [step rangeOfString:@":"];
        if (r.location == NSNotFound) continue;
        double t = [step substringToIndex:r.location].doubleValue;
        SEL sel = NSSelectorFromString([step substringFromIndex:NSMaxRange(r)]);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(t * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            id target = [gMenuTarget respondsToSelector:sel] ? gMenuTarget : nil;
            BOOL sent = [NSApp sendAction:sel to:target from:nil];
            fprintf(stderr, "[AokanaMac] test action %s: %s\n", sel_getName(sel), sent ? "sent" : "no target");
        });
    }
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        [NSUserDefaults.standardUserDefaults registerDefaults:@{ @"NSFullScreenMenuItemEverywhere": @NO, kLimitKey: @YES }];
        NSWindow.allowsAutomaticWindowTabbing = NO;              // no tab items in the 显示 / 窗口 menus
        NSString *support = SupportDir();
        NSFileManager *fm = NSFileManager.defaultManager;
        for (NSString *sub in @[ @"SaveData", @"Logs", @"Backups" ])
            [fm createDirectoryAtPath:[support stringByAppendingPathComponent:sub] withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *mount = BuildMount(support, ResolveGameFolder());
        setenv("AOKANA_DATA_PATH", mount.fileSystemRepresentation, 1);

        NSMutableArray<NSString *> *args = [NSMutableArray array];
        BOOL hasLog = NO;
        for (int i = 0; i < argc; i++) {
            NSString *a = @(argv[i]);
            if (i > 0 && [a hasPrefix:@"-psn_"]) continue;                // Finder's process serial number
            if ([a isEqualToString:@"-logFile"]) hasLog = YES;
            [args addObject:a];
        }
        if (!hasLog) {
            NSString *log = [support stringByAppendingPathComponent:@"Logs/Player.log"];
            NSString *prev = [support stringByAppendingPathComponent:@"Logs/Player-prev.log"];
            [fm removeItemAtPath:prev error:nil];
            [fm moveItemAtPath:log toPath:prev error:nil];
            [args addObjectsFromArray:@[ @"-logFile", log ]];
        }
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            dispatch_async(dispatch_get_main_queue(), ^{ InstallChineseMenu(); ScheduleTestActions(); });
        }];
        const char **cargv = calloc(args.count + 1, sizeof(char *));
        for (NSUInteger i = 0; i < args.count; i++) cargv[i] = strdup(args[i].UTF8String);
        return PlayerMain((int)args.count, cargv);
    }
}
