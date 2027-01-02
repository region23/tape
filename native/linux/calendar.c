// Evolution Data Server is accessed through its public calendar client only.
// Blood owns the opt-in, meeting selection and persistence. The adapter returns
// the same narrow JSON event records as the EventKit host.
#include <libecal/libecal.h>
#include <json-glib/json-glib.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

extern bool tape_demo(void);

// The D-Bus names are versioned independently. Ask the broker which services
// are available without starting EDS, opening a source or requesting credentials.
static int services(void) {
    g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) return -1;
    bool registry = false, calendar = false;
    const char *methods[] = {"ListActivatableNames", "ListNames"};
    for (size_t i = 0; i < G_N_ELEMENTS(methods); ++i) {
        g_autoptr(GVariant) result = g_dbus_connection_call_sync(bus, "org.freedesktop.DBus",
            "/org/freedesktop/DBus", "org.freedesktop.DBus", methods[i], NULL,
            G_VARIANT_TYPE("(as)"), G_DBUS_CALL_FLAGS_NO_AUTO_START, 150, NULL, NULL);
        if (!result) continue;
        g_autoptr(GVariant) names = g_variant_get_child_value(result, 0);
        GVariantIter iter;
        const char *name;
        g_variant_iter_init(&iter, names);
        while (g_variant_iter_next(&iter, "&s", &name)) {
            if (g_str_has_prefix(name, "org.gnome.evolution.dataserver.Sources")) registry = true;
            if (g_str_has_prefix(name, "org.gnome.evolution.dataserver.Calendar")) calendar = true;
        }
        if (registry && calendar) return 1;
    }
    return -1;
}

static gint probing;
static gpointer probe_session(gpointer data) {
    g_autoptr(GAsyncQueue) reply = data;
    int status = services();
    g_atomic_int_set(&probing, 0);
    g_async_queue_push(reply, GINT_TO_POINTER(status));
    return NULL;
}

int tape_calendar_available(void) {
    if (tape_demo() || !g_getenv("DBUS_SESSION_BUS_ADDRESS") ||
        !g_atomic_int_compare_and_exchange(&probing, 0, 1)) return -1;
    // Bound the initial connection handshake too, including a stale session.
    g_autoptr(GAsyncQueue) reply = g_async_queue_new();
    g_thread_unref(g_thread_new("calendar-bus", probe_session, g_async_queue_ref(reply)));
    return GPOINTER_TO_INT(g_async_queue_timeout_pop(reply, 350000)) == 1 ? 1 : -1;
}

static char *display_text(const char *text, size_t limit) {
    if (!text || strlen(text) > limit || !g_utf8_validate(text, -1, NULL)) return NULL;
    // Some calendar providers substitute mail addresses or join links for CN.
    if (strchr(text, '@') || strstr(text, "%40") || strstr(text, "://") ||
        !g_ascii_strncasecmp(text, "mailto:", 7)) return NULL;
    for (const char *p = text; *p; p = g_utf8_next_char(p)) {
        gunichar c = g_utf8_get_char(p);
        if (g_unichar_iscntrl(c) || g_unichar_type(c) == G_UNICODE_FORMAT) return NULL;
    }
    return g_strstrip(g_strdup(text));
}

static char *person(ICalProperty *prop) {
    ICalParameter *type = i_cal_property_get_first_parameter(prop, I_CAL_CUTYPE_PARAMETER);
    if (type) {
        ICalParameterCutype kind = i_cal_parameter_get_cutype(type);
        g_object_unref(type);
        if (kind == I_CAL_CUTYPE_ROOM || kind == I_CAL_CUTYPE_RESOURCE || kind == I_CAL_CUTYPE_GROUP) return NULL;
    }
    ICalParameter *status = i_cal_property_get_first_parameter(prop, I_CAL_PARTSTAT_PARAMETER);
    if (status) {
        bool declined = i_cal_parameter_get_partstat(status) == I_CAL_PARTSTAT_DECLINED;
        g_object_unref(status);
        if (declined) return NULL;
    }
    ICalParameter *cn = i_cal_property_get_first_parameter(prop, I_CAL_CN_PARAMETER);
    if (!cn) return NULL;
    g_autofree char *name = display_text(i_cal_parameter_get_cn(cn), 160);
    g_object_unref(cn);
    if (!name || g_uri_peek_scheme(name)) return NULL;
    for (const char *p = name; *p; p = g_utf8_next_char(p))
        if (g_unichar_isalpha(g_utf8_get_char(p))) return g_steal_pointer(&name);
    return NULL;
}

static JsonArray *participants(ICalComponent *event) {
    JsonArray *people = json_array_new();
    g_autoptr(GHashTable) seen = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    const ICalPropertyKind kinds[] = {I_CAL_ATTENDEE_PROPERTY, I_CAL_ORGANIZER_PROPERTY};
    for (size_t i = 0; i < G_N_ELEMENTS(kinds); ++i) {
        for (ICalProperty *p = i_cal_component_get_first_property(event, kinds[i]); p;
             p = i_cal_component_get_next_property(event, kinds[i])) {
            g_autofree char *name = person(p);
            g_object_unref(p);
            if (name && *name && g_hash_table_add(seen, g_utf8_casefold(name, -1))) {
                json_array_add_string_element(people, name);
                if (json_array_get_length(people) == 64) return people;
            }
        }
    }
    return people;
}

static char *origin(ICalComponent *event) {
    ICalProperty *prop = i_cal_component_get_first_property(event, I_CAL_URL_PROPERTY);
    if (!prop) return NULL;
    const char *url = i_cal_property_get_url(prop);
    g_autoptr(GUri) uri = url && strlen(url) <= 8192 ? g_uri_parse(url, G_URI_FLAGS_NONE, NULL) : NULL;
    g_object_unref(prop);
    if (!uri || g_ascii_strcasecmp(g_uri_get_scheme(uri), "https") || g_uri_get_userinfo(uri)) return NULL;
    const char *host = g_uri_get_host(uri);
    if (!host || !*host || strlen(host) > 253) return NULL;
    for (const char *p = host; *p; ++p)
        if (!g_ascii_isalnum(*p) && *p != '-' && *p != '.') return NULL;
    g_autofree char *lower = g_ascii_strdown(host, -1);
    int port = g_uri_get_port(uri);
    return g_uri_join(G_URI_FLAGS_NONE, "https", NULL, lower, port == 443 ? -1 : port, "", NULL, NULL);
}

typedef struct {
    const char *source;
    ICalTimezone *zone;
    JsonArray *events;
    int64_t start;
} Batch;

static int64_t instant(ICalTime *t, ICalTimezone *fallback) {
    ICalTimezone *zone = i_cal_time_get_timezone(t);
    return i_cal_time_as_timet_with_zone(t, zone ? zone : fallback);
}

static gboolean occurrence(ICalComponent *event, ICalTime *from, ICalTime *to, gpointer data,
                           GCancellable *cancel, GError **error) {
    (void)error;
    Batch *batch = data;
    if (g_cancellable_is_cancelled(cancel)) return FALSE;
    if (i_cal_component_isa(event) != I_CAL_VEVENT_COMPONENT ||
        i_cal_component_get_status(event) == I_CAL_STATUS_CANCELLED ||
        i_cal_time_is_date(from) || i_cal_time_is_date(to)) return TRUE;
    const char *uid = i_cal_component_get_uid(event);
    int64_t begin = instant(from, batch->zone), end = instant(to, batch->zone);
    if (!uid || !*uid || end <= begin || end <= batch->start || begin > batch->start+600) return TRUE;
    // UIDs often contain email addresses. Scope the opaque ID to this source
    // and occurrence, independent of which recording prompted the lookup.
    g_autoptr(GChecksum) sum = g_checksum_new(G_CHECKSUM_SHA256);
    int64_t stamp = GINT64_TO_BE(begin);
    g_checksum_update(sum, (const guchar *)batch->source, strlen(batch->source)+1);
    g_checksum_update(sum, (const guchar *)uid, strlen(uid)+1);
    g_checksum_update(sum, (const guchar *)&stamp, sizeof(stamp));
    g_autofree char *title = display_text(i_cal_component_get_summary(event), 512);
    g_autofree char *host = origin(event);
    JsonObject *row = json_object_new();
    json_object_set_string_member(row, "id", g_checksum_get_string(sum));
    json_object_set_string_member(row, "title", title ? title : "");
    json_object_set_string_member(row, "origin", host ? host : "");
    json_object_set_int_member(row, "start", begin);
    json_object_set_int_member(row, "end", end);
    json_object_set_array_member(row, "participants", participants(event));
    json_array_add_object_element(batch->events, row);
    return json_array_get_length(batch->events) <= 64;
}

// The local EDS backend indexes floating times as if they were UTC. Find both
// the UTC interval and its wall-clock equivalent, then expand only matching
// UIDs in the actual recording interval. A DST change can split that window.
static char *window_query(GTimeZone *zone, int64_t start) {
    GString *query = g_string_new("(or");
    int offsets[] = {0, g_time_zone_get_offset(zone, g_time_zone_find_interval(zone, G_TIME_TYPE_UNIVERSAL, start)),
                        g_time_zone_get_offset(zone, g_time_zone_find_interval(zone, G_TIME_TYPE_UNIVERSAL, start+600))};
    for (size_t i = 0; i < G_N_ELEMENTS(offsets); ++i) {
        if (i && (!offsets[i] || offsets[i] == offsets[i-1])) continue;
        g_autofree char *a = isodate_from_time_t(start + offsets[i]);
        g_autofree char *b = isodate_from_time_t(start + offsets[i] + 601);
        g_string_append_printf(query, " (occur-in-time-range? (make-time \"%s\") (make-time \"%s\"))", a, b);
    }
    g_string_append_c(query, ')');
    return g_string_free(query, FALSE);
}

// A backend may be offline or fail to observe cancellation promptly. A worker
// owns all EDS objects and sends only completed batches. It never retains a
// pointer to Blood's buffer after the caller stops waiting.
typedef struct {
    GCancellable *cancel;
    GAsyncQueue *replies;
    int64_t start;
} Query;
static gint busy;

static gpointer query_sources(gpointer data) {
    g_autofree Query *q = data;
    g_autoptr(GCancellable) stop = q->cancel;
    g_autoptr(GAsyncQueue) replies = q->replies;
    ESourceRegistry *registry = e_source_registry_new_sync(stop, NULL);
    GList *sources = registry ? e_source_registry_list_enabled(registry, E_SOURCE_EXTENSION_CALENDAR) : NULL;
    g_autoptr(GTimeZone) local = g_time_zone_new_local();
    g_autofree char *query = window_query(local, q->start);
    ICalTimezone *zone = i_cal_timezone_get_builtin_timezone(g_time_zone_get_identifier(local));
    if (!zone) zone = e_cal_util_get_system_timezone();
    if (!zone) zone = i_cal_timezone_get_utc_timezone();
    for (int pass = 0; pass < 2; ++pass) {
        for (GList *p = sources; p && !g_cancellable_is_cancelled(stop); p = p->next) {
            ESource *source = p->data;
            ESourceSelectable *calendar = e_source_get_extension(source, E_SOURCE_EXTENSION_CALENDAR);
            if (!e_source_selectable_get_selected(calendar)) continue;
            const char *backend = e_source_backend_get_backend_name(E_SOURCE_BACKEND(calendar));
            if (!backend || !strcmp(backend, "contacts") || !strcmp(backend, "weather")) continue;
            if ((!strcmp(backend, "local")) != (pass == 0)) continue;
            // Do not wait for remote account authentication or force a refresh.
            g_autoptr(EClient) client = e_cal_client_connect_sync(source, E_CAL_CLIENT_SOURCE_TYPE_EVENTS,
                                                                  G_MAXUINT, stop, NULL);
            if (!client) continue;
            e_cal_client_set_default_timezone(E_CAL_CLIENT(client), zone);
            GSList *matches = NULL;
            if (!e_cal_client_get_object_list_sync(E_CAL_CLIENT(client), query, &matches, stop, NULL)) continue;
            Batch batch = {e_source_get_uid(source), zone, json_array_new(), q->start};
            g_autoptr(GHashTable) uids = g_hash_table_new(g_str_hash, g_str_equal);
            for (GSList *item = matches; item && !g_cancellable_is_cancelled(stop); item = item->next) {
                const char *uid = i_cal_component_get_uid(item->data);
                if (!uid || !*uid || !g_hash_table_add(uids, (char *)uid)) continue;
                // EDS resolves RRULE, EXDATE, detached exceptions and TZID.
                e_cal_client_generate_instances_for_uid_sync(E_CAL_CLIENT(client), uid,
                    q->start, q->start + 601, stop, occurrence, &batch);
                if (json_array_get_length(batch.events) > 64) break;
            }
            g_slist_free_full(matches, g_object_unref);
            g_autoptr(JsonNode) reply = json_node_new(JSON_NODE_ARRAY);
            json_node_take_array(reply, batch.events);
            if (!g_cancellable_is_cancelled(stop)) g_async_queue_push(replies, g_steal_pointer(&reply));
        }
    }
    g_list_free_full(sources, g_object_unref);
    // Let EDS finish disposing its shared registry before another lookup.
    g_clear_object(&registry);
    g_atomic_int_set(&busy, 0);
    g_async_queue_push(replies, json_node_new(JSON_NODE_NULL));
    return NULL;
}

size_t tape_events(int64_t start, char *out, size_t cap) {
    if (tape_demo() || !out || cap < 2 || start < 0 || start > 253402300198 ||
        !g_atomic_int_compare_and_exchange(&busy, 0, 1)) return 0;
    g_autoptr(GCancellable) stop = g_cancellable_new();
    g_autoptr(GAsyncQueue) replies = g_async_queue_new_full((GDestroyNotify)json_node_unref);
    Query *q = g_new(Query, 1);
    *q = (Query){g_object_ref(stop), g_async_queue_ref(replies), start};
    g_thread_unref(g_thread_new("calendar", query_sources, q));

    gint64 deadline = g_get_monotonic_time() + 4*G_TIME_SPAN_SECOND;
    g_autoptr(JsonNode) result = json_node_new(JSON_NODE_ARRAY);
    JsonArray *all = json_array_new();
    json_node_take_array(result, all);
    bool answered = false;
    for (;;) {
        gint64 left = deadline - g_get_monotonic_time();
        g_autoptr(JsonNode) reply = left > 0 ? g_async_queue_timeout_pop(replies, left) : NULL;
        if (!reply) { g_cancellable_cancel(stop); break; }
        if (JSON_NODE_HOLDS_NULL(reply)) break;
        answered = true;
        JsonArray *rows = json_node_get_array(reply);
        for (guint i = 0; i < json_array_get_length(rows); ++i) {
            if (json_array_get_length(all) == 64) { g_cancellable_cancel(stop); return 0; }
            json_array_add_element(all, json_node_ref(json_array_get_element(rows, i)));
        }
    }
    if (!answered) return 0;
    g_autofree char *json = json_to_string(result, FALSE);
    gsize n = strlen(json);
    if (n > cap) return 0;
    memcpy(out, json, n);
    return n;
}
