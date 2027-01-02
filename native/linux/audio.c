// libpulse is the desktop API for both PulseAudio and pipewire-pulse.
// The remote track is a direct tap of one sink input, never a sink-wide monitor.
// Blood owns the selection dialog, consent, session state and files.
#include <glib.h>
#include <pulse/pulseaudio.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

enum { RATE = 16000, CAPACITY = 8 * RATE };
enum { SETUP_US = 3000000, SCAN_US = 40000 };
typedef struct {
    pa_stream *stream;
    int16_t pcm[CAPACITY];
    uint64_t tail;
    pa_usec_t last;
} Track;

typedef struct {
    uint32_t client, pid;
    char binary[256];
} Owner;

typedef struct {
    pa_threaded_mainloop *loop;
    pa_context *context;
    pa_time_event *timeout;
    char *source, *monitor, *target;
    uint32_t cookie, input, sink, microphone, monitor_index;
    GPtrArray *choices;
    GHashTable *sources;
    GArray *listeners;
    GString *scan;
    size_t limit;
    bool failed, removed, paused, pipewire;
    uint64_t cursor;
    Track *tracks;
} Session;

// UI calls are serialized. While connected, callbacks and reads of the
// session share libpulse's lock. Only the UI thread swaps this pointer.
static Session *active;

static void wake(Session *s) { pa_threaded_mainloop_signal(s->loop, 0); }

static void timed_out(pa_mainloop_api *api, pa_time_event *event, const struct timeval *tv, void *data) {
    (void)api; (void)event; (void)tv;
    Session *s = data;
    s->failed = true;
    wake(s);
}

// Never leave the UI waiting indefinitely on an unresponsive sound server.
static void deadline(Session *s, pa_usec_t timeout) {
    pa_mainloop_api *api = pa_threaded_mainloop_get_api(s->loop);
    if (s->timeout) api->time_free(s->timeout);
    s->timeout = timeout ? pa_context_rttime_new(s->context, pa_rtclock_now() + timeout, timed_out, s) : NULL;
    if (timeout && !s->timeout) s->failed = true;
}

static void context_state(pa_context *context, void *data) {
    Session *s = data;
    if (!PA_CONTEXT_IS_GOOD(pa_context_get_state(context))) s->failed = true;
    wake(s);
}

static bool complete(Session *s, pa_operation *op) {
    if (!op) return false;
    while (!s->failed && pa_operation_get_state(op) == PA_OPERATION_RUNNING)
        pa_threaded_mainloop_wait(s->loop);
    bool ok = !s->failed && pa_operation_get_state(op) == PA_OPERATION_DONE;
    if (!ok) pa_operation_cancel(op);
    pa_operation_unref(op);
    return ok;
}

static void server_info(pa_context *context, const pa_server_info *info, void *data) {
    (void)context;
    Session *s = data;
    if (info && info->server_name) {
        s->pipewire = g_str_has_prefix(info->server_name, "PulseAudio (on PipeWire ");
        if (!s->pipewire && g_ascii_strcasecmp(info->server_name, "pulseaudio")) s->failed = true;
        s->cookie = info->cookie;
        s->source = g_strdup(info->default_source_name);
    } else s->failed = true;
    wake(s);
}

static void source_info(pa_context *context, const pa_source_info *info, int end, void *data) {
    (void)context;
    Session *s = data;
    if (info && info->name && info->monitor_of_sink == PA_INVALID_INDEX && !g_str_has_suffix(info->name, ".monitor")) {
        if (!s->sources) s->microphone = info->index;
        else if (info->state == PA_SOURCE_RUNNING) g_hash_table_add(s->sources, GUINT_TO_POINTER(info->index));
    }
    if (end < 0) s->failed = true;
    if (end) wake(s);
}

static Owner stream_owner(uint32_t client, pa_proplist *props) {
    Owner owner = { .client = client };
    const char *pid = pa_proplist_gets(props, PA_PROP_APPLICATION_PROCESS_ID);
    guint64 n;
    if (pid && g_ascii_string_to_unsigned(pid, 10, 1, G_MAXINT, &n, NULL)) owner.pid = (uint32_t)n;
    const char *binary = pa_proplist_gets(props, PA_PROP_APPLICATION_PROCESS_BINARY);
    if (!binary) return owner;
    const char *slash = strrchr(binary, '/');
    if (slash) binary = slash + 1;
    size_t len = strlen(binary);
    if (len >= sizeof(owner.binary)) return owner;
    for (size_t i = 0; i < len; ++i) {
        if (!g_ascii_isalnum(binary[i]) && !strchr("-._+", binary[i])) {
            owner.binary[0] = 0;
            break;
        }
        owner.binary[i] = g_ascii_tolower(binary[i]);
    }
    return owner;
}

static bool external(Owner *owner) {
    return owner->client != PA_INVALID_INDEX && owner->pid != (uint32_t)getpid() && strcmp(owner->binary, "tape");
}

static void listener_info(pa_context *context, const pa_source_output_info *info, int end, void *data) {
    (void)context;
    Session *s = data;
    if (end < 0) s->failed = true;
    if (end) { wake(s); return; }
    if (!info || info->corked || !g_hash_table_contains(s->sources, GUINT_TO_POINTER(info->source))) return;
    Owner owner = stream_owner(info->client, info->proplist);
    if (external(&owner)) g_array_append_val(s->listeners, owner);
}

// Different clients can share one process. A display name or a binary alone
// cannot correlate a browser's playback with a microphone in another process.
static int activity(Session *s, Owner *player, pa_proplist *props) {
    for (guint i = 0; i < s->listeners->len; i++) {
        Owner *mic = &g_array_index(s->listeners, Owner, i);
        if (mic->pid && player->pid && mic->pid != player->pid) continue;
        if (*mic->binary && *player->binary && strcmp(mic->binary, player->binary)) continue;
        if (mic->client != player->client &&
            (!mic->pid || !player->pid || !*mic->binary || !*player->binary)) continue;
        // Only a playback role can distinguish a call from another browser tab.
        const char *role = pa_proplist_gets(props, PA_PROP_MEDIA_ROLE);
        if (role && (!g_ascii_strcasecmp(role, "phone") || !g_ascii_strcasecmp(role, "communication"))) return 7;
        return 6;
    }
    return 4;
}

// Never include media titles, URLs or browser tab names in the identifier.
static char *identifier(Session *s, const pa_sink_input_info *info, Owner *owner) {
    if (!external(owner) || info->sink == PA_INVALID_INDEX ||
        info->index == PA_INVALID_INDEX || (s->pipewire && info->index == 0)) return NULL;
    const char *name = pa_proplist_gets(info->proplist, PA_PROP_APPLICATION_NAME);
    if (!name || strstr(name, "://")) name = owner->binary;
    if (!*name || strlen(name) > 512 || !g_utf8_validate(name, -1, NULL) || strpbrk(name, "\n\r\t")) return NULL;
    return g_strdup_printf("%u.%u.%u.%u.%u/%s:%s · #%u",
        s->cookie, info->index, info->client, info->sink, owner->pid, owner->binary, name, info->index);
}

static void input_info(pa_context *context, const pa_sink_input_info *info, int end, void *data) {
    (void)context;
    Session *s = data;
    if (end || !info) { if (end <= 0) s->failed = true; wake(s); return; }
    if (s->scan && info->corked) return;
    Owner owner = stream_owner(info->client, info->proplist);
    char *id = identifier(s, info, &owner);
    if (info->index == s->input && g_strcmp0(id, s->target)) s->failed = true;
    if (!id) return;
    if (s->scan) {
        if (s->scan->len + strlen(id) + 3 > s->limit) s->failed = true;
        else g_string_append_printf(s->scan, "%d %s\n", activity(s, &owner, info->proplist), id);
        g_free(id);
    } else if (s->choices) g_ptr_array_add(s->choices, id);
    else {
        if (!strcmp(id, s->target)) { s->input = info->index; s->sink = info->sink; }
        g_free(id);
    }
}

static void sink_info(pa_context *context, const pa_sink_info *info, int end, void *data) {
    (void)context;
    Session *s = data;
    if (info && info->index == s->sink) {
        s->monitor = g_strdup(info->monitor_source_name);
        s->monitor_index = info->monitor_source;
    }
    if (end) wake(s);
}

static void dispose(Session *s) {
    if (s->loop) {
        pa_threaded_mainloop_stop(s->loop);
        deadline(s, 0);
        for (int i = 0; s->tracks && i < 2; i++) {
            pa_stream *stream = s->tracks[i].stream;
            if (stream) { pa_stream_disconnect(stream); pa_stream_unref(stream); }
        }
        if (s->context) { pa_context_disconnect(s->context); pa_context_unref(s->context); }
        pa_threaded_mainloop_free(s->loop);
    }
    if (s->choices) g_ptr_array_free(s->choices, TRUE);
    if (s->sources) g_hash_table_unref(s->sources);
    if (s->listeners) g_array_unref(s->listeners);
    if (s->scan) g_string_free(s->scan, TRUE);
    g_free(s->tracks);
    g_free(s->source); g_free(s->monitor); g_free(s->target);
    g_free(s);
}

// Returned with the lock held and a deadline for the remaining setup calls.
static Session *connect_server(pa_usec_t timeout) {
    Session *s = g_new0(Session, 1);
    s->microphone = s->input = s->monitor_index = PA_INVALID_INDEX;
    s->loop = pa_threaded_mainloop_new();
    if (!s->loop || !(s->context = pa_context_new(pa_threaded_mainloop_get_api(s->loop), "Tape")) ||
        pa_threaded_mainloop_start(s->loop) < 0) { dispose(s); return NULL; }
    pa_threaded_mainloop_lock(s->loop);
    deadline(s, timeout);
    pa_context_set_state_callback(s->context, context_state, s);
    if (pa_context_connect(s->context, NULL, PA_CONTEXT_NOAUTOSPAWN, NULL) >= 0) {
        while (!s->failed && pa_context_get_state(s->context) != PA_CONTEXT_READY)
            pa_threaded_mainloop_wait(s->loop);
        if (!s->failed && pa_context_is_local(s->context) > 0 &&
            pa_context_get_server_protocol_version(s->context) >= 13 &&
            complete(s, pa_context_get_server_info(s->context, server_info, s))) return s;
    }
    pa_threaded_mainloop_unlock(s->loop);
    dispose(s);
    return NULL;
}

static bool microphone(Session *s) {
    return s->source && complete(s, pa_context_get_source_info_by_name(s->context, s->source, source_info, s))
        && s->microphone != PA_INVALID_INDEX;
}

// Introspection only. Neither this nor opening the chooser records any samples.
int tape_audio_available(int kind) {
    Session *s = connect_server(SETUP_US);
    if (!s) return -1;
    bool ok = kind == 2 || (kind == 1 && microphone(s));
    pa_threaded_mainloop_unlock(s->loop);
    dispose(s);
    return ok ? 1 : -1;
}

int tape_sources(void (*add)(const char *, const char *, void *), void *data) {
    Session *s = connect_server(SETUP_US);
    if (!s) return -1;
    s->choices = g_ptr_array_new_with_free_func(g_free);
    bool ok = complete(s, pa_context_get_sink_input_info_list(s->context, input_info, s));
    pa_threaded_mainloop_unlock(s->loop);
    int count = ok ? (int)s->choices->len : -1;
    for (int i = 0; i < count; ++i) {
        const char *id = g_ptr_array_index(s->choices, i);
        add(id, strchr(id, ':') + 1, data);
    }
    dispose(s);
    return count;
}

// Each scan is independent of capture. Bound the entire query, return no
// partial results, and never cache a potential call across the consent dialog.
int tape_call_scan(char *out, size_t cap) {
    if (!out || !cap) return -1;
    Session *s = connect_server(SCAN_US);
    if (!s) return -1;
    s->sources = g_hash_table_new(g_direct_hash, g_direct_equal);
    s->listeners = g_array_new(FALSE, FALSE, sizeof(Owner));
    s->scan = g_string_new(NULL);
    s->limit = MIN(cap, G_MAXINT);
    bool ok = complete(s, pa_context_get_source_info_list(s->context, source_info, s)) &&
        complete(s, pa_context_get_source_output_info_list(s->context, listener_info, s)) &&
        complete(s, pa_context_get_sink_input_info_list(s->context, input_info, s));
    pa_threaded_mainloop_unlock(s->loop);
    int n = ok ? (int)s->scan->len : -1;
    if (n > 0) memcpy(out, s->scan->str, n);
    dispose(s);
    return n;
}

static void subscription(pa_context *context, pa_subscription_event_type_t event, uint32_t index, void *data) {
    Session *s = data;
    if (index != s->input || s->removed || s->failed) return;
    if ((event & PA_SUBSCRIPTION_EVENT_TYPE_MASK) == PA_SUBSCRIPTION_EVENT_CHANGE) {
        // Volume changes are fine. Moving or replacing the target is not.
        pa_operation *op = pa_context_get_sink_input_info(context, index, input_info, s);
        if (op) pa_operation_unref(op);
        else s->failed = true;
    } else {
        s->removed = true;
        wake(s);
    }
}

static void subscribed(pa_context *context, int ok, void *data) {
    (void)context;
    Session *s = data;
    if (!ok) s->failed = true;
    wake(s);
}

static void stream_error(pa_stream *stream, void *data) {
    (void)stream;
    Session *s = data;
    s->failed = true;
    wake(s);
}

static void stream_state(pa_stream *stream, void *data) {
    if (!PA_STREAM_IS_GOOD(pa_stream_get_state(stream))) stream_error(stream, data);
    else wake(data);
}

static void packet(pa_stream *stream, size_t bytes, void *data) {
    Session *s = data;
    Track *t = &s->tracks[stream == s->tracks[1].stream];
    for (;;) {
        const void *buf;
        if (pa_stream_peek(stream, &buf, &bytes) < 0) { stream_error(stream, s); return; }
        if (!bytes) return;
        size_t frames = bytes / 2;
        if (!s->paused && !s->failed && !s->removed) {
            if (bytes % 2 || frames > CAPACITY - (t->tail - s->cursor)) { stream_error(stream, s); return; }
            t->last = pa_rtclock_now();
            size_t pos = t->tail % CAPACITY;
            size_t n = MIN(frames, CAPACITY - pos);
            if (buf) {
                memcpy(t->pcm + pos, buf, n * 2);
                memcpy(t->pcm, (const char *)buf + n * 2, (frames - n) * 2);
            } else {
                // PulseAudio marks dropped holes by a non-empty null buffer.
                memset(t->pcm + pos, 0, n * 2);
                memset(t->pcm, 0, (frames - n) * 2);
            }
            t->tail += frames;
        }
        if (pa_stream_drop(stream) < 0) { stream_error(stream, s); return; }
    }
}

static bool open_track(Session *s, bool remote) {
    const pa_sample_spec spec = { PA_SAMPLE_S16LE, RATE, 1 };
    const pa_buffer_attr attr = { .maxlength = CAPACITY * 2, .fragsize = RATE * 2 / 50 };
    pa_proplist *props = pa_proplist_new();
    pa_proplist_sets(props, "node.dont-fallback", "true");
    pa_proplist_sets(props, "node.dont-move", "true");
    pa_proplist_sets(props, "node.dont-reconnect", "true");
    pa_stream *stream = pa_stream_new_with_proplist(s->context, remote ? "Tape call" : "Tape mic", &spec, NULL, props);
    pa_proplist_free(props);
    if (!stream) return false;
    s->tracks[remote].stream = stream;
    pa_stream_set_state_callback(stream, stream_state, s);
    pa_stream_set_moved_callback(stream, stream_error, s);
    pa_stream_set_overflow_callback(stream, stream_error, s);
    pa_stream_set_read_callback(stream, packet, s);
    if (remote && pa_stream_set_monitor_stream(stream, s->input) < 0) return false;
    // PulseAudio requires the matching monitor device. PipeWire overrides
    // the device with the stream ID. If it ignores that ID, the non-monitor
    // source's index cannot pass the check below. Both tracks start corked.
    const char *device = remote && !s->pipewire ? s->monitor : s->source;
    if (pa_stream_connect_record(stream, device, &attr,
        PA_STREAM_DONT_MOVE | PA_STREAM_ADJUST_LATENCY | PA_STREAM_START_CORKED) < 0) return false;
    while (!s->failed && !s->removed && pa_stream_get_state(stream) != PA_STREAM_READY)
        pa_threaded_mainloop_wait(s->loop);
    return !s->failed && !s->removed &&
        pa_stream_get_device_index(stream) == (remote ? s->monitor_index : s->microphone) &&
        (!remote || pa_stream_get_monitor_stream(stream) == s->input);
}

static void acknowledged(pa_stream *stream, int ok, void *data) {
    if (!ok) stream_error(stream, data);
    else wake(data);
}

static void pause_tracks(Session *s, bool pause) {
    s->paused = true;
    for (int i = 0; i < 2; i++) {
        Track *t = &s->tracks[i];
        if (!pause && !complete(s, pa_stream_flush(t->stream, acknowledged, s))) { s->failed = true; return; }
        if (!complete(s, pa_stream_cork(t->stream, pause, acknowledged, s))) { s->failed = true; return; }
        t->tail = 0;
        t->last = pa_rtclock_now();
    }
    s->cursor = 0;
    s->paused = pause;
}

int tape_capture_start(const char *id, size_t len) {
    if (active || !id || !len || len > 1024 || memchr(id, 0, len)) return 0;
    Session *s = connect_server(SETUP_US);
    if (!s) return 0;
    s->tracks = g_new0(Track, 2);
    s->target = g_strndup(id, len);
    pa_context_set_subscribe_callback(s->context, subscription, s);
    // Revalidate the server, stream, client, sink and process after consent.
    bool ok = microphone(s) &&
        complete(s, pa_context_subscribe(s->context, PA_SUBSCRIPTION_MASK_SINK_INPUT, subscribed, s)) &&
        complete(s, pa_context_get_sink_input_info_list(s->context, input_info, s)) && s->input != PA_INVALID_INDEX &&
        complete(s, pa_context_get_sink_info_by_index(s->context, s->sink, sink_info, s)) &&
        s->monitor && s->monitor_index != PA_INVALID_INDEX && s->monitor_index != s->microphone &&
        open_track(s, true) && open_track(s, false);
    if (ok) pause_tracks(s, false);
    deadline(s, 0);
    ok = ok && !s->failed && !s->removed;
    pa_threaded_mainloop_unlock(s->loop);
    if (!ok) { dispose(s); return 0; }
    active = s;
    return 1;
}

void tape_capture_stop(void) {
    if (active) { dispose(active); active = NULL; }
}

void tape_capture_pause(bool pause) {
    Session *s = active;
    if (!s) return;
    pa_threaded_mainloop_lock(s->loop);
    if (!s->failed && !s->removed && pause != s->paused) {
        deadline(s, SETUP_US);
        pause_tracks(s, pause);
        deadline(s, 0);
    }
    pa_threaded_mainloop_unlock(s->loop);
}

int tape_capture_read(unsigned char *mic, size_t ml, unsigned char *remote, size_t rl) {
    Session *s = active;
    if (!s || !mic || !remote) return -1;
    pa_threaded_mainloop_lock(s->loop);
    Track *a = &s->tracks[0], *b = &s->tracks[1];
    if (!s->paused && pa_rtclock_now() > MIN(a->last, b->last) + 5000000) s->failed = true;
    int frames = s->removed ? -2 : s->failed ? -1 : s->paused ? 0 :
        (int)MIN(MIN(ml, rl) / 2, MIN(a->tail, b->tail) - s->cursor);
    for (int i = 0; i < frames; ++i) {
        size_t pos = s->cursor++ % CAPACITY;
        memcpy(mic + i * 2, a->pcm + pos, 2);
        memcpy(remote + i * 2, b->pcm + pos, 2);
    }
    pa_threaded_mainloop_unlock(s->loop);
    if (frames == -2) tape_capture_stop();
    return frames;
}

int tape_capture_missing(void) {
    Session *s = active;
    if (!s) return 0;
    pa_threaded_mainloop_lock(s->loop);
    int mask = 0;
    for (int i = 0; i < 2; i++)
        if (!s->paused && pa_rtclock_now() > s->tracks[i].last + 2000000) mask |= 1 << i;
    pa_threaded_mainloop_unlock(s->loop);
    return mask;
}
