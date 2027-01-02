// Run only via calendar.sh in its isolated test session.
#include <json-glib/json-glib.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

int tape_calendar_available(void);
size_t tape_events(int64_t start, char *out, size_t cap);
static bool demo = true;
bool tape_demo(void) { return demo; }

static void assert_no_eds(void) {
    g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    g_assert_nonnull(bus);
    g_autoptr(GVariant) names = g_dbus_connection_call_sync(bus, "org.freedesktop.DBus",
        "/org/freedesktop/DBus", "org.freedesktop.DBus", "ListNames", NULL,
        G_VARIANT_TYPE("(as)"), G_DBUS_CALL_FLAGS_NO_AUTO_START, 500, NULL, NULL);
    g_assert_nonnull(names);
    g_autofree char *text = g_variant_print(names, FALSE);
    g_assert_null(strstr(text, "org.gnome.evolution.dataserver."));
}

static JsonArray *events(int64_t start, int count) {
    char out[8192] = {0};
    size_t n = tape_events(start, out, sizeof(out)-1);
    g_assert_cmpuint(n, >, 0);
    g_assert_null(strstr(out, "secret"));
    g_assert_null(strstr(out, "private"));
    g_assert_null(strstr(out, "fragment"));
    g_assert_null(strstr(out, "@"));
    g_autoptr(JsonNode) root = json_from_string(out, NULL);
    g_assert_nonnull(root);
    JsonArray *rows = json_node_get_array(root);
    g_assert_cmpuint(json_array_get_length(rows), ==, count);
    return json_array_ref(rows);
}

static JsonObject *by_title(JsonArray *rows, const char *name) {
    for (guint i = 0; i < json_array_get_length(rows); ++i) {
        JsonObject *row = json_array_get_object_element(rows, i);
        if (!strcmp(json_object_get_string_member(row, "title"), name)) return row;
    }
    g_error("Missing fixture %s", name);
}

int main(void) {
    const char *home = g_getenv("HOME");
    if (!home || !g_str_has_prefix(home, "/tmp/tape-calendar.") ||
        g_strcmp0(home, g_getenv("XDG_RUNTIME_DIR")) || !g_getenv("DBUS_SESSION_BUS_ADDRESS")) return 2;
    const int64_t sunday = 1710075600; // 09:00 EDT after the US spring transition
    char tiny[2] = {'x', 'y'};
    g_assert_cmpint(tape_calendar_available(), ==, -1);
    g_assert_cmpuint(tape_events(sunday, tiny, sizeof(tiny)), ==, 0);
    demo = false;
    g_assert_cmpint(tape_calendar_available(), ==, 1);
    assert_no_eds();

    g_autoptr(JsonArray) rows = events(sunday-600, 3);
    JsonObject *series = by_title(rows, "Встреча");
    const char *id = json_object_get_string_member(series, "id");
    g_assert_cmpuint(strlen(id), ==, 64);
    g_assert_cmpstr(json_object_get_string_member(series, "origin"), ==, "https://meet.example.org");
    g_assert_cmpint(json_object_get_int_member(series, "start"), ==, sunday);
    g_assert_cmpint(json_object_get_int_member(series, "end"), ==, sunday+1800);
    JsonArray *people = json_object_get_array_member(series, "participants");
    g_assert_cmpuint(json_array_get_length(people), ==, 2);
    g_assert_cmpstr(json_array_get_string_element(people, 0), ==, "Вера");
    g_assert_cmpstr(json_array_get_string_element(people, 1), ==, "Ann");
    g_assert_cmpint(json_object_get_int_member(by_title(rows, "Floating"), "start"), ==, sunday);
    g_assert_cmpstr(json_object_get_string_member(by_title(rows, "Floating"), "origin"), ==, "");
    g_assert_cmpstr(json_object_get_string_member(by_title(rows, "UTC"), "origin"), ==, "");

    g_autoptr(JsonArray) same = events(sunday+1200, 3);
    g_assert_cmpstr(id, ==, json_object_get_string_member(by_title(same, "Встреча"), "id"));
    g_autoptr(JsonArray) earlier = events(sunday-23*3600, 1);
    JsonObject *prior = by_title(earlier, "Встреча");
    g_assert_cmpint(json_object_get_int_member(prior, "start"), ==, sunday-23*3600);
    g_assert_cmpstr(id, !=, json_object_get_string_member(prior, "id"));
    json_array_unref(events(sunday-601, 0));
    json_array_unref(events(sunday+3600, 0));
    json_array_unref(events(sunday+86400, 0)); // EXDATE
    g_assert_cmpuint(tape_events(sunday, tiny, sizeof(tiny)), ==, 0);
    g_assert_cmpmem(tiny, 2, "xy", 2);
    g_print("EDS calendar - isolated sources, DST, recurrence, early join, privacy OK\n");
    return 0;
}
