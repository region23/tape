#pragma once
#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#define UNICODE
#define _UNICODE
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <shellapi.h>
#include <stdint.h>
#include <stdbool.h>
#include <stdlib.h>
#include <wchar.h>

#define SLICE(x) const char *x, size_t x##N
#define WIDE(x) utf16(x,x##N)
#define TRAY_MSG (WM_APP + 1)

static inline WCHAR *utf16(const char *s, size_t n) {
    if (n > INT_MAX || (n && memchr(s, 0, n))) return NULL;
    int len = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, (int)n, NULL, 0);
    if (!len && n) return NULL;
    WCHAR *t = calloc((size_t)len + 1, sizeof(WCHAR));
    if (t && len) MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s, (int)n, t, len);
    return t;
}
static inline size_t utf8(const WCHAR *s, char *out, size_t cap) {
    if (!s || !cap || cap > INT_MAX) return 0;
    int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, s, -1, out, (int)cap, NULL, NULL);
    return n > 0 ? (size_t)n - 1 : 0;
}

extern HWND tape_windows[2];
bool tray_attach(void);
void tray_detach(void);
void tape_capture_stop(void);
