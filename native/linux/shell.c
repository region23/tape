// Linux services behind desktop.blood. GTK owns the system dialogs, GIO the
// desktop session, libsecret the user's keyring and GLib the SHA-256 contexts.
#include "host.h"
#include <libsecret/secret.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <signal.h>
#include <stdio.h>

bool tape_english;
bool tape_system_english(void) {
    const char *lang = g_get_language_names()[0];
    return !(g_str_has_prefix(lang, "ru") && strchr("_.@-", lang[2]));
}
void tape_localize(bool english) { tape_english = english; }
bool tape_demo(void) {
    static int demo = -1;
    if (demo < 0) {
        g_autofree char *args = NULL;
        gsize n = 0;
        demo = 0;
        if (g_file_get_contents("/proc/self/cmdline", &args, &n, NULL)) {
            const char *mode = args + strlen(args) + 1;
            demo = mode < args + n && (!strcmp(mode, "--smoke") || !strcmp(mode, "--smoke-llm"));
        }
    }
    return demo;
}

#define TR(ru, en) (tape_english ? en : ru)
static void add_stream(const char *id, const char *label, void *combo) {
    gtk_combo_box_text_append(GTK_COMBO_BOX_TEXT(combo), id, label);
}
static void stream_selected(GtkComboBox *combo, gpointer dialog) {
    gtk_dialog_set_response_sensitive(GTK_DIALOG(dialog), GTK_RESPONSE_ACCEPT,
                                      gtk_combo_box_get_active(combo) >= 0);
}

static size_t choose_stream(bool app, char *out, size_t cap) {
    const char *title = app ? TR("Приложение для автозаписи", "App for call detection") : TR("Звук встречи", "Meeting audio");
    GtkWidget *dialog = gtk_dialog_new_with_buttons(title, tape_owner(),
        GTK_DIALOG_MODAL, TR("Отмена", "Cancel"), GTK_RESPONSE_CANCEL,
        TR("Выбрать", "Choose"), GTK_RESPONSE_ACCEPT, NULL);
    GtkWidget *box = gtk_dialog_get_content_area(GTK_DIALOG(dialog));
    gtk_container_set_border_width(GTK_CONTAINER(box), 18);
    gtk_box_set_spacing(GTK_BOX(box), 12);
    GtkWidget *combo = gtk_combo_box_text_new();
    int count = tape_sources(add_stream, combo);
    const char *prompt = count > 0
        ? (app ? TR("Выберите поток приложения. Tape запомнит имя программы.", "Select a stream. Tape remembers the executable name.")
               : TR("Выберите аудиопоток звонка", "Choose the audio stream for this call"))
        : count < 0 ? TR("Нет связи с аудиосервером.", "Could not reach the audio server.")
        : TR("Нет потоков. Включите звук встречи и повторите.", "No streams. Play meeting audio and try again.");
    GtkWidget *label = gtk_label_new(prompt);
    gtk_label_set_mnemonic_widget(GTK_LABEL(label), combo);
    gtk_box_pack_start(GTK_BOX(box), label, FALSE, FALSE, 0);
    gtk_box_pack_start(GTK_BOX(box), combo, FALSE, FALSE, 0);
    gtk_dialog_set_response_sensitive(GTK_DIALOG(dialog), GTK_RESPONSE_ACCEPT, FALSE);
    g_signal_connect(combo, "changed", G_CALLBACK(stream_selected), dialog);
    if (count == 1) gtk_combo_box_set_active(GTK_COMBO_BOX(combo), 0);
    gtk_widget_show_all(dialog);
    size_t n = 0;
    if (gtk_dialog_run(GTK_DIALOG(dialog)) == GTK_RESPONSE_ACCEPT)
        n = tape_utf8(gtk_combo_box_get_active_id(GTK_COMBO_BOX(combo)), out, cap);
    gtk_widget_destroy(dialog);
    return n;
}

size_t choose_path(int tag, char *out, size_t cap) {
    if (tag == -3 || tag == -4) return choose_stream(tag == -4, out, cap);
    if (tag != -1 && tag != -2) return 0;
    bool folder = tag == -2;
    GtkFileChooserNative *dialog = gtk_file_chooser_native_new(
        folder ? TR("Папка встреч", "Meetings folder") : TR("Импорт записи", "Import recording"),
        tape_owner(), folder ? GTK_FILE_CHOOSER_ACTION_SELECT_FOLDER : GTK_FILE_CHOOSER_ACTION_OPEN,
        TR("Открыть", "Open"), TR("Отмена", "Cancel"));
    GtkFileChooser *picker = GTK_FILE_CHOOSER(dialog);
    gtk_file_chooser_set_local_only(picker, TRUE);
    if (!folder) {
        GtkFileFilter *filter = gtk_file_filter_new();
        gtk_file_filter_set_name(filter, TR("Аудио и видео", "Audio and video"));
        gtk_file_filter_add_mime_type(filter, "audio/*");
        gtk_file_filter_add_mime_type(filter, "video/*");
        gtk_file_chooser_add_filter(picker, filter);
        filter = gtk_file_filter_new();
        gtk_file_filter_set_name(filter, TR("Все файлы", "All files"));
        gtk_file_filter_add_pattern(filter, "*");
        gtk_file_chooser_add_filter(picker, filter);
    }
    size_t n = 0;
    if (gtk_native_dialog_run(GTK_NATIVE_DIALOG(dialog)) == GTK_RESPONSE_ACCEPT) {
        g_autofree char *path = gtk_file_chooser_get_filename(picker);
        n = tape_utf8(path, out, cap);
    }
    g_object_unref(dialog);
    return n;
}
size_t tape_app_name(SLICE(id), char *out, size_t cap) {
    g_autofree char *s = tape_string(id, idN);
    const char *split = s ? strchr(s, ':') : NULL;
    return split ? tape_utf8(split + 1, out, cap) : 0;
}
bool tape_confirm(SLICE(title), SLICE(detail), SLICE(yes)) {
    g_autofree char *t = tape_string(title, titleN);
    g_autofree char *d = tape_string(detail, detailN);
    g_autofree char *y = tape_string(yes, yesN);
    if (!t || !d || !y) return false;
    GtkWidget *dialog = gtk_message_dialog_new(tape_owner(), GTK_DIALOG_MODAL,
        GTK_MESSAGE_QUESTION, GTK_BUTTONS_NONE, "%s", t);
    gtk_window_set_title(GTK_WINDOW(dialog), t);
    gtk_message_dialog_format_secondary_text(GTK_MESSAGE_DIALOG(dialog), "%s", d);
    gtk_dialog_add_buttons(GTK_DIALOG(dialog), TR("Отмена", "Cancel"), GTK_RESPONSE_CANCEL,
                           y, GTK_RESPONSE_ACCEPT, NULL);
    gtk_dialog_set_default_response(GTK_DIALOG(dialog), GTK_RESPONSE_CANCEL);
    bool ok = gtk_dialog_run(GTK_DIALOG(dialog)) == GTK_RESPONSE_ACCEPT;
    gtk_widget_destroy(dialog);
    return ok;
}
void tape_open(SLICE(path)) {
    g_autofree char *s = tape_string(path, pathN);
    if (!s || !(g_file_test(s, G_FILE_TEST_IS_DIR) ||
              (g_str_has_suffix(s, ".md") && g_file_test(s, G_FILE_TEST_IS_REGULAR)))) return;
    g_autoptr(GFile) file = g_file_new_for_path(s);
    g_autofree char *uri = g_file_get_uri(file);
    g_app_info_launch_default_for_uri_async(uri, NULL, NULL, NULL, NULL);
}
void tape_browse(SLICE(url)) {
    g_autofree char *s = tape_string(url, urlN);
    if (s && g_str_has_prefix(s, "https://"))
        g_app_info_launch_default_for_uri_async(s, NULL, NULL, NULL, NULL);
}
bool tape_copy_text(SLICE(text), bool demo) {
    g_autofree char *s = tape_string(text, textN);
    if (!s || !textN) return false;
    if (demo) return true;
    GtkClipboard *clipboard = gtk_clipboard_get(GDK_SELECTION_CLIPBOARD);
    if (!clipboard) return false;
    gtk_clipboard_set_text(clipboard, s, -1);
    gtk_clipboard_store(clipboard);
    return true;
}
void tape_alert(SLICE(text)) {
    if (tape_demo()) return;
    g_autofree char *s = tape_string(text, textN);
    if (!s) return;
    g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, NULL);
    if (!bus) return;
    g_autofree char *body = g_markup_escape_text(s, -1);
    g_dbus_connection_call(bus, "org.freedesktop.Notifications", "/org/freedesktop/Notifications",
        "org.freedesktop.Notifications", "Notify", g_variant_new("(susssasa{sv}i)",
        "Tape", 0u, "", "Tape", body, NULL, NULL, -1), NULL, G_DBUS_CALL_FLAGS_NONE,
        1500, NULL, NULL, NULL);
}

// Bind the key to the full canonical endpoint. A locked/unavailable keyring
// is an error. Never persist credentials alongside the settings.
int tape_secret(int mode, SLICE(base), SLICE(key), char *out, size_t cap) {
    static const SecretSchema schema = {
        .name = "local.tape.recorder", .flags = SECRET_SCHEMA_NONE,
        .attributes = {{"endpoint", SECRET_SCHEMA_ATTRIBUTE_STRING}, {NULL, 0}}
    };
    g_autofree char *endpoint = tape_string(base, baseN);
    g_autoptr(GError) error = NULL;
    if (!endpoint || !baseN || tape_demo()) return -1;
    if (mode == 2) {
        secret_password_clear_sync(&schema, NULL, &error, "endpoint", endpoint, NULL);
        return error ? -1 : 0;
    }
    if (mode == 1) {
        if (!keyN || keyN > 16384) return -1;
        char *value = tape_string(key, keyN);
        if (!value) return -1;
        gboolean ok = secret_password_store_sync(&schema, SECRET_COLLECTION_DEFAULT, "Tape",
            value, NULL, &error, "endpoint", endpoint, NULL);
        secret_password_free(value);
        return ok ? 0 : -1;
    }
    if (mode != 0) return -1;
    char *value = secret_password_lookup_sync(&schema, NULL, &error, "endpoint", endpoint, NULL);
    if (!value) return error ? -1 : 0;
    int n = strlen(value) <= cap ? (int)tape_utf8(value, out, cap) : -1;
    secret_password_free(value);
    return n;
}

GChecksum *tape_sha256_create(void) { return g_checksum_new(G_CHECKSUM_SHA256); }
bool tape_sha256_update(GChecksum *ctx, const uint8_t *bytes, size_t n) {
    if (!ctx || n > G_MAXSSIZE) return false;
    g_checksum_update(ctx, bytes, n);
    return true;
}
bool tape_sha256_finish(GChecksum *ctx, uint8_t *digest, size_t n) {
    if (!ctx || n != 32) return false;
    g_checksum_get_digest(ctx, digest, &n);
    return n == 32;
}
void tape_sha256_destroy(GChecksum *ctx) { g_checksum_free(ctx); }

// Each worker thread starts its own helpers. Use pidfds to avoid signalling
// a recycled PID and leave desktop apps opened via GIO alone.
void tape_end_children(void) {
    g_autoptr(GDir) tasks = g_dir_open("/proc/self/task", 0, NULL);
    if (!tasks) return;
    const char *tid;
    while ((tid = g_dir_read_name(tasks))) {
        g_autofree char *path = g_build_filename("/proc/self/task", tid, "children", NULL);
        FILE *children = fopen(path, "re");
        if (!children) continue;
        int pid;
        while (fscanf(children, "%d", &pid) == 1) {
            int fd = syscall(SYS_pidfd_open, pid, 0);
            if (fd < 0) continue;
            g_autofree char *status = g_strdup_printf("/proc/%d/status", pid);
            g_autofree char *text = NULL;
            if (g_file_get_contents(status, &text, NULL, NULL)) {
                char name[32] = {0};
                char *parent = strstr(text, "\nPPid:");
                if (parent && atoi(parent + 6) == getpid() && sscanf(text, "Name: %31s", name) == 1 &&
                    (!strcmp(name, "ffmpeg") || !strcmp(name, "curl") || !strcmp(name, "tape-asr") ||
                     !strcmp(name, "tape-speakers") || !strcmp(name, "tape-redim") || !strcmp(name, "tape-nemotron")))
                    syscall(SYS_pidfd_send_signal, fd, SIGKILL, NULL, 0);
            }
            close(fd);
        }
        fclose(children);
    }
}

int tape_permission(int kind, bool ask) {
    (void)ask;
    if (tape_demo()) return -1;
    if (kind == 3) return tape_calendar_available();
    return kind == 1 || kind == 2 ? tape_audio_available(kind) : -1;
}
int tape_permission_view(int kind, bool force) { return tape_permission(kind, force); }

// Linux checks the role of the playback stream without inspecting tabs.
int tape_call_tabs(SLICE(id), char *out, size_t cap) { (void)id; (void)idN; (void)out; (void)cap; return -1; }
