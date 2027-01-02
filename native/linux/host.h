#pragma once

#include <gtk/gtk.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#define SLICE(name) const char *name, size_t name##N

// Blood lends counted UTF-8 bytes for the duration of a call. GTK needs
// NUL-terminated strings. Never interpret a prefix of a path as the whole path.
static inline char *tape_string(const char *s, size_t n) {
    if (!n) return g_strdup("");
    if (n > G_MAXSSIZE || !g_utf8_validate(s, n, NULL)) return NULL;
    return g_strndup(s, n);
}
static inline size_t tape_utf8(const char *s, char *out, size_t cap) {
    if (!s || !g_utf8_validate(s, -1, NULL)) return 0;
    size_t n = strlen(s);
    if (n > cap) return 0;
    if (n) memcpy(out, s, n);
    return n;
}

extern bool tape_english;
bool tape_demo(void);
GtkWindow *tape_owner(void);
size_t choose_path(int tag, char *out, size_t cap);
int tape_sources(void (*add)(const char *id, const char *label, void *data), void *data);
int tape_audio_available(int kind);
int tape_calendar_available(void);
