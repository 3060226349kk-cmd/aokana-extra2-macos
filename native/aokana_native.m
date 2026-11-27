// macOS implementations of every native call Aokana EXTRA2 (Unity 2021.3, Windows build) makes.
// Mono's dllmap routes these module names here: aokanaproc, user32.dll, comdlg32.dll,
// kernel32.dll!GetUserDefaultUILanguage, gdiplus. aokana_mac_init is called by the AokanaMac bootstrap assembly.
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <Accelerate/Accelerate.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <dlfcn.h>
#include <os/lock.h>
#include <opusfile.h>
#include <webp/decode.h>

#define EXPORT __attribute__((visibility("default")))

static NSWindow *GameWindow(void) {
    NSWindow *w = NSApp.mainWindow ?: NSApp.keyWindow;
    if (!w) for (NSWindow *x in NSApp.windows) if (x.isVisible && x.contentView) { w = x; break; }
    return w;
}
static void OnMain(void (^block)(void)) {
    if (NSThread.isMainThread) block(); else dispatch_sync(dispatch_get_main_queue(), block);
}

#pragma mark - Application.dataPath redirect (zero-copy in-place mount)

// The launcher exports AOKANA_DATA_PATH = ~/Library/Application Support/AokanaEXTRA2/Mount, a folder of
// symlinks to the original game files. The game builds every archive path and "<dataPath>/../SaveData"
// from Application.dataPath, so redirecting that one icall mounts the data in place and puts saves
// next to the mount without any file inside the signed .app.
static char g_dataPath[PATH_MAX];
static void *(*p_mono_string_new)(void *domain, const char *text);
static void *(*p_mono_domain_get)(void);
static void *DataPathOverride(void) { return p_mono_string_new(p_mono_domain_get(), g_dataPath); }

#pragma mark - 60 fps on ProMotion (menu 显示 → 限 60 帧（省电）)

// InitEnv asks for vSyncCount 1 (and targetFrameRate 240) and never lowers it (its idle throttle, PerfToggle, is
// never switched on), so a 120 Hz panel draws 120 fps even on a still screen. While the user default LimitFrameRate
// is on (the default), the icall behind QualitySettings.vSyncCount waits at least refresh/60 vblanks per frame:
// 2 at 120 Hz, measured 56-57 fps on the title screen with GPU busy down from 67 % to 17 %. Unity's frame limiter
// is no alternative: with vsync on it paces unevenly, with vsync off the Metal layer stops syncing to the display.
// The getter keeps returning the game's value, so SysPause, which saves it, drops to 5 fps (vsync off) while
// minimised and restores it afterwards, never sees the ceiling.
typedef void (*SetIntFn)(int32_t);
typedef int32_t (*GetIntFn)(void);
static SetIntFn orig_setVsync;
static int32_t g_vsync, g_div = 1, g_hz;   // the game's vSyncCount; vblanks per frame; display refresh

static int32_t EffectiveVsync(void) { return g_vsync > 0 && g_vsync < g_div ? g_div : g_vsync; }
static void SetVsyncOverride(int32_t v) { g_vsync = v; orig_setVsync(EffectiveVsync()); }
static int32_t GetVsyncOverride(void) { return g_vsync; }

// On Unity's main thread (the AppKit main thread): at install, and after any user-default or screen change.
static void UpdateFrameCap(void) {
    NSScreen *s = GameWindow().screen ?: NSScreen.mainScreen;
    int32_t hz = s.maximumFramesPerSecond > 0 ? (int32_t)s.maximumFramesPerSecond : 60;
    int32_t div = hz > 60 && [NSUserDefaults.standardUserDefaults boolForKey:@"LimitFrameRate"] ? hz / 60 : 1;
    if (div == g_div && hz == g_hz) return;
    g_div = div; g_hz = hz;
    orig_setVsync(EffectiveVsync());
    if (div > 1) fprintf(stderr, "[AokanaMac] frame cap: %d Hz display, one frame per %d vblanks (%d fps)\n", hz, div, hz / div);
    else fprintf(stderr, "[AokanaMac] frame cap: %d Hz display, off\n", hz);
}

// Unity's implementation of an icall, looked up through the method it backs (before it is overridden).
static void *UnityIcall(void *mono, const char *klass, const char *method, int nargs) {
    void *(*name_new)(const char *) = dlsym(mono, "mono_assembly_name_new");
    void *(*loaded)(void *) = dlsym(mono, "mono_assembly_loaded");
    void *(*get_image)(void *) = dlsym(mono, "mono_assembly_get_image");
    void *(*class_from_name)(void *, const char *, const char *) = dlsym(mono, "mono_class_from_name");
    void *(*method_from_name)(void *, const char *, int) = dlsym(mono, "mono_class_get_method_from_name");
    void *(*lookup)(void *) = dlsym(mono, "mono_lookup_internal_call");
    if (!name_new || !loaded || !get_image || !class_from_name || !method_from_name || !lookup) return NULL;
    void *aname = name_new("UnityEngine.CoreModule");
    void *assembly = aname ? loaded(aname) : NULL;
    void *image = assembly ? get_image(assembly) : NULL;
    void *cls = image ? class_from_name(image, "UnityEngine", klass) : NULL;
    void *m = cls ? method_from_name(cls, method, nargs) : NULL;
    return m ? lookup(m) : NULL;
}

static BOOL InstallFrameCap(void *mono, void (*add_icall)(const char *, const void *)) {
    GetIntFn getVsync = UnityIcall(mono, "QualitySettings", "get_vSyncCount", 0);
    orig_setVsync = UnityIcall(mono, "QualitySettings", "set_vSyncCount", 1);
    if (!getVsync || !orig_setVsync) return NO;
    g_vsync = getVsync();
    add_icall("UnityEngine.QualitySettings::get_vSyncCount", (const void *)GetVsyncOverride);
    add_icall("UnityEngine.QualitySettings::set_vSyncCount", (const void *)SetVsyncOverride);
    UpdateFrameCap();
    for (NSNotificationName n in @[ NSUserDefaultsDidChangeNotification, NSWindowDidChangeScreenNotification,
                                    NSApplicationDidChangeScreenParametersNotification ])
        [NSNotificationCenter.defaultCenter addObserverForName:n object:nil queue:NSOperationQueue.mainQueue
                                                    usingBlock:^(NSNotification *note) { UpdateFrameCap(); }];
    return YES;
}

#pragma mark - Full-screen canvas on notched displays

// On a notched display a full-screen window stops below the menu-bar band (1728×1084 pt of the 16-inch MacBook
// Pro's 1728×1117), but Screen.currentResolution reports the whole panel. The game asks for full screen at
// currentResolution (EngineMain.InitEnv / ResizeGameWindow), so Unity rendered 3456×2234 and shrank it into the
// 3456×2168 canvas (0.97×: softer text, 51 px side bars). Reporting the canvas height makes full screen 1:1.
typedef struct { int32_t width, height, refreshRate; } UnityResolution;
static void (*orig_currentResolution)(UnityResolution *);
static int32_t g_loggedCanvas;
static void CurrentResolutionOverride(UnityResolution *r) {
    orig_currentResolution(r);
    NSWindow *w = GameWindow();
    NSScreen *s = w.screen ?: NSScreen.mainScreen;
    NSRect f = s.frame, wf = w.frame;
    CGFloat scale = s.backingScaleFactor, top = s.safeAreaInsets.top;
    if (top <= 0 || r->width != (int32_t)lround(f.size.width * scale)) return;
    // A full-screen window starts below the menu bar, 1 pt taller than the notch (33 pt here). A settled full-screen
    // window shows the band directly; otherwise menuBarHeight knows it, also while the bar is hidden (visibleFrame
    // in a full-screen space stops at the notch instead).
    CGFloat band = MAX(NSApp.mainMenu.menuBarHeight, top);
    if (w && (w.styleMask & NSWindowStyleMaskFullScreen) && wf.size.width == f.size.width && NSMinY(wf) == NSMinY(f))
        band = NSMaxY(f) - NSMaxY(wf);
    int32_t h = (int32_t)lround((f.size.height - band) * scale);
    // Unity reports its own current resolution while in full screen (the one saved in PlayerPrefs at launch),
    // so anything taller than the canvas is clamped, whether it is the panel or a value saved by an older build.
    if (r->height <= h) return;
    if (h != g_loggedCanvas) {
        g_loggedCanvas = h;
        fprintf(stderr, "[AokanaMac] full-screen canvas %dx%d (reported %dx%d)\n", r->width, h, r->width, r->height);
    }
    r->height = h;
}
static BOOL InstallCanvasFix(void *mono, void (*add_icall)(const char *, const void *)) {
    orig_currentResolution = UnityIcall(mono, "Screen", "get_currentResolution_Injected", 1);
    if (!orig_currentResolution) return NO;
    add_icall("UnityEngine.Screen::get_currentResolution_Injected", (const void *)CurrentResolutionOverride);
    return YES;
}

// 1 = data path redirected; 0 = no AOKANA_DATA_PATH; -1 = Mono's embedding API is missing. The frame cap and the
// canvas fix need Unity's scripting thread to be the AppKit main thread (it is) and log their own state.
EXPORT int32_t aokana_mac_init(void) {
    const char *dp = getenv("AOKANA_DATA_PATH");
    if (!dp || !*dp) return 0;
    void *mono = dlopen("@executable_path/../Frameworks/libmonobdwgc-2.0.dylib", RTLD_NOLOAD | RTLD_LAZY);
    if (!mono) mono = RTLD_DEFAULT;
    p_mono_string_new = dlsym(mono, "mono_string_new");
    p_mono_domain_get = dlsym(mono, "mono_domain_get");
    void (*add_icall)(const char *, const void *) = dlsym(mono, "mono_add_internal_call");
    if (!p_mono_string_new || !p_mono_domain_get || !add_icall) return -1;
    strlcpy(g_dataPath, dp, sizeof g_dataPath);
    add_icall("UnityEngine.Application::get_dataPath", (const void *)DataPathOverride);
    if (!NSThread.isMainThread) fprintf(stderr, "[AokanaMac] not on the main thread: frame cap and canvas fix skipped\n");
    else {
        if (!InstallFrameCap(mono, add_icall)) fprintf(stderr, "[AokanaMac] frame cap: Unity icalls not found\n");
        if (!InstallCanvasFix(mono, add_icall)) fprintf(stderr, "[AokanaMac] canvas fix: Unity icall not found\n");
    }
    return 1;
}

#pragma mark - aokanaproc: WebP

// Mirrors the original: non-RIFF input returns 1; out == NULL returns (w << 16) | h;
// otherwise decodes straight-alpha RGBA (MODE_RGBA) and returns 0 on success, 1 on failure.
// The caller passes the last row of an RGBA32 buffer with stride -w*4 (bottom-up rows for Unity).
EXPORT int32_t decodewebp(const uint8_t *raw, int32_t rawlen, uint8_t *out, int32_t outlen, int32_t stride) {
    if (!raw || rawlen <= 0) return 0;
    if (raw[0] != 'R') return 1;
    int w = 0, h = 0;
    WebPGetInfo(raw, (size_t)rawlen, &w, &h);
    if (!out) return (int32_t)(((uint32_t)w << 16) | ((uint32_t)h & 0xFFFFu));
    return WebPDecodeRGBAInto(raw, (size_t)rawlen, out, (size_t)outlen, stride) ? 0 : 1;
}

#pragma mark - aokanaproc: Ogg Opus (libopus 1.3.1 + opusfile)

typedef struct { OggOpusFile *of; int channels; os_unfair_lock lock; } OpDec;

// data stays pinned by OpusStream until opdec_free, so opusfile reads it in place.
EXPORT void *opdec_load(const uint8_t *data, int32_t len) {
    if (!data || len <= 0) return NULL;
    int err = 0;
    OggOpusFile *of = op_open_memory(data, (size_t)len, &err);
    if (!of) return NULL;
    OpDec *d = calloc(1, sizeof *d);
    d->of = of; d->channels = op_channel_count(of, -1); d->lock = OS_UNFAIR_LOCK_INIT;
    return d;
}
// l = length in samples per channel, f = 48000, c = channel count.
EXPORT int32_t opdec_info(OpDec *d, int32_t *l, int32_t *f, int32_t *c) {
    if (!d) return 0;
    os_unfair_lock_lock(&d->lock);
    ogg_int64_t total = op_pcm_total(d->of, -1);
    os_unfair_lock_unlock(&d->lock);
    if (l) *l = total < 0 ? 0 : (int32_t)total;
    if (f) *f = 48000;
    if (c) *c = d->channels;
    return 1;
}
// n = floats available (frames * channels). Fills interleaved float PCM, zero-pads past the end,
// returns frames decoded (0 at end of stream; the caller then seeks back to 0).
EXPORT int32_t opdec_read(OpDec *d, float *pcm, int32_t n) {
    if (!d || !pcm || n <= 0) return 0;
    int got = 0;
    os_unfair_lock_lock(&d->lock);
    while (got < n) {
        int r = op_read_float(d->of, pcm + got, n - got, NULL);
        if (r == OP_HOLE) continue;
        if (r <= 0) break;
        got += r * d->channels;
    }
    os_unfair_lock_unlock(&d->lock);
    if (got < n) memset(pcm + got, 0, (size_t)(n - got) * sizeof(float));
    return d->channels > 0 ? got / d->channels : 0;
}
EXPORT int32_t opdec_seek(OpDec *d, int32_t p) {
    if (!d) return -1;
    os_unfair_lock_lock(&d->lock);
    int r = op_pcm_seek(d->of, p < 0 ? 0 : p);
    os_unfair_lock_unlock(&d->lock);
    return r;
}
EXPORT void opdec_free(OpDec *d) {
    if (!d) return;
    op_free(d->of);
    free(d);
}

#pragma mark - aokanaproc: InitAspect

// The original subclasses the Win32 window to keep 16:9 while the user drags the frame
// (and listens for NekoNyan-updater messages, which do not exist on macOS).
typedef struct { void *hwnd; void *cb_exit; void *cb_resume; } ManagedParams;
EXPORT void InitAspect(ManagedParams p) {
    (void)p;
    OnMain(^{ GameWindow().contentAspectRatio = NSMakeSize(16, 9); });
}

#pragma mark - user32 / kernel32

typedef struct { int32_t x, y; } POINT32;

EXPORT intptr_t FindWindow(const char *cls, const char *title) { (void)cls; (void)title; return 1; }

// The game's only title is its English product name (PlatformApi.InitWin32; SetTitle has no callers), so the
// window takes the app's Chinese name instead, like the Dock and the menu bar.
EXPORT int32_t SetWindowText(intptr_t hwnd, const char *text) {
    (void)hwnd;
    if (!text) return 0;
    NSString *s = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [NSString stringWithUTF8String:text];
    if (!s) return 0;
    OnMain(^{ GameWindow().title = s; });
    return 1;
}

// Minimised (or the whole app hidden with ⌘H) = the game window is not visible; the game pauses audio.
EXPORT int32_t IsIconic(intptr_t hwnd) {
    (void)hwnd;
    __block BOOL r = NO;
    OnMain(^{ NSWindow *w = GameWindow(); r = (w && w.isMiniaturized) || NSApp.isHidden; });
    return r ? 1 : 0;
}

// "Screen" coordinates = CoreGraphics global coordinates (top-left origin, points) * backing scale,
// so client offsets map 1:1 to Unity's pixel-based Screen coordinates on Retina displays.
static CGFloat WindowScale(void) {
    __block CGFloat s = 1;
    OnMain(^{ NSWindow *w = GameWindow(); s = w ? w.backingScaleFactor : NSScreen.mainScreen.backingScaleFactor; });
    return s > 0 ? s : 1;
}
EXPORT int32_t GetCursorPos(POINT32 *p) {
    if (!p) return 0;
    CGEventRef e = CGEventCreate(NULL);
    if (!e) return 0;
    CGPoint loc = CGEventGetLocation(e);
    CFRelease(e);
    CGFloat s = WindowScale();
    p->x = (int32_t)lround(loc.x * s); p->y = (int32_t)lround(loc.y * s);
    return 1;
}
EXPORT int32_t SetCursorPos(int32_t x, int32_t y) {
    CGFloat s = WindowScale();
    if (CGWarpMouseCursorPosition(CGPointMake(x / s, y / s)) != kCGErrorSuccess) return 0;
    CGAssociateMouseAndMouseCursorPosition(true);
    return 1;
}
EXPORT int32_t ClientToScreen(intptr_t hwnd, POINT32 *p) {
    (void)hwnd;
    if (!p) return 0;
    __block BOOL ok = NO; __block CGFloat ox = 0, oy = 0, s = 1;
    OnMain(^{
        NSWindow *w = GameWindow();
        if (!w) return;
        NSRect cr = [w contentRectForFrameRect:w.frame];
        CGFloat primaryH = NSScreen.screens.firstObject.frame.size.height;
        ox = cr.origin.x; oy = primaryH - (cr.origin.y + cr.size.height); s = w.backingScaleFactor; ok = YES;
    });
    if (!ok) return 0;
    p->x += (int32_t)lround(ox * s); p->y += (int32_t)lround(oy * s);
    return 1;
}

EXPORT uint16_t GetUserDefaultUILanguage(void) {
    NSString *l = NSLocale.preferredLanguages.firstObject ?: @"en";
    if ([l hasPrefix:@"zh-Hant-HK"] || [l hasPrefix:@"zh-Hant-MO"] || [l hasPrefix:@"zh-HK"]) return 0x0C04;
    if ([l hasPrefix:@"zh-Hant"] || [l hasPrefix:@"zh-TW"]) return 0x0404;
    if ([l hasPrefix:@"zh"]) return 0x0804;
    if ([l hasPrefix:@"ja"]) return 0x0411;
    if ([l hasPrefix:@"ko"]) return 0x0412;
    return 0x0409;
}

#pragma mark - comdlg32: GetOpenFileNameW / GetSaveFileNameW (Sprite Viewer import / save)

// OpenFileName as Mono lays it out on 64-bit (sequential, natural alignment).
// Its string fields are CharSet.Auto: UTF-8 under Mono on macOS; UTF-16 is detected and handled too.
typedef struct {
    int32_t lStructSize; void *hwndOwner; void *hInstance;
    char *lpstrFilter; char *lpstrCustomFilter; int32_t nMaxCustFilter; int32_t nFilterIndex;
    char *lpstrFile; int32_t nMaxFile; char *lpstrFileTitle; int32_t nMaxFileTitle;
    char *lpstrInitialDir; char *lpstrTitle; int32_t Flags; int16_t nFileOffset; int16_t nFileExtension;
    char *lpstrDefExt; void *lCustData; void *lpfnHook; char *lpTemplateName; void *pvReserved;
    int32_t dwReserved; int32_t FlagsEx;
} OFN;

static BOOL IsWide(const char *s) { return s && s[0] && s[1] == 0; }
// Reads one NUL-terminated item at *pos (advancing past it); nil at the double-NUL end.
static NSString *NextItem(const char *base, BOOL wide, size_t *pos) {
    if (!base) return nil;
    if (wide) {
        const uint16_t *u = (const uint16_t *)base + *pos; size_t n = 0;
        while (u[n]) n++;
        if (!n) return nil;
        *pos += n + 1;
        return [NSString stringWithCharacters:u length:n];
    }
    const char *c = base + *pos; size_t n = strlen(c);
    if (!n) return nil;
    *pos += n + 1;
    return [NSString stringWithUTF8String:c];
}
static NSString *Str(const char *s) {
    if (!s || !s[0]) return nil;
    size_t pos = 0; return NextItem(s, IsWide(s), &pos);
}
// "Image (.png, .jpg)\0*.png;*.jpg\0\0" -> {png, jpg}
static NSArray<NSString *> *FilterExtensions(const char *filter) {
    NSMutableArray *exts = [NSMutableArray array];
    BOOL wide = IsWide(filter); size_t pos = 0;
    for (;;) {
        NSString *label = NextItem(filter, wide, &pos); if (!label) break;
        NSString *pattern = NextItem(filter, wide, &pos); if (!pattern) break;
        for (NSString *p in [pattern componentsSeparatedByString:@";"]) {
            NSString *e = [[p stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet]
                           stringByReplacingOccurrencesOfString:@"*." withString:@""];
            if (e.length && ![e isEqualToString:@"*"]) [exts addObject:e.lowercaseString];
        }
    }
    return exts;
}
// The output buffer starts as all NULs, so its encoding is taken from the caller's other strings.
static int32_t WritePath(OFN *o, NSString *path) {
    if (!o->lpstrFile || o->nMaxFile <= 1) return 0;
    if (IsWide(o->lpstrFilter) || IsWide(o->lpstrTitle)) {
        NSUInteger n = MIN(path.length, (NSUInteger)o->nMaxFile - 1);
        [path getCharacters:(unichar *)o->lpstrFile range:NSMakeRange(0, n)];
        ((unichar *)o->lpstrFile)[n] = 0;
    } else {
        const char *u = path.fileSystemRepresentation;
        if (strlen(u) >= (size_t)o->nMaxFile) return 0;
        strlcpy(o->lpstrFile, u, (size_t)o->nMaxFile);
    }
    return 1;
}
static NSArray<UTType *> *TypesFor(NSArray<NSString *> *exts) {
    NSMutableArray *t = [NSMutableArray array];
    for (NSString *e in exts) { UTType *u = [UTType typeWithFilenameExtension:e]; if (u) [t addObject:u]; }
    return t;
}
EXPORT int32_t GetOpenFileNameW(OFN *o) {
    if (!o) return 0;
    __block int32_t ok = 0;
    OnMain(^{
        NSOpenPanel *p = NSOpenPanel.openPanel;
        p.canChooseFiles = YES; p.canChooseDirectories = NO; p.allowsMultipleSelection = NO;
        NSString *title = Str(o->lpstrTitle); if (title) p.message = title;
        NSArray *types = TypesFor(FilterExtensions(o->lpstrFilter)); if (types.count) p.allowedContentTypes = types;
        if ([p runModal] == NSModalResponseOK && p.URL) ok = WritePath(o, p.URL.path);
    });
    return ok;
}
EXPORT int32_t GetSaveFileNameW(OFN *o) {
    if (!o) return 0;
    __block int32_t ok = 0;
    OnMain(^{
        NSSavePanel *p = NSSavePanel.savePanel;
        NSString *title = Str(o->lpstrTitle); if (title) p.message = title;
        NSArray *exts = FilterExtensions(o->lpstrFilter);
        NSArray *types = TypesFor(exts); if (types.count) p.allowedContentTypes = types;
        NSString *preset = Str(o->lpstrFile); if (preset) p.nameFieldStringValue = preset.lastPathComponent;
        if ([p runModal] == NSModalResponseOK && p.URL) ok = WritePath(o, p.URL.path);
    });
    return ok;
}

#pragma mark - gdiplus subset used by Mono's System.Drawing for the save thumbnail

// ScreenCap.TakePicRT: Bitmap(1280,720,-stride,Format24bppRgb,scan0) -> Bitmap(480,270,Format24bppRgb)
// -> Graphics.FromImage + HighQualityBicubic DrawImage -> Image.Save(stream, JPEG encoder, Quality).
enum { GpOk = 0, GpInvalidParameter = 2, GpNotImplemented = 6 };
enum { PF24bppRGB = 0x21808, PF32bppRGB = 0x22009, PF32bppARGB = 0x26200A, PF32bppPARGB = 0xE200B };

typedef struct { int32_t w, h, stride, format, bpp; uint8_t *scan0, *owned; } GpBitmap;
typedef struct { GpBitmap *target; int32_t interpolation, pixelOffset, smoothing; } GpGraphics;

static int BytesPerPixel(int32_t f) {
    switch (f) { case PF24bppRGB: return 3; case PF32bppRGB: case PF32bppARGB: case PF32bppPARGB: return 4; }
    return 0;
}
EXPORT int32_t GdiplusStartup(uint64_t *token, const void *input, void *output) { (void)input; (void)output; if (token) *token = 1; return GpOk; }
EXPORT void GdiplusShutdown(uint64_t *token) { (void)token; }

EXPORT int32_t GdipCreateBitmapFromScan0(int32_t w, int32_t h, int32_t stride, int32_t format, uint8_t *scan0, GpBitmap **out) {
    int bpp = BytesPerPixel(format);
    if (!out || w <= 0 || h <= 0 || !bpp) return GpInvalidParameter;
    GpBitmap *b = calloc(1, sizeof *b);
    b->w = w; b->h = h; b->format = format; b->bpp = bpp;
    if (scan0) { b->scan0 = scan0; b->stride = stride; }
    else { b->stride = (w * bpp + 3) & ~3; b->owned = calloc((size_t)b->stride * (size_t)h, 1); b->scan0 = b->owned; }
    *out = b;
    return GpOk;
}
EXPORT int32_t GdipDisposeImage(GpBitmap *b) { if (b) { free(b->owned); free(b); } return GpOk; }
EXPORT int32_t GdipGetImageWidth(GpBitmap *b, uint32_t *w) { if (!b || !w) return GpInvalidParameter; *w = (uint32_t)b->w; return GpOk; }
EXPORT int32_t GdipGetImageHeight(GpBitmap *b, uint32_t *h) { if (!b || !h) return GpInvalidParameter; *h = (uint32_t)b->h; return GpOk; }
EXPORT int32_t GdipGetImagePixelFormat(GpBitmap *b, int32_t *f) { if (!b || !f) return GpInvalidParameter; *f = b->format; return GpOk; }
EXPORT int32_t GdipGetImageGraphicsContext(GpBitmap *b, GpGraphics **g) {
    if (!b || !g) return GpInvalidParameter;
    GpGraphics *x = calloc(1, sizeof *x); x->target = b; *g = x; return GpOk;
}
EXPORT int32_t GdipDeleteGraphics(GpGraphics *g) { free(g); return GpOk; }
EXPORT int32_t GdipSetInterpolationMode(GpGraphics *g, int32_t m) { if (!g) return GpInvalidParameter; g->interpolation = m; return GpOk; }
EXPORT int32_t GdipSetPixelOffsetMode(GpGraphics *g, int32_t m) { if (!g) return GpInvalidParameter; g->pixelOffset = m; return GpOk; }
EXPORT int32_t GdipSetSmoothingMode(GpGraphics *g, int32_t m) { if (!g) return GpInvalidParameter; g->smoothing = m; return GpOk; }
EXPORT int32_t GdipSetVisibleClip_linux(GpGraphics *g, void *rect) { (void)g; (void)rect; return GpOk; }
EXPORT int32_t GdipDisposeImageAttributes(void *a) { (void)a; return GpOk; }

// GDI+ pixel memory (B,G,R[,A]) <-> vImage ARGB8888 buffers (A,R,G,B), honouring negative strides.
static void ToARGB(const GpBitmap *b, uint8_t *dst) {
    for (int y = 0; y < b->h; y++) {
        const uint8_t *row = b->scan0 + (ptrdiff_t)y * b->stride;
        uint8_t *o = dst + (size_t)y * (size_t)b->w * 4;
        for (int x = 0; x < b->w; x++, row += b->bpp, o += 4) {
            o[0] = b->bpp == 4 && b->format != PF32bppRGB ? row[3] : 255; o[1] = row[2]; o[2] = row[1]; o[3] = row[0];
        }
    }
}
EXPORT int32_t GdipDrawImageRectI(GpGraphics *g, GpBitmap *src, int32_t x, int32_t y, int32_t w, int32_t h) {
    if (!g || !g->target || !src || w <= 0 || h <= 0) return GpInvalidParameter;
    GpBitmap *dst = g->target;
    uint8_t *in = malloc((size_t)src->w * (size_t)src->h * 4), *out = malloc((size_t)w * (size_t)h * 4);
    ToARGB(src, in);
    vImage_Buffer vi = { in, (vImagePixelCount)src->h, (vImagePixelCount)src->w, (size_t)src->w * 4 };
    vImage_Buffer vo = { out, (vImagePixelCount)h, (vImagePixelCount)w, (size_t)w * 4 };
    vImage_Error e = vImageScale_ARGB8888(&vi, &vo, NULL, kvImageHighQualityResampling | kvImageEdgeExtend);
    if (e == kvImageNoError) {
        for (int yy = 0; yy < h; yy++) {
            int ty = y + yy; if (ty < 0 || ty >= dst->h) continue;
            uint8_t *row = dst->scan0 + (ptrdiff_t)ty * dst->stride;
            const uint8_t *p = out + (size_t)yy * (size_t)w * 4;
            for (int xx = 0; xx < w; xx++, p += 4) {
                int tx = x + xx; if (tx < 0 || tx >= dst->w) continue;
                uint8_t *q = row + tx * dst->bpp;
                q[0] = p[3]; q[1] = p[2]; q[2] = p[1];
                if (dst->bpp == 4) q[3] = dst->format == PF32bppRGB ? 255 : p[0];
            }
        }
    }
    free(in); free(out);
    return e == kvImageNoError ? GpOk : GpInvalidParameter;
}

// Encoders: JPEG (what the game looks up by FormatID) and PNG.
typedef struct {
    uint8_t Clsid[16]; uint8_t FormatID[16];
    const uint16_t *CodecName, *DllName, *FormatDescription, *FilenameExtension, *MimeType;
    int32_t Flags, Version, SigCount, SigSize;
    const uint8_t *SigPattern, *SigMask;
} GpCodecInfo;
#define GUIDBYTES(a, b, c, d0, d1, d2, d3, d4, d5, d6, d7) \
    { (a) & 0xFF, ((a) >> 8) & 0xFF, ((a) >> 16) & 0xFF, ((a) >> 24) & 0xFF, (b) & 0xFF, ((b) >> 8) & 0xFF, \
      (c) & 0xFF, ((c) >> 8) & 0xFF, d0, d1, d2, d3, d4, d5, d6, d7 }
static const uint8_t kJpegEncoder[16] = GUIDBYTES(0x557CF401u, 0x1A04, 0x11D3, 0x9A, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E);
static const uint8_t kPngEncoder[16]  = GUIDBYTES(0x557CF406u, 0x1A04, 0x11D3, 0x9A, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E);
static const uint8_t kJpegFormat[16]  = GUIDBYTES(0xB96B3CAEu, 0x0728, 0x11D3, 0x9D, 0x7B, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E);
static const uint8_t kPngFormat[16]   = GUIDBYTES(0xB96B3CAFu, 0x0728, 0x11D3, 0x9D, 0x7B, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E);
static const uint8_t kQualityParam[16] = GUIDBYTES(0x1D5BE4B5u, 0xFA4A, 0x452D, 0x9C, 0xDD, 0x5D, 0xB3, 0x51, 0x05, 0xE7, 0xEB);
static const uint16_t uJpegName[] = u"Built-in JPEG Codec", uPngName[] = u"Built-in PNG Codec", uDll[] = u"",
    uJpegDesc[] = u"JPEG", uPngDesc[] = u"PNG", uJpegExt[] = u"*.JPG;*.JPEG;*.JPE;*.JFIF", uPngExt[] = u"*.PNG",
    uJpegMime[] = u"image/jpeg", uPngMime[] = u"image/png";

EXPORT int32_t GdipGetImageEncodersSize(int32_t *num, int32_t *size) {
    if (!num || !size) return GpInvalidParameter;
    *num = 2; *size = (int32_t)(2 * sizeof(GpCodecInfo)); return GpOk;
}
EXPORT int32_t GdipGetImageEncoders(int32_t num, int32_t size, GpCodecInfo *out) {
    if (!out || num < 2 || size < (int32_t)(2 * sizeof(GpCodecInfo))) return GpInvalidParameter;
    memset(out, 0, 2 * sizeof(GpCodecInfo));
    memcpy(out[0].Clsid, kJpegEncoder, 16); memcpy(out[0].FormatID, kJpegFormat, 16);
    out[0].CodecName = uJpegName; out[0].DllName = uDll; out[0].FormatDescription = uJpegDesc;
    out[0].FilenameExtension = uJpegExt; out[0].MimeType = uJpegMime;
    memcpy(out[1].Clsid, kPngEncoder, 16); memcpy(out[1].FormatID, kPngFormat, 16);
    out[1].CodecName = uPngName; out[1].DllName = uDll; out[1].FormatDescription = uPngDesc;
    out[1].FilenameExtension = uPngExt; out[1].MimeType = uPngMime;
    for (int i = 0; i < 2; i++) { out[i].Flags = 0x10007; out[i].Version = 1; }  // Encoder|Decoder|SupportBitmap|Builtin
    return GpOk;
}

// EncoderParameters as Mono writes them: int32 Count, then Count x {Guid, uint32 n, int32 type, void* value}
// packed right after the count (no padding).
static int QualityFrom(const uint8_t *params, int fallback) {
    if (!params) return fallback;
    int32_t count; memcpy(&count, params, 4);
    for (int i = 0; i < count; i++) {
        const uint8_t *p = params + 4 + (size_t)i * 32;
        if (memcmp(p, kQualityParam, 16)) continue;
        void *value; memcpy(&value, p + 24, sizeof value);
        if (value) { int32_t q; memcpy(&q, value, 4); return q < 0 ? 0 : q > 100 ? 100 : q; }
    }
    return fallback;
}
typedef int32_t (*PutBytesFn)(const void *buf, int32_t len);
EXPORT int32_t GdipSaveImageToDelegate_linux(GpBitmap *img, void *getBytes, PutBytesFn putBytes, void *seek,
                                             void *close, void *size, const uint8_t *clsid, const uint8_t *params) {
    (void)getBytes; (void)seek; (void)close; (void)size;
    if (!img || !putBytes || !clsid) return GpInvalidParameter;
    BOOL jpeg = !memcmp(clsid, kJpegEncoder, 16), png = !memcmp(clsid, kPngEncoder, 16);
    if (!jpeg && !png) return GpNotImplemented;
    size_t w = (size_t)img->w, h = (size_t)img->h;
    uint8_t *rgba = malloc(w * h * 4);
    for (size_t y = 0; y < h; y++) {
        const uint8_t *row = img->scan0 + (ptrdiff_t)y * img->stride;
        uint8_t *o = rgba + y * w * 4;
        for (size_t x = 0; x < w; x++, row += img->bpp, o += 4) {
            o[0] = row[2]; o[1] = row[1]; o[2] = row[0];
            o[3] = img->bpp == 4 && img->format != PF32bppRGB ? row[3] : 255;
        }
    }
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef dp = CGDataProviderCreateWithData(NULL, rgba, w * h * 4, NULL);
    CGImageRef cg = CGImageCreate(w, h, 8, 32, w * 4, cs, kCGImageAlphaLast | kCGBitmapByteOrderDefault,
                                  dp, NULL, false, kCGRenderingIntentDefault);
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef d = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data,
                                                               (__bridge CFStringRef)(jpeg ? @"public.jpeg" : @"public.png"), 1, NULL);
    NSDictionary *opts = jpeg ? @{ (__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @(QualityFrom(params, 75) / 100.0) } : @{};
    BOOL ok = NO;
    if (d && cg) { CGImageDestinationAddImage(d, cg, (__bridge CFDictionaryRef)opts); ok = CGImageDestinationFinalize(d); }
    if (d) CFRelease(d);
    CGImageRelease(cg); CGDataProviderRelease(dp); CGColorSpaceRelease(cs); free(rgba);
    if (!ok) return GpInvalidParameter;
    const uint8_t *bytes = data.bytes; NSUInteger left = data.length;
    while (left) {
        int32_t chunk = (int32_t)MIN(left, (NSUInteger)65536);
        int32_t n = putBytes(bytes, chunk);
        if (n <= 0) return GpInvalidParameter;
        bytes += n; left -= (NSUInteger)n;
    }
    return GpOk;
}
