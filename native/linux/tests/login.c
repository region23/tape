// Run via login.sh. The fake portal owns its own connection on a private bus.
#include "../host.h"

#define PORTAL "org.freedesktop.portal.Desktop"
#define DESKTOP "/org/freedesktop/portal/desktop"
int tape_login(int command);
bool tape_english = true;
static bool demo = true;
bool tape_demo(void) { return demo; }
GtkWindow *tape_owner(void) { return NULL; }

static const char xml[] =
    "<node><interface name='org.freedesktop.portal.Background'>"
    "<method name='RequestBackground'>"
    "<arg type='s' direction='in'/><arg type='a{sv}' direction='in'/>"
    "<arg type='o' direction='out'/></method></interface></node>";

static const struct {
    int command;
    guint response;
    int autostart;
    int expected;
} cases[] = {
    {1, 0, TRUE, 1},   // accepted
    {2, 1, FALSE, -4}, // cancelled
    {2, 0, FALSE, 0},  // disabled
    {1, 0, FALSE, 0},  // background permission alone is insufficient
    {1, 0, -1, -3},    // no autostart value
    {1, 2, FALSE, -3}, // portal error
};
static guint calls;

static void request(GDBusConnection *bus, const char *sender, const char *path G_GNUC_UNUSED,
                    const char *interface G_GNUC_UNUSED, const char *method G_GNUC_UNUSED,
                    GVariant *args, GDBusMethodInvocation *invocation, gpointer data G_GNUC_UNUSED) {
    g_assert_cmpuint(calls, <, G_N_ELEMENTS(cases));
    const guint index = calls++;
    g_autoptr(GVariant) options = g_variant_get_child_value(args, 1);
    const char *token, *reason;
    gboolean autostart;
    g_assert_true(g_variant_lookup(options, "handle_token", "&s", &token));
    g_assert_true(g_variant_lookup(options, "autostart", "b", &autostart));
    g_assert_cmpint(autostart, ==, cases[index].command == 1);
    g_assert_true(g_variant_lookup(options, "reason", "&s", &reason));
    g_assert_true(*reason != '\0');
    g_assert_null(g_variant_lookup_value(options, "commandline", NULL));
    g_autofree char *destination = g_strdup(sender);
    g_autofree char *client = g_strdelimit(g_strdup(sender + 1), ".", '_');
    g_autofree char *handle = g_strdup_printf(DESKTOP "/request/%s/%s", client, token);
    // A cached decision can arrive before the RequestBackground reply.
    if (index) g_dbus_method_invocation_return_value(invocation, g_variant_new("(o)", handle));
    GVariantBuilder results;
    g_variant_builder_init(&results, G_VARIANT_TYPE_VARDICT);
    if (cases[index].response == 0) {
        g_variant_builder_add(&results, "{sv}", "background", g_variant_new_boolean(TRUE));
        if (cases[index].autostart >= 0)
            g_variant_builder_add(&results, "{sv}", "autostart", g_variant_new_boolean(cases[index].autostart));
    }
    g_assert_true(g_dbus_connection_emit_signal(bus, destination, handle,
        "org.freedesktop.portal.Request", "Response",
        g_variant_new("(ua{sv})", cases[index].response, &results), NULL));
    if (!index) g_dbus_method_invocation_return_value(invocation, g_variant_new("(o)", handle));
}

static int finish(int state) {
    while (state == 4) {
        g_main_context_iteration(NULL, TRUE);
        state = tape_login(0);
    }
    g_assert_cmpint(tape_login(0), ==, -5);
    return state;
}

int main(void) {
    const char *home = g_getenv("HOME");
    if (!home || !g_str_has_prefix(home, "/tmp/tape-login.") ||
        g_strcmp0(home, g_getenv("XDG_RUNTIME_DIR"))) return 2;
    g_autoptr(GDBusConnection) bus = g_dbus_connection_new_for_address_sync(
        g_getenv("DBUS_SESSION_BUS_ADDRESS"), G_DBUS_CONNECTION_FLAGS_AUTHENTICATION_CLIENT |
        G_DBUS_CONNECTION_FLAGS_MESSAGE_BUS_CONNECTION, NULL, NULL, NULL);
    g_assert_nonnull(bus);
    g_autoptr(GVariant) name = g_dbus_connection_call_sync(bus, "org.freedesktop.DBus",
        "/org/freedesktop/DBus", "org.freedesktop.DBus", "RequestName", g_variant_new("(su)", PORTAL, 0u),
        G_VARIANT_TYPE("(u)"), G_DBUS_CALL_FLAGS_NONE, 1000, NULL, NULL);
    g_assert_nonnull(name);
    g_autoptr(GDBusNodeInfo) node = g_dbus_node_info_new_for_xml(xml, NULL);
    const GDBusInterfaceVTable handler = {.method_call = request};
    g_assert_cmpuint(g_dbus_connection_register_object(bus, DESKTOP, node->interfaces[0],
        &handler, NULL, NULL, NULL), >, 0);
    g_assert_cmpint(tape_login(1), ==, -3);
    demo = false;
    for (guint i = 0; i < G_N_ELEMENTS(cases); ++i) {
        g_assert_cmpint(tape_login(0), ==, -5);
        // A double click and subsequent UI polls must produce one request.
        for (int j = 0; j < 2; ++j) g_assert_cmpint(tape_login(cases[i].command), ==, 4);
        for (int j = 0; j < 5; ++j) g_assert_cmpint(tape_login(0), ==, 4);
        g_assert_cmpint(finish(4), ==, cases[i].expected);
        g_assert_cmpuint(calls, ==, i + 1);
    }
    g_assert_true(g_dbus_connection_close_sync(bus, NULL, NULL));
    g_assert_cmpint(finish(tape_login(1)), ==, -3);
    g_print("Flatpak login - opt-in, cancellation, disable, denial and unavailable portal OK\n");
    return 0;
}
