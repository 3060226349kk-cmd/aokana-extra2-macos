// Native entry point of 苍之彼方的四重奏 EXTRA2.app.
// Mounts the original Windows game folder in place (narrowed symlinks, zero copies, read-only use),
// points Mount/font at the bundled Metal-patched font AssetBundle, guards SaveData permissions before
// Unity boots, provides Simplified Chinese menus with backup/import into Backups/, then runs PlayerMain.
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

// UnityPlayer.dylib exports it with C++ linkage: PlayerMain(int, char const**).
int PlayerMain(int argc, const char *argv[]) __asm__("__Z10PlayerMainiPPKc");

static NSString *const kGameID = @"AokanaEXTRA2";
static NSString *const kDataDir = @"AokanaEXTRA2_Data";
static NSString *const kProbe = @"system.dat";            // an archive the game cannot start without
static NSString *const kFolderKey = @"GameFolder";
static NSString *const kDefaultFolder = @"~/Projects/Gal/Aokana-EXTRA2/game";
static NSString *const kLimitKey = @"LimitFrameRate";     // read by libaokana's frame cap

static NSString *AppName(void) {
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"]
        ?: [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleName"]
        ?: kGameID;
}

// AOKANA_HOME (tests) stands in for ~/Library/Application Support/AokanaEXTRA2, so a test run gets its own mount,
// saves, backups and logs. Unity's PlayerPrefs (window mode and size) still live in the app's defaults domain.
static NSString *SupportDir(void) {
    const char *home = getenv("AOKANA_HOME");
    if (home && *home) return @(home).stringByStandardizingPath;
    return [[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]
            stringByAppendingPathComponent:kGameID];
}

static void InstallChineseMenu(void);

static void EnsureAppForModal(void) {
    if (!NSApp) {
        Class appClass = NSClassFromString(@"PlayerApplication") ?: NSApplication.class;  // keep Unity's principal class
        [appClass sharedApplication];
    }
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    InstallChineseMenu();                                          // ⌘V in modal path/search fields
    const char *qa = getenv("AOKANA_QA_MODE");
    if (!qa || !*qa || strcmp(qa, "0") == 0) {
        [NSApp activateIgnoringOtherApps:YES];
    }
}

static void CallLibVoid(const char *sym) {
    void (*fn)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, sym);
    if (fn) fn();
}

static void NotifySavesImported(int32_t flags) {
    void (*fn)(int32_t) = (void (*)(int32_t))dlsym(RTLD_DEFAULT, "aokana_notify_saves_imported");
    if (fn) fn(flags);
}

static BOOL IsUnityTextInputFocused(void) {
    int32_t (*fn)(void) = (int32_t (*)(void))dlsym(RTLD_DEFAULT, "aokana_is_text_input_focused");
    return fn ? (fn() != 0) : NO;
}

static void QueueUnityTextEditAction(int32_t action) {
    void (*fn)(int32_t) = (void (*)(int32_t))dlsym(RTLD_DEFAULT, "aokana_queue_text_edit_action");
    if (fn) fn(action);
}

static NSString *ShellSingleQuote(NSString *s) {
    return [NSString stringWithFormat:@"'%@'", [s stringByReplacingOccurrencesOfString:@"'" withString:@"'\\''"]];
}

static NSString *PermissionFixCommand(NSString *dir) {
    NSString *q = ShellSingleQuote(dir);
    return [NSString stringWithFormat:@"sudo chown -R $(id -un):staff %@ && chmod -R u+rwX %@", q, q];
}

static BOOL IsKnownSaveFileName(NSString *name) {
    NSString *low = name.lowercaseString;
    if ([low isEqualToString:@"system.dat"] || [low isEqualToString:@"vbookmark.dat"]) return YES;
    return [low hasPrefix:@"aokanaextra2_"] && [low hasSuffix:@".dat"];
}

static NSString *CanonicalSaveFileName(NSString *name) {
    NSString *low = name.lowercaseString;
    if ([low isEqualToString:@"system.dat"]) return @"system.dat";
    if ([low isEqualToString:@"vbookmark.dat"]) return @"vbookmark.dat";
    if ([low hasPrefix:@"aokanaextra2_"] && [low hasSuffix:@".dat"]) {
        NSString *suffix = [low substringFromIndex:@"aokanaextra2_".length];
        return [@"AoKanaExtra2_" stringByAppendingString:suffix];
    }
    return name;
}

static BOOL IsGameFolder(NSString *dir) {
    if (!dir.length) return NO;
    NSString *probe = [[dir stringByAppendingPathComponent:kDataDir] stringByAppendingPathComponent:kProbe];
    return access(probe.fileSystemRepresentation, R_OK) == 0;
}

static void Fail(NSString *message) {
    EnsureAppForModal();
    NSAlert *a = [NSAlert new];
    a.alertStyle = NSAlertStyleCritical;
    a.messageText = @"无法启动";
    a.informativeText = message;
    [a addButtonWithTitle:@"退出"];
    [a runModal];
    exit(1);
}

static NSArray<NSString *> *ScanInaccessibleSaveFiles(NSString *dir, BOOL includeAnyDat, BOOL requireWritable, BOOL *outDirUnreadable) {
    if (outDirUnreadable) *outDirUnreadable = NO;
    if (access(dir.fileSystemRepresentation, R_OK | X_OK) != 0) {
        if (outDirUnreadable) *outDirUnreadable = YES;
        return @[];
    }
    NSError *err = nil;
    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:&err];
    if (!entries) {
        if (outDirUnreadable) *outDirUnreadable = YES;
        return @[];
    }
    int mode = requireWritable ? (R_OK | W_OK) : R_OK;
    NSMutableArray<NSString *> *bad = [NSMutableArray array];
    for (NSString *name in [entries sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        if ([name hasPrefix:@"."]) continue;
        BOOL interesting = IsKnownSaveFileName(name) ||
                           (includeAnyDat && [name.pathExtension.lowercaseString isEqualToString:@"dat"]);
        if (!interesting) continue;
        NSString *full = [dir stringByAppendingPathComponent:name];
        struct stat st;
        if (stat(full.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode)) continue;
        if (access(full.fileSystemRepresentation, mode) != 0) [bad addObject:name];
    }
    return bad;
}

static NSString *FormatFileList(NSArray<NSString *> *names) {
    const NSUInteger kMaxShow = 12;
    if (names.count <= kMaxShow) return [names componentsJoinedByString:@"、"];
    NSArray *head = [names subarrayWithRange:NSMakeRange(0, kMaxShow)];
    return [NSString stringWithFormat:@"%@ 等共 %lu 个文件",
            [head componentsJoinedByString:@"、"], (unsigned long)names.count];
}

// Guard against 000/600 unreadable or 444/root:644 read-only save files that would otherwise trigger an uncaught
// UnauthorizedAccessException inside Assembly-CSharp (SaveDataLocal::ReadFile / WriteFile) and abort startup or saving.
static void CheckSaveDataPermissions(NSString *support) {
    NSString *saveDir = [support stringByAppendingPathComponent:@"SaveData"];
    BOOL dirUnreadable = NO;
    NSArray<NSString *> *bad = ScanInaccessibleSaveFiles(saveDir, YES, YES, &dirUnreadable);
    BOOL dirWritable = !dirUnreadable && (access(saveDir.fileSystemRepresentation, W_OK) == 0);
    if (!dirUnreadable && dirWritable && bad.count == 0) return;

    EnsureAppForModal();
    NSString *cmd = PermissionFixCommand(saveDir);
    NSMutableString *msg = [NSMutableString string];
    if (dirUnreadable || !dirWritable) {
        [msg appendFormat:@"存档目录不可读或不可写：\n%@\n\n", saveDir];
    }
    if (bad.count > 0) {
        [msg appendFormat:@"检测到以下存档文件缺少读写权限（例如 000/444 或属主异常），直接启动会导致游戏崩溃或存读档异常：\n%@\n\n",
         FormatFileList(bad)];
    }
    [msg appendFormat:@"请在“终端”中执行以下命令修复权限后重新打开游戏：\n\n%@", cmd];

    NSAlert *a = [NSAlert new];
    a.alertStyle = NSAlertStyleCritical;
    a.messageText = @"存档文件权限异常，无法安全启动";
    a.informativeText = msg;
    [a addButtonWithTitle:@"复制修复命令并退出"];
    [a addButtonWithTitle:@"在访达中打开存档文件夹"];
    [a addButtonWithTitle:@"退出"];
    NSModalResponse resp = [a runModal];
    if (resp == NSAlertFirstButtonReturn) {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:cmd forType:NSPasteboardTypeString];
    } else if (resp == NSAlertSecondButtonReturn) {
        [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:saveDir]];
    }
    exit(1);
}

static BOOL CreateSaveBackupZip(NSString *support, NSString *tag, NSString **outZipPath, NSString **outErr) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *saveDir = [support stringByAppendingPathComponent:@"SaveData"];
    NSString *backupDir = [support stringByAppendingPathComponent:@"Backups"];
    NSError *err = nil;
    if (![fm createDirectoryAtPath:backupDir withIntermediateDirectories:YES attributes:nil error:&err]) {
        if (outErr) *outErr = err.localizedDescription ?: @"无法创建 Backups 目录";
        return NO;
    }
    NSDateFormatter *df = [NSDateFormatter new];
    df.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    df.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *ts = [df stringFromDate:NSDate.date];
    NSString *zipPath = [backupDir stringByAppendingPathComponent:[NSString stringWithFormat:@"SaveData-%@-%@.zip", tag, ts]];
    for (int seq = 1; [fm fileExistsAtPath:zipPath] && seq < 100; seq++) {
        zipPath = [backupDir stringByAppendingPathComponent:[NSString stringWithFormat:@"SaveData-%@-%@-%d.zip", tag, ts, seq]];
    }

    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/ditto"];
    task.arguments = @[ @"-c", @"-k", @"--keepParent", saveDir, zipPath ];
    NSPipe *errPipe = [NSPipe pipe];
    task.standardError = errPipe;
    task.standardOutput = NSFileHandle.fileHandleWithNullDevice;
    if (![task launchAndReturnError:&err]) {
        if (outErr) *outErr = err.localizedDescription ?: @"无法启动 ditto";
        return NO;
    }
    // Drain stderr pipe to EOF before waitUntilExit to prevent pipe-buffer deadlock.
    NSData *errData = [errPipe.fileHandleForReading readDataToEndOfFile];
    [task waitUntilExit];
    NSString *errText = [[NSString alloc] initWithData:errData encoding:NSUTF8StringEncoding];
    NSDictionary *zipAttr = [fm attributesOfItemAtPath:zipPath error:nil];
    unsigned long long zipSize = [zipAttr[NSFileSize] unsignedLongLongValue];
    if (task.terminationStatus != 0 || zipSize == 0) {
        [fm removeItemAtPath:zipPath error:nil];
        if (outErr) {
            NSString *trimmed = [errText stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            *outErr = trimmed.length
                ? [NSString stringWithFormat:@"ditto 退出码 %d：%@", task.terminationStatus, trimmed]
                : [NSString stringWithFormat:@"ditto 打包失败（退出码 %d）", task.terminationStatus];
        }
        return NO;
    }
    if (outZipPath) *outZipPath = zipPath;
    return YES;
}

static NSString *ComputeSaveDataManifest(NSString *saveDir, NSDate **outLatestSave) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSArray<NSString *> *names = [[fm contentsOfDirectoryAtPath:saveDir error:nil]
                                  sortedArrayUsingSelector:@selector(compare:)];
    if (!names.count) return @"";
    NSMutableString *manifest = [NSMutableString string];
    NSDate *latestSave = nil;
    for (NSString *name in names) {
        if ([name hasPrefix:@"."] || ![name.pathExtension.lowercaseString isEqualToString:@"dat"]) continue;
        NSString *full = [saveDir stringByAppendingPathComponent:name];
        struct stat st;
        if (stat(full.fileSystemRepresentation, &st) != 0 || S_ISDIR(st.st_mode)) continue;
        [manifest appendFormat:@"%@|%lld|%ld|%ld\n",
         name, (long long)st.st_size, (long)st.st_mtimespec.tv_sec, (long)st.st_mtimespec.tv_nsec];
        NSDate *m = [NSDate dateWithTimeIntervalSince1970:(double)st.st_mtimespec.tv_sec + (double)st.st_mtimespec.tv_nsec * 1e-9];
        if (!latestSave || [m compare:latestSave] == NSOrderedDescending) latestSave = m;
    }
    if (outLatestSave) *outLatestSave = latestSave;
    return manifest;
}

static void PruneOldLaunchBackups(NSString *backupDir, NSUInteger keepMax) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *launchZips = [NSMutableArray array];
    for (NSString *name in [fm contentsOfDirectoryAtPath:backupDir error:nil]) {
        if ([name hasPrefix:@"SaveData-launch-"] && [name hasSuffix:@".zip"]) {
            [launchZips addObject:name];
        }
    }
    if (launchZips.count <= keepMax) return;
    NSArray<NSString *> *sorted = [launchZips sortedArrayUsingSelector:@selector(compare:)];
    NSUInteger toRemove = sorted.count - keepMax;
    for (NSUInteger i = 0; i < toRemove; i++) {
        [fm removeItemAtPath:[backupDir stringByAppendingPathComponent:sorted[i]] error:nil];
    }
}

// Create an automatic timestamped backup on launch whenever SaveData's .dat manifest changes (add/modify/delete/older copy),
// keeping up to 20 rotating launch backups.
static void AutoLaunchBackupIfChanged(NSString *support) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *saveDir = [support stringByAppendingPathComponent:@"SaveData"];
    NSString *backupDir = [support stringByAppendingPathComponent:@"Backups"];
    NSDate *latestSave = nil;
    NSString *manifest = ComputeSaveDataManifest(saveDir, &latestSave);
    if (!manifest.length || !latestSave) return;

    NSString *manifestPath = [backupDir stringByAppendingPathComponent:@".launch_manifest"];
    NSString *prevManifest = [NSString stringWithContentsOfFile:manifestPath encoding:NSUTF8StringEncoding error:nil];
    if (prevManifest != nil) {
        if ([prevManifest isEqualToString:manifest]) return;
    } else {
        NSDate *latestBackup = nil;
        for (NSString *name in [fm contentsOfDirectoryAtPath:backupDir error:nil]) {
            if (![name hasPrefix:@"SaveData-"] || ![name hasSuffix:@".zip"]) continue;
            NSDictionary *attr = [fm attributesOfItemAtPath:[backupDir stringByAppendingPathComponent:name] error:nil];
            NSDate *m = attr[NSFileModificationDate];
            if (m && (!latestBackup || [m compare:latestBackup] == NSOrderedDescending)) latestBackup = m;
        }
        if (latestBackup && [latestBackup timeIntervalSinceDate:latestSave] >= -1.0) {
            [manifest writeToFile:manifestPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
            return;
        }
    }

    NSString *zipPath = nil, *errMsg = nil;
    if (CreateSaveBackupZip(support, @"launch", &zipPath, &errMsg)) {
        [manifest writeToFile:manifestPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        PruneOldLaunchBackups(backupDir, 20);
        fprintf(stderr, "[AokanaMac] auto-backup saved: %s\n", zipPath.UTF8String);
    } else {
        fprintf(stderr, "[AokanaMac] auto-backup skipped: %s\n", (errMsg ?: @"unknown").UTF8String);
    }
}

static BOOL AtomicCopyFile(NSString *src, NSString *dst, NSString **outErr) {
    int inFd = open(src.fileSystemRepresentation, O_RDONLY);
    if (inFd < 0) {
        if (outErr) *outErr = [NSString stringWithFormat:@"读取失败：%s", strerror(errno)];
        return NO;
    }
    static uint32_t gTmpSeq = 0;
    NSString *tmp = [dst.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                     [NSString stringWithFormat:@".%@.tmp.%d.%u", dst.lastPathComponent, (int)getpid(), ++gTmpSeq]];
    int outFd = open(tmp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (outFd < 0) {
        int e = errno;
        close(inFd);
        if (outErr) *outErr = [NSString stringWithFormat:@"创建临时文件失败：%s", strerror(e)];
        return NO;
    }
    uint8_t buf[65536];
    BOOL ok = YES;
    int savedErrno = 0;
    for (;;) {
        ssize_t n = read(inFd, buf, sizeof buf);
        if (n < 0) {
            if (errno == EINTR) continue;
            ok = NO; savedErrno = errno; break;
        }
        if (n == 0) break;
        ssize_t off = 0;
        while (off < n) {
            ssize_t w = write(outFd, buf + off, (size_t)(n - off));
            if (w < 0) {
                if (errno == EINTR) continue;
                ok = NO; savedErrno = errno; break;
            }
            off += w;
        }
        if (!ok) break;
    }
    if (ok && fsync(outFd) != 0) { ok = NO; savedErrno = errno; }
    if (close(outFd) != 0 && ok) { ok = NO; savedErrno = errno; }
    close(inFd);
    if (!ok) {
        unlink(tmp.fileSystemRepresentation);
        if (outErr) *outErr = [NSString stringWithFormat:@"写入失败：%s", strerror(savedErrno)];
        return NO;
    }
    if (rename(tmp.fileSystemRepresentation, dst.fileSystemRepresentation) != 0) {
        savedErrno = errno;
        unlink(tmp.fileSystemRepresentation);
        if (outErr) *outErr = [NSString stringWithFormat:@"原子替换失败：%s", strerror(savedErrno)];
        return NO;
    }
    return YES;
}

// Asks for the folder once if the remembered/default one is gone (moved disk, renamed folder).
static NSString *ResolveGameFolder(void) {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    NSString *dir = [d stringForKey:kFolderKey] ?: kDefaultFolder.stringByExpandingTildeInPath;
    if (IsGameFolder(dir)) { [d setObject:dir forKey:kFolderKey]; return dir; }

    EnsureAppForModal();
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

static BOOL IsAllowedMountEntry(NSString *name, NSString *fullPath) {
    if ([name hasPrefix:@"."]) return NO;
    struct stat st;
    if (stat(fullPath.fileSystemRepresentation, &st) != 0 || S_ISDIR(st.st_mode)) return NO;
    if ([name isEqualToString:@"font"] || [name isEqualToString:@"video_op"] || [name isEqualToString:@"video_ed"])
        return YES;
    return [name.pathExtension.lowercaseString isEqualToString:@"dat"];
}

// Narrowed Mount/: only runtime data files (*.dat, font, video_op, video_ed) are symlinked, excluding Windows
// Managed/, Plugins/, Resources/, data.unity3d, and backup folders. Mount/font prefers the bundled Metal-patched
// font AssetBundle (Contents/Resources/Data/font) so boot emits zero TextMeshPro shader ERROR logs.
// Only symlinks in Mount/ are ever replaced; user-placed real files are left alone.
static NSString *BuildMount(NSString *support, NSString *gameFolder) {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *mount = [support stringByAppendingPathComponent:@"Mount"];
    NSString *src = [gameFolder stringByAppendingPathComponent:kDataDir];
    NSError *err = nil;
    if (![fm createDirectoryAtPath:mount withIntermediateDirectories:YES attributes:nil error:&err])
        Fail([NSString stringWithFormat:@"无法创建挂载目录：%@", err.localizedDescription]);
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:src error:&err];
    if (!entries) Fail([NSString stringWithFormat:@"无法读取游戏文件夹：%@", err.localizedDescription]);

    NSString *bundledFont = [NSBundle.mainBundle.resourcePath stringByAppendingPathComponent:@"Data/font"];
    BOOL hasBundledFont = bundledFont.length > 0 && access(bundledFont.fileSystemRepresentation, R_OK) == 0;

    NSMutableDictionary<NSString *, NSString *> *wanted = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *unreadableData = [NSMutableArray array];
    for (NSString *name in [entries sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        NSString *full = [src stringByAppendingPathComponent:name];
        if (!IsAllowedMountEntry(name, full)) continue;
        wanted[name] = ([name isEqualToString:@"font"] && hasBundledFont) ? bundledFont : full;
        if (access(wanted[name].fileSystemRepresentation, R_OK) != 0) {
            [unreadableData addObject:name];
        }
    }
    if (hasBundledFont && !wanted[@"font"]) wanted[@"font"] = bundledFont;

    if (unreadableData.count > 0) {
        EnsureAppForModal();
        NSString *cmd = PermissionFixCommand(src);
        NSAlert *a = [NSAlert new];
        a.alertStyle = NSAlertStyleCritical;
        a.messageText = @"游戏资源文件缺少读取权限，无法安全启动";
        a.informativeText = [NSString stringWithFormat:
                             @"检测到以下资源封包不可读（如 000/600 权限异常），继续启动会导致画面缺失或无声：\n%@\n\n请在“终端”执行以下命令修复权限后重新打开游戏：\n\n%@",
                             FormatFileList(unreadableData), cmd];
        [a addButtonWithTitle:@"复制修复命令并退出"];
        [a addButtonWithTitle:@"在访达中打开游戏数据目录"];
        [a addButtonWithTitle:@"退出"];
        NSModalResponse resp = [a runModal];
        if (resp == NSAlertFirstButtonReturn) {
            [NSPasteboard.generalPasteboard clearContents];
            [NSPasteboard.generalPasteboard setString:cmd forType:NSPasteboardTypeString];
        } else if (resp == NSAlertSecondButtonReturn) {
            [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:src]];
        }
        exit(1);
    }

    for (NSString *name in [fm contentsOfDirectoryAtPath:mount error:nil]) {
        NSString *path = [mount stringByAppendingPathComponent:name];
        NSDictionary *attr = [fm attributesOfItemAtPath:path error:nil];
        if (![attr.fileType isEqualToString:NSFileTypeSymbolicLink]) continue;
        NSString *target = [fm destinationOfSymbolicLinkAtPath:path error:nil];
        NSString *expect = wanted[name];
        if (!expect || ![target isEqualToString:expect]) [fm removeItemAtPath:path error:nil];
    }
    for (NSString *name in wanted) {
        NSString *link = [mount stringByAppendingPathComponent:name];
        if ([fm attributesOfItemAtPath:link error:nil]) continue;
        if (![fm createSymbolicLinkAtPath:link withDestinationPath:wanted[name] error:&err])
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

static BOOL AtomicWriteDataToFile(NSData *data, NSString *dst) {
    static uint32_t gWriteSeq = 0;
    NSString *tmp = [dst.stringByDeletingLastPathComponent stringByAppendingPathComponent:
                     [NSString stringWithFormat:@".%@.tmp.%d.%u", dst.lastPathComponent, (int)getpid(), ++gWriteSeq]];
    int outFd = open(tmp.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC, 0644);
    if (outFd < 0) return NO;
    const uint8_t *bytes = (const uint8_t *)data.bytes;
    size_t len = data.length, off = 0;
    BOOL ok = YES;
    while (off < len) {
        ssize_t w = write(outFd, bytes + off, len - off);
        if (w < 0) {
            if (errno == EINTR) continue;
            ok = NO;
            break;
        }
        off += (size_t)w;
    }
    if (ok && fsync(outFd) != 0) ok = NO;
    if (close(outFd) != 0) ok = NO;
    if (!ok || rename(tmp.fileSystemRepresentation, dst.fileSystemRepresentation) != 0) {
        unlink(tmp.fileSystemRepresentation);
        return NO;
    }
    return YES;
}

// Bundled Windows full-CG saves (e.g. game/SaveData/system.dat) unlock all 191 items in IMGT while leaving GFLG
// empty ("gfl\n", flag[10]==0), which leaves Title -> Extra -> Gallery disabled. When an imported system.dat
// has >=150 unlocked IMGT items and flag[10]==0, normalize GFLG so Gallery is accessible immediately.
static BOOL NormalizeFullCgSystemDatIfNeeded(NSString *sysDatPath) {
    NSData *raw = [NSData dataWithContentsOfFile:sysDatPath];
    if (!raw || raw.length < 112) return NO;
    const uint8_t *b = (const uint8_t *)raw.bytes;
    size_t len = raw.length;
    if (memcmp(b, "SaveData", 8) != 0) return NO;

    size_t pos = 100;
    NSString *gflgStr = nil;
    NSUInteger unlockedImgt = 0;
    while (pos < len) {
        if (pos + 12 > len) return NO;
        int32_t slen = 0, ulen = 0;
        memcpy(&slen, b + pos + 4, 4);
        memcpy(&ulen, b + pos + 8, 4);
        if (ulen < 0 || (size_t)ulen > len - (pos + 12)) return NO;
        const uint8_t *payload = b + pos + 12;
        if (memcmp(b + pos, "GFLG", 4) == 0) {
            gflgStr = [[NSString alloc] initWithBytes:payload length:(NSUInteger)ulen encoding:NSUTF8StringEncoding];
        } else if (memcmp(b + pos, "IMGT", 4) == 0) {
            NSString *imgt = [[NSString alloc] initWithBytes:payload length:(NSUInteger)ulen encoding:NSASCIIStringEncoding];
            NSArray<NSString *> *parts = [imgt componentsSeparatedByString:@"|"];
            for (NSUInteger i = 0; i + 1 < parts.count; i += 2) {
                if (parts[i].length > 0 && [parts[i + 1] isEqualToString:@"1"]) unlockedImgt++;
            }
        }
        pos += 12 + (size_t)ulen;
    }
    if (pos != len || unlockedImgt < 150 || !gflgStr) return NO;

    // Parse GFLG CSV ("gfl,v0,v1,...,v10\n" or "gfl\n") and check global flag index 10.
    NSString *trimmed = [gflgStr stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSArray<NSString *> *tokens = [trimmed componentsSeparatedByString:@","];
    if (tokens.count > 11 && [tokens[11] intValue] == 1) return NO; // already unlocked

    NSMutableArray<NSString *> *newTokens = [NSMutableArray arrayWithArray:tokens];
    if (newTokens.count == 0 || ![newTokens[0] isEqualToString:@"gfl"]) {
        [newTokens removeAllObjects];
        [newTokens addObject:@"gfl"];
    }
    while (newTokens.count <= 11) [newTokens addObject:@"0"];
    newTokens[11] = @"1";
    NSData *newGflg = [[[newTokens componentsJoinedByString:@","] stringByAppendingString:@"\n"]
                       dataUsingEncoding:NSASCIIStringEncoding];
    if (!newGflg) return NO;

    NSMutableData *rebuilt = [NSMutableData dataWithBytes:b length:100];
    pos = 100;
    while (pos < len) {
        int32_t slen = 0, ulen = 0;
        memcpy(&slen, b + pos + 4, 4);
        memcpy(&ulen, b + pos + 8, 4);
        if (memcmp(b + pos, "GFLG", 4) == 0) {
            int32_t nl = (int32_t)newGflg.length;
            [rebuilt appendBytes:"GFLG" length:4];
            [rebuilt appendBytes:&nl length:4];
            [rebuilt appendBytes:&nl length:4];
            [rebuilt appendData:newGflg];
        } else {
            [rebuilt appendBytes:b + pos length:12 + (size_t)ulen];
        }
        pos += 12 + (size_t)ulen;
    }
    return AtomicWriteDataToFile(rebuilt, sysDatPath);
}

// Target of the port's own menu items; Unity's and AppKit's actions go down the responder chain (nil target).
@interface AokanaMenu : NSObject <NSMenuItemValidation, NSMenuDelegate>
@end

@implementation AokanaMenu
- (void)toggleFrameLimit:(id)sender {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    [d setBool:![d boolForKey:kLimitKey] forKey:kLimitKey];
}

- (void)forwardOrQueueEditAction:(SEL)nativeSel code:(int32_t)code sender:(id)sender {
    NSResponder *fr = NSApp.keyWindow.firstResponder;
    if (fr && [fr respondsToSelector:nativeSel]) {
        [NSApp sendAction:nativeSel to:nil from:sender];
        return;
    }
    if (IsUnityTextInputFocused()) {
        QueueUnityTextEditAction(code);
    }
}

- (void)editCut:(id)sender       { [self forwardOrQueueEditAction:@selector(cut:) code:1 sender:sender]; }
- (void)editCopy:(id)sender      { [self forwardOrQueueEditAction:@selector(copy:) code:2 sender:sender]; }
- (void)editPaste:(id)sender     { [self forwardOrQueueEditAction:@selector(paste:) code:3 sender:sender]; }
- (void)editSelectAll:(id)sender { [self forwardOrQueueEditAction:@selector(selectAll:) code:4 sender:sender]; }

- (void)openSaveFolder:(id)sender {
    NSString *dir = [SupportDir() stringByAppendingPathComponent:@"SaveData"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:dir]];
}

- (void)openBackupFolder:(id)sender {
    NSString *dir = [SupportDir() stringByAppendingPathComponent:@"Backups"];
    [NSFileManager.defaultManager createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    [NSWorkspace.sharedWorkspace openURL:[NSURL fileURLWithPath:dir]];
}

- (void)backupSavesNow:(id)sender {
    CallLibVoid("aokana_prepare_for_modal_panel");
    NSString *support = SupportDir();
    NSString *saveDir = [support stringByAppendingPathComponent:@"SaveData"];
    BOOL dirUnreadable = NO;
    NSArray<NSString *> *bad = ScanInaccessibleSaveFiles(saveDir, YES, NO, &dirUnreadable);
    if (dirUnreadable || bad.count > 0) {
        NSString *cmd = PermissionFixCommand(saveDir);
        NSAlert *a = [NSAlert new];
        a.alertStyle = NSAlertStyleWarning;
        a.messageText = @"无法备份：存在不可读的存档文件";
        a.informativeText = [NSString stringWithFormat:@"以下文件缺少读取权限：%@\n\n请先在“终端”执行以下命令修复权限：\n\n%@",
                             bad.count ? FormatFileList(bad) : saveDir, cmd];
        [a addButtonWithTitle:@"复制修复命令"];
        [a addButtonWithTitle:@"关闭"];
        if ([a runModal] == NSAlertFirstButtonReturn) {
            [NSPasteboard.generalPasteboard clearContents];
            [NSPasteboard.generalPasteboard setString:cmd forType:NSPasteboardTypeString];
        }
        CallLibVoid("aokana_finish_modal_panel");
        return;
    }
    NSString *zipPath = nil, *errMsg = nil;
    if (!CreateSaveBackupZip(support, @"manual", &zipPath, &errMsg)) {
        NSAlert *a = [NSAlert new];
        a.alertStyle = NSAlertStyleWarning;
        a.messageText = @"存档备份失败";
        a.informativeText = errMsg ?: @"未知错误";
        [a addButtonWithTitle:@"确定"];
        [a runModal];
        CallLibVoid("aokana_finish_modal_panel");
        return;
    }
    NSAlert *a = [NSAlert new];
    a.alertStyle = NSAlertStyleInformational;
    a.messageText = @"存档备份完成";
    a.informativeText = [NSString stringWithFormat:@"已将全部存档打包备份至：\n%@", zipPath];
    [a addButtonWithTitle:@"好"];
    [a addButtonWithTitle:@"在访达中显示"];
    if ([a runModal] == NSAlertSecondButtonReturn) {
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ [NSURL fileURLWithPath:zipPath] ]];
    }
    CallLibVoid("aokana_finish_modal_panel");
}

- (void)importWindowsSaves:(id)sender {
    CallLibVoid("aokana_prepare_for_modal_panel");
    NSOpenPanel *panel = NSOpenPanel.openPanel;
    panel.canChooseDirectories = YES;
    panel.canChooseFiles = NO;
    panel.allowsMultipleSelection = NO;
    panel.prompt = @"导入";
    panel.message = @"请选择 Windows 版的 SaveData 存档文件夹（或包含 SaveData 的游戏目录）。导入前会自动备份当前存档到 Backups/。";
    if ([panel runModal] != NSModalResponseOK || !panel.URL) {
        CallLibVoid("aokana_finish_modal_panel");
        return;
    }

    NSFileManager *fm = NSFileManager.defaultManager;
    NSString *srcDir = panel.URL.path;
    // Allow picking either SaveData itself or its parent folder.
    NSString *subSave = [srcDir stringByAppendingPathComponent:@"SaveData"];
    BOOL subIsDir = NO;
    if ([fm fileExistsAtPath:subSave isDirectory:&subIsDir] && subIsDir) {
        BOOL hasDirect = NO;
        for (NSString *n in [fm contentsOfDirectoryAtPath:srcDir error:nil]) {
            if (IsKnownSaveFileName(n)) { hasDirect = YES; break; }
        }
        if (!hasDirect) srcDir = subSave;
    }

    if (access(srcDir.fileSystemRepresentation, R_OK | X_OK) != 0) {
        NSString *cmd = PermissionFixCommand(srcDir);
        NSAlert *a = [NSAlert new];
        a.alertStyle = NSAlertStyleWarning;
        a.messageText = @"所选目录不可读取";
        a.informativeText = [NSString stringWithFormat:@"没有权限读取：\n%@\n\n可在“终端”执行以下命令修复权限后重试：\n\n%@", srcDir, cmd];
        [a addButtonWithTitle:@"复制修复命令"];
        [a addButtonWithTitle:@"关闭"];
        if ([a runModal] == NSAlertFirstButtonReturn) {
            [NSPasteboard.generalPasteboard clearContents];
            [NSPasteboard.generalPasteboard setString:cmd forType:NSPasteboardTypeString];
        }
        CallLibVoid("aokana_finish_modal_panel");
        return;
    }

    NSError *err = nil;
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:srcDir error:&err];
    if (!entries) {
        NSAlert *a = [NSAlert new];
        a.alertStyle = NSAlertStyleWarning;
        a.messageText = @"无法读取所选目录";
        a.informativeText = err.localizedDescription ?: srcDir;
        [a addButtonWithTitle:@"关闭"];
        [a runModal];
        CallLibVoid("aokana_finish_modal_panel");
        return;
    }

    NSMutableArray<NSString *> *readable = [NSMutableArray array];
    NSMutableArray<NSString *> *unreadable = [NSMutableArray array];
    for (NSString *name in [entries sortedArrayUsingSelector:@selector(localizedStandardCompare:)]) {
        if (!IsKnownSaveFileName(name)) continue;
        NSString *full = [srcDir stringByAppendingPathComponent:name];
        struct stat st;
        if (stat(full.fileSystemRepresentation, &st) == 0 && S_ISDIR(st.st_mode)) continue;
        if (access(full.fileSystemRepresentation, R_OK) == 0) [readable addObject:name];
        else [unreadable addObject:name];
    }

    if (readable.count == 0) {
        NSAlert *a = [NSAlert new];
        a.alertStyle = NSAlertStyleWarning;
        if (unreadable.count > 0) {
            NSString *cmd = PermissionFixCommand(srcDir);
            a.messageText = @"所有存档文件均无读取权限，已取消导入";
            a.informativeText = [NSString stringWithFormat:@"检测到以下不可读文件（如 000/600）：\n%@\n\n请在“终端”执行以下命令修复权限后重新导入：\n\n%@",
                                 FormatFileList(unreadable), cmd];
            [a addButtonWithTitle:@"复制修复命令"];
            [a addButtonWithTitle:@"关闭"];
            if ([a runModal] == NSAlertFirstButtonReturn) {
                [NSPasteboard.generalPasteboard clearContents];
                [NSPasteboard.generalPasteboard setString:cmd forType:NSPasteboardTypeString];
            }
        } else {
            a.messageText = @"未找到可导入的存档文件";
            a.informativeText = @"所选文件夹内没有 system.dat、vbookmark.dat 或 AoKanaExtra2_*.dat 文件。";
            [a addButtonWithTitle:@"确定"];
            [a runModal];
        }
        CallLibVoid("aokana_finish_modal_panel");
        return;
    }

    NSString *support = SupportDir();
    NSString *dstDir = [support stringByAppendingPathComponent:@"SaveData"];
    if ([srcDir.stringByStandardizingPath isEqualToString:dstDir.stringByStandardizingPath]) {
        NSAlert *a = [NSAlert new];
        a.messageText = @"所选目录已是当前存档目录";
        a.informativeText = @"无需重复导入。";
        [a addButtonWithTitle:@"确定"];
        [a runModal];
        CallLibVoid("aokana_finish_modal_panel");
        return;
    }

    // P2-03: When the folder contains BOTH global unlock data (system.dat) and slot/bookmark files,
    // offer global-only whitelist import so importing a Full-CG folder doesn't clobber existing progress slots.
    NSString *sysEntryName = nil;
    NSUInteger slotOrBookmarkCount = 0;
    for (NSString *name in readable) {
        if ([name.lowercaseString isEqualToString:@"system.dat"]) sysEntryName = name;
        else slotOrBookmarkCount++;
    }
    if (sysEntryName && slotOrBookmarkCount > 0) {
        NSAlert *modeAlert = [NSAlert new];
        modeAlert.alertStyle = NSAlertStyleInformational;
        modeAlert.messageText = @"选择导入范围";
        modeAlert.informativeText = [NSString stringWithFormat:
                                     @"所选目录同时包含全局进度（system.dat，如全 CG/回想解锁与设置）以及 %lu 个进度存档槽/语音书签。\n\n请选择导入方式（导入前均会自动备份当前存档到 Backups/）：",
                                     (unsigned long)slotOrBookmarkCount];
        [modeAlert addButtonWithTitle:@"仅导入全局进度（保留现有存档槽）"];
        [modeAlert addButtonWithTitle:@"全部导入（覆盖同名存档槽）"];
        [modeAlert addButtonWithTitle:@"取消"];
        NSModalResponse modeResp = [modeAlert runModal];
        if (modeResp == NSAlertFirstButtonReturn) {
            readable = [NSMutableArray arrayWithObject:sysEntryName];
        } else if (modeResp != NSAlertSecondButtonReturn) {
            CallLibVoid("aokana_finish_modal_panel");
            return;
        }
    }

    // Mandatory pre-import backup into Backups/ before touching SaveData/.
    NSString *backupZip = nil, *backupErr = nil;
    if (!CreateSaveBackupZip(support, @"pre-import", &backupZip, &backupErr)) {
        NSAlert *a = [NSAlert new];
        a.alertStyle = NSAlertStyleCritical;
        a.messageText = @"导入前自动备份失败，已中止导入";
        a.informativeText = [NSString stringWithFormat:@"为保护现有存档安全，未写入任何文件。\n原因：%@", backupErr ?: @"未知错误"];
        [a addButtonWithTitle:@"确定"];
        [a runModal];
        CallLibVoid("aokana_finish_modal_panel");
        return;
    }

    NSUInteger imported = 0;
    int32_t importedFlags = 0;
    BOOL unlockedFullCgGallery = NO;
    NSMutableArray<NSString *> *failed = [NSMutableArray array];
    for (NSString *name in readable) {
        NSString *srcFile = [srcDir stringByAppendingPathComponent:name];
        NSString *canon = CanonicalSaveFileName(name);
        NSString *dstFile = [dstDir stringByAppendingPathComponent:canon];
        NSString *copyErr = nil;
        if (AtomicCopyFile(srcFile, dstFile, &copyErr)) {
            imported++;
            if ([canon isEqualToString:@"system.dat"]) {
                importedFlags |= 1;
                if (NormalizeFullCgSystemDatIfNeeded(dstFile)) unlockedFullCgGallery = YES;
            } else if ([canon isEqualToString:@"vbookmark.dat"]) {
                importedFlags |= 2;
            } else if ([canon isEqualToString:@"AoKanaExtra2_999.dat"]) {
                importedFlags |= 4;
            } else {
                importedFlags |= 8;
            }
        } else {
            [failed addObject:[NSString stringWithFormat:@"%@（%@）", name, copyErr ?: @"写入失败"]];
        }
    }

    if (importedFlags != 0) {
        NSString *manifest = ComputeSaveDataManifest(dstDir, NULL);
        if (manifest.length) {
            NSString *manifestPath = [[support stringByAppendingPathComponent:@"Backups"] stringByAppendingPathComponent:@".launch_manifest"];
            [manifest writeToFile:manifestPath atomically:YES encoding:NSUTF8StringEncoding error:nil];
        }
        NotifySavesImported(importedFlags);
    }

    NSMutableString *summary = [NSMutableString stringWithFormat:
                                @"已成功导入 %lu 个存档文件，并已同步刷新至当前运行内存（退出游戏时不会被旧状态覆盖）。\n导入前原存档已自动备份至：\n%@",
                                (unsigned long)imported, backupZip];
    if (unlockedFullCgGallery) {
        [summary appendString:@"\n\n已检测到全 CG 全局存档并自动激活标题界面「EXTRA → GALLERY」鉴赏入口。"];
    }
    NSString *fixCmd = nil;
    if (unreadable.count > 0) {
        fixCmd = PermissionFixCommand(srcDir);
        [summary appendFormat:@"\n\n已跳过 %lu 个无读取权限的文件：\n%@\n修复命令：\n%@",
         (unsigned long)unreadable.count, FormatFileList(unreadable), fixCmd];
    }
    if (failed.count > 0) {
        [summary appendFormat:@"\n\n以下文件写入失败：\n%@", [failed componentsJoinedByString:@"\n"]];
    }

    NSAlert *done = [NSAlert new];
    done.alertStyle = (failed.count > 0 || unreadable.count > 0) ? NSAlertStyleWarning : NSAlertStyleInformational;
    done.messageText = imported > 0 ? @"Windows 存档导入完成" : @"存档导入未写入文件";
    done.informativeText = summary;
    [done addButtonWithTitle:@"好"];
    if (fixCmd) [done addButtonWithTitle:@"复制修复命令"];
    if ([done runModal] == NSAlertSecondButtonReturn && fixCmd) {
        [NSPasteboard.generalPasteboard clearContents];
        [NSPasteboard.generalPasteboard setString:fixCmd forType:NSPasteboardTypeString];
    }
    CallLibVoid("aokana_finish_modal_panel");
}

// Strip any AppKit-injected duplicate fullscreen/tiling item so 显示 → 进入/退出全屏幕 remains the sole fullscreen entry.
- (void)menuNeedsUpdate:(NSMenu *)menu {
    SEL sysToggle = @selector(toggleFullScreen:);
    for (NSInteger i = menu.numberOfItems - 1; i >= 0; i--) {
        NSMenuItem *item = [menu itemAtIndex:i];
        if (item.action == sysToggle) {
            [menu removeItemAtIndex:i];
        }
    }
}

- (BOOL)validateMenuItem:(NSMenuItem *)item {
    if (item.action == @selector(toggleFrameLimit:)) {
        item.state = [NSUserDefaults.standardUserDefaults boolForKey:kLimitKey] ? NSControlStateValueOn : NSControlStateValueOff;
        return YES;
    }
    if (item.action == @selector(editCut:)) {
        NSResponder *fr = NSApp.keyWindow.firstResponder;
        return (fr && [fr respondsToSelector:@selector(cut:)]) || IsUnityTextInputFocused();
    }
    if (item.action == @selector(editCopy:)) {
        NSResponder *fr = NSApp.keyWindow.firstResponder;
        return (fr && [fr respondsToSelector:@selector(copy:)]) || IsUnityTextInputFocused();
    }
    if (item.action == @selector(editPaste:)) {
        NSResponder *fr = NSApp.keyWindow.firstResponder;
        return (fr && [fr respondsToSelector:@selector(paste:)]) || IsUnityTextInputFocused();
    }
    if (item.action == @selector(editSelectAll:)) {
        NSResponder *fr = NSApp.keyWindow.firstResponder;
        return (fr && [fr respondsToSelector:@selector(selectAll:)]) || IsUnityTextInputFocused();
    }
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
    // Standard Chinese Edit menu: forwards to AppKit NSTextView in file panels AND to Unity TMP_InputField when focused.
    NSMenuItem *cutItem = Item(@"剪切", @selector(editCut:), @"x", NSEventModifierFlagCommand);
    cutItem.target = gMenuTarget;
    NSMenuItem *copyItem = Item(@"拷贝", @selector(editCopy:), @"c", NSEventModifierFlagCommand);
    copyItem.target = gMenuTarget;
    NSMenuItem *pasteItem = Item(@"粘贴", @selector(editPaste:), @"v", NSEventModifierFlagCommand);
    pasteItem.target = gMenuTarget;
    NSMenuItem *selectAllItem = Item(@"全选", @selector(editSelectAll:), @"a", NSEventModifierFlagCommand);
    selectAllItem.target = gMenuTarget;
    [bar addItem:TopMenu(@"编辑", @[
        Item(@"撤销", @selector(undo:), @"z", NSEventModifierFlagCommand),
        Item(@"重做", @selector(redo:), @"z", NSEventModifierFlagCommand | NSEventModifierFlagShift),
        NSMenuItem.separatorItem,
        cutItem,
        copyItem,
        pasteItem,
        selectAllItem,
    ])];
    // Full screen goes through Unity's own toggle (PlayerAppDelegate; sole fullscreen menu entry).
    NSMenuItem *limit = Item(@"限 60 帧（省电）", @selector(toggleFrameLimit:), nil, 0);
    limit.target = gMenuTarget;
    NSMenuItem *viewMenu = TopMenu(@"显示", @[
        Item(@"进入/退出全屏幕", NSSelectorFromString(@"ToggleFullscreen:"), @"f", NSEventModifierFlagCommand | NSEventModifierFlagControl),
        NSMenuItem.separatorItem,
        limit,
    ]);
    viewMenu.submenu.delegate = gMenuTarget;
    [bar addItem:viewMenu];

    NSMenuItem *window = TopMenu(@"窗口", @[
        Item(@"最小化", @selector(performMiniaturize:), @"m", NSEventModifierFlagCommand),
        Item(@"缩放", @selector(performZoom:), nil, 0),
    ]);
    window.submenu.delegate = gMenuTarget;
    [bar addItem:window];

    NSMenuItem *openSaves = Item(@"在访达中打开存档文件夹", @selector(openSaveFolder:), nil, 0);
    openSaves.target = gMenuTarget;
    NSMenuItem *openBackups = Item(@"在访达中打开备份文件夹", @selector(openBackupFolder:), nil, 0);
    openBackups.target = gMenuTarget;
    NSMenuItem *backupNow = Item(@"立即备份全部存档", @selector(backupSavesNow:), nil, 0);
    backupNow.target = gMenuTarget;
    NSMenuItem *importWin = Item(@"从 Windows 存档文件夹导入…", @selector(importWindowsSaves:), nil, 0);
    importWin.target = gMenuTarget;
    [bar addItem:TopMenu(@"存档与帮助", @[
        openSaves,
        openBackups,
        NSMenuItem.separatorItem,
        backupNow,
        importWin,
    ])];

    NSApp.mainMenu = bar;
}

#ifdef AOKANA_ENABLE_TEST_ACTIONS
// Test hook (compiled only when AOKANA_ENABLE_TEST_ACTIONS=1 AND isolated via AOKANA_HOME):
// AOKANA_TEST_ACTIONS="8:ToggleFullscreen:;16:terminate:" sends each action without synthesising keystrokes.
static void ScheduleTestActions(void) {
    const char *home = getenv("AOKANA_HOME");
    const char *spec = getenv("AOKANA_TEST_ACTIONS");
    if (!home || !*home || !spec || !*spec) return;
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
#endif

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        [NSUserDefaults.standardUserDefaults registerDefaults:@{ @"NSFullScreenMenuItemEverywhere": @NO, kLimitKey: @YES }];
        NSWindow.allowsAutomaticWindowTabbing = NO;              // no tab items in the 显示 / 窗口 menus
        NSString *support = SupportDir();
        NSFileManager *fm = NSFileManager.defaultManager;
        for (NSString *sub in @[ @"SaveData", @"Logs", @"Backups" ]) {
            NSError *err = nil;
            if (![fm createDirectoryAtPath:[support stringByAppendingPathComponent:sub]
               withIntermediateDirectories:YES attributes:nil error:&err]) {
                Fail([NSString stringWithFormat:@"无法创建数据目录 %@：%@", sub, err.localizedDescription]);
            }
        }
        CheckSaveDataPermissions(support);
        AutoLaunchBackupIfChanged(support);
        NSString *mount = BuildMount(support, ResolveGameFolder());
        setenv("AOKANA_DATA_PATH", mount.fileSystemRepresentation, 1);

        NSMutableArray<NSString *> *args = [NSMutableArray array];
        BOOL hasLog = NO;
        for (int i = 0; i < argc; i++) {
            NSString *a = @(argv[i]);
            if (i > 0 && [a hasPrefix:@"-psn_"]) continue;       // Finder's process serial number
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
        // Replace MainMenu.nib synchronously before launch completes to eliminate English menu bar flash.
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationWillFinishLaunchingNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            InstallChineseMenu();
        }];
        [NSNotificationCenter.defaultCenter addObserverForName:NSApplicationDidFinishLaunchingNotification object:nil
                                                         queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            if (![NSApp.mainMenu.title isEqualToString:@"主菜单"]) InstallChineseMenu();
#ifdef AOKANA_ENABLE_TEST_ACTIONS
            ScheduleTestActions();
#endif
        }];
        const char **cargv = calloc(args.count + 1, sizeof(char *));
        if (!cargv) return 1;
        for (NSUInteger i = 0; i < args.count; i++) cargv[i] = strdup(args[i].UTF8String);
        return PlayerMain((int)args.count, cargv);
    }
}
