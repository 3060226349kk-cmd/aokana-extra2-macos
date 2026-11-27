// macOS stand-ins for the native calls Aokana EXTRA2 makes (smoke-test level).
// aokanaproc: WebP is real (libwebp); Opus and InitAspect are placeholders for now.
// user32 / comdlg32 / kernel32: harmless defaults so PlatformApi initialises.
#include <stdint.h>
#include <stddef.h>
#include <webp/decode.h>
#include <stdio.h>
static int nlog = 0;
#define TRACE(...) do { if (getenv("AOKANA_SHIM_TRACE") && nlog++ < 400) { fprintf(stderr, "[shim] " __VA_ARGS__); fputc(10, stderr); } } while (0)
#include <stdlib.h>
#define EXPORT __attribute__((visibility("default")))

// WebP.Info passes out == NULL and unpacks (w << 16) | h.
// WebP.DecodeToTex passes out = last row of an RGBA32 buffer and stride = -w*4 (bottom-up for Unity).
EXPORT int decodewebp(const uint8_t *raw, int rawlen, uint8_t *out, int outlen, int stride) {
    if (!raw || rawlen <= 0) return 0;
    if (!out) {
        int w = 0, h = 0;
        if (!WebPGetInfo(raw, (size_t)rawlen, &w, &h)) { TRACE("webp info FAILED len=%d", rawlen); return 0; }
        TRACE("webp info %dx%d", w, h);
        return (w << 16) | (h & 0xFFFF);
    }
    int ok = WebPDecodeRGBAInto(raw, (size_t)rawlen, out, (size_t)outlen, stride) != NULL;
    TRACE("webp decode stride=%d -> %s", stride, ok ? "ok" : "FAILED");
    return ok;
}
EXPORT void InitAspect(void) { TRACE("InitAspect"); }
EXPORT void *opdec_load(const void *data, int len) { (void)data; TRACE("opdec_load len=%d (stub)", len); return NULL; }
EXPORT int opdec_info(void *s, int *l, int *f, int *c) { (void)s; (void)l; (void)f; (void)c; return 0; }
EXPORT int opdec_read(void *s, float *pcm, int n) { (void)s; (void)pcm; (void)n; return 0; }
EXPORT int opdec_seek(void *s, int p) { (void)s; (void)p; return 0; }
EXPORT void opdec_free(void *s) { (void)s; }

typedef struct { int32_t x, y; } POINT32;
EXPORT intptr_t FindWindow(const char *cls, const char *name) { (void)cls; (void)name; return 1; }
EXPORT int32_t SetWindowText(intptr_t hwnd, const char *s) { (void)hwnd; TRACE("SetWindowText \"%s\"", s ? s : "(null)"); return 1; }
EXPORT int32_t IsIconic(intptr_t hwnd) { (void)hwnd; return 0; }
EXPORT int32_t GetCursorPos(POINT32 *p) { if (p) { p->x = 0; p->y = 0; } return 0; }
EXPORT int32_t SetCursorPos(int32_t x, int32_t y) { (void)x; (void)y; return 0; }
EXPORT int32_t ClientToScreen(intptr_t hwnd, POINT32 *p) { (void)hwnd; (void)p; return 0; }
EXPORT int32_t GetOpenFileNameW(void *ofn) { (void)ofn; return 0; }
EXPORT int32_t GetSaveFileNameW(void *ofn) { (void)ofn; return 0; }
EXPORT uint16_t GetUserDefaultUILanguage(void) { TRACE("GetUserDefaultUILanguage -> 0x0804"); return 0x0804; }  // zh-CN
