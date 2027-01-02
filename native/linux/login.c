// The Background portal has no read operation. RequestBackground itself
// changes autostart, so only an explicit switch action may issue it.
// All callbacks run on GTK's main context. Never block capture on a dialog.
#include "host.h"

#define PORTAL "org.freedesktop.portal.Desktop"
#define DESKTOP "/org/freedesktop/portal/desktop"
#define REQUEST "org.freedesktop.portal.Request"

enum { UNREADABLE = -5, CANCELLED = -4, UNAVAILABLE = -3, PENDING = 4 };
static int result = UNREADABLE;
static guint generation, subscription, deadline;
static gboolean enable;
static GDBusConnection *bus;
static char *handle;

static void finish(int value) {
    if (deadline) g_source_remove(deadline);
    if (subscription) g_dbus_connection_signal_unsubscribe(bus, subscription);
    deadline = subscription = 0;
    g_clear_object(&bus);
    g_clear_pointer(&handle, g_free);
    result = value;
}

static gboolean expired(gpointer data) {
    (void)data;
    deadline = 0;
    if (bus && handle)
        g_dbus_connection_call(bus, PORTAL, handle, REQUEST, "Close", NULL, NULL,
                               G_DBUS_CALL_FLAGS_NO_AUTO_START, 3000, NULL, NULL, NULL);
    finish(UNAVAILABLE);
    return G_SOURCE_REMOVE;
}

static void response(GDBusConnection *connection, const char *sender, const char *path,
                     const char *interface, const char *signal, GVariant *args, gpointer data) {
    (void)connection; (void)sender; (void)path; (void)interface; (void)signal;
    if (result != PENDING || GPOINTER_TO_UINT(data) != generation) return;
    if (!g_variant_is_of_type(args, G_VARIANT_TYPE("(ua{sv})"))) {
        finish(UNAVAILABLE);
        return;
    }
    guint status;
    gboolean enabled;
    g_autoptr(GVariant) values = NULL;
    g_variant_get(args, "(u@a{sv})", &status, &values);
    if (status == 1) finish(CANCELLED);
    else if (status || !g_variant_lookup(values, "autostart", "b", &enabled)) finish(UNAVAILABLE);
    else finish(enabled ? 1 : 0);
}

static void requested(GObject *source, GAsyncResult *reply, gpointer data) {
    g_autoptr(GVariant) answer = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), reply, NULL);
    if (result != PENDING || GPOINTER_TO_UINT(data) != generation) return;
    const char *path = NULL;
    if (answer) g_variant_get(answer, "(&o)", &path);
    if (g_strcmp0(path, handle) != 0) finish(UNAVAILABLE);
}

static void connected(GObject *source, GAsyncResult *reply, gpointer data) {
    (void)source;
    g_autoptr(GDBusConnection) connection = g_bus_get_finish(reply, NULL);
    if (result != PENDING || GPOINTER_TO_UINT(data) != generation) return;
    if (!connection) { finish(UNAVAILABLE); return; }
    bus = g_steal_pointer(&connection);
    // Subscribe before the call. A previously approved request can return
    // its Response signal before the method reply has been dispatched.
    g_autofree char *sender = g_strdup(g_dbus_connection_get_unique_name(bus) + 1);
    g_strdelimit(sender, ".", '_');
    g_autofree char *token = g_strdup_printf("tape_%08x%08x", g_random_int(), g_random_int());
    handle = g_strdup_printf(DESKTOP "/request/%s/%s", sender, token);
    subscription = g_dbus_connection_signal_subscribe(bus, PORTAL, REQUEST, "Response", handle,
        NULL, G_DBUS_SIGNAL_FLAGS_NONE, response, data, NULL);
    const char *reason = enable
        ? (tape_english ? "Open Tape when you sign in." : "Открывать Tape при входе в систему.")
        : (tape_english ? "Stop opening Tape when you sign in." : "Отключить запуск Tape при входе в систему.");
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&options, "{sv}", "handle_token", g_variant_new_string(token));
    g_variant_builder_add(&options, "{sv}", "reason", g_variant_new_string(reason));
    g_variant_builder_add(&options, "{sv}", "autostart", g_variant_new_boolean(enable));
    // Omitting commandline selects Tape's exported desktop entry. A path
    // inside /app cannot be launched directly by the host desktop.
    g_dbus_connection_call(bus, PORTAL, DESKTOP, "org.freedesktop.portal.Background",
        "RequestBackground", g_variant_new("(sa{sv})", "", &options), G_VARIANT_TYPE("(o)"),
        G_DBUS_CALL_FLAGS_NONE, 15000, NULL, requested, data);
}

int tape_login(int command) {
    if (!command) {
        int value = result;
        if (value != PENDING) result = UNREADABLE;
        return value;
    }
    if ((command != 1 && command != 2) || tape_demo() ||
        g_strcmp0(g_getenv("FLATPAK_ID"), "io.github.region23.Tape")) return UNAVAILABLE;
    if (result == PENDING) return PENDING;
    result = PENDING;
    generation++;
    enable = command == 1;
    deadline = g_timeout_add_seconds(120, expired, NULL);
    g_bus_get(G_BUS_TYPE_SESSION, NULL, connected, GUINT_TO_POINTER(generation));
    return PENDING;
}
