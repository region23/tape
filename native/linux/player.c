// Adapt only the two local formats Tape writes. No URI handlers, network
// sources or launch syntax from the user. GStreamer owns playback threads.
#include "host.h"
#include <gst/gst.h>

static GstElement *player;
static bool playing;
static int64_t pending_ms = -1;

static void close_player(void) {
    if (player) {
        gst_element_set_state(player, GST_STATE_NULL);
        gst_object_unref(player);
        player = NULL;
    }
    playing = false;
    pending_ms = -1;
}

static bool seek_player(uint64_t ms, uint64_t end) {
    if (ms > G_MAXINT64 / GST_MSECOND || end > G_MAXINT64 / GST_MSECOND) return false;
    pending_ms = ms;
    return gst_element_seek(player, 1, GST_FORMAT_TIME, GST_SEEK_FLAG_FLUSH | GST_SEEK_FLAG_ACCURATE,
        GST_SEEK_TYPE_SET, ms * GST_MSECOND, end ? GST_SEEK_TYPE_SET : GST_SEEK_TYPE_NONE, end * GST_MSECOND);
}

static bool open_player(SLICE(path), uint64_t ms, uint64_t end) {
    close_player();
    g_autofree char *file = tape_string(path, pathN);
    if (!file || !g_file_test(file, G_FILE_TEST_IS_REGULAR) || !gst_init_check(NULL, NULL, NULL)) return false;
    g_autofree char *pipeline = g_strdup_printf("filesrc name=src ! %s ! audioconvert ! audioresample ! %s",
        end ? "wavparse" : "mpegaudioparse ! mpg123audiodec", tape_demo() ? "fakesink sync=true" : "autoaudiosink");
    g_autoptr(GError) error = NULL;
    player = gst_parse_launch(pipeline, &error);
    if (error || !player) { close_player(); return false; }
    GstElement *src = gst_bin_get_by_name(GST_BIN(player), "src");
    g_object_set(src, "location", file, NULL);
    gst_object_unref(src);
    if (gst_element_set_state(player, GST_STATE_PAUSED) == GST_STATE_CHANGE_FAILURE ||
        gst_element_get_state(player, NULL, NULL, 2 * GST_SECOND) != GST_STATE_CHANGE_SUCCESS ||
        ((ms || end) && !seek_player(ms, end)) ||
        gst_element_set_state(player, GST_STATE_PLAYING) == GST_STATE_CHANGE_FAILURE) {
        close_player();
        return false;
    }
    playing = true;
    return true;
}

bool tape_preview(SLICE(path), uint64_t start, uint64_t end) {
    if (!pathN) { close_player(); return true; }
    if (end <= start) return false;
    return open_player(path, pathN, start, start + MIN(end - start, 8000));
}

int64_t tape_player(int command, SLICE(path), uint64_t ms) {
    if (command == 1 && !open_player(path, pathN, ms, 0)) return -1;
    if (!player) return -1;
    GstBus *bus = gst_element_get_bus(player);
    GstMessage *msg;
    while ((msg = gst_bus_pop(bus))) {
        GstMessageType type = GST_MESSAGE_TYPE(msg);
        gst_message_unref(msg);
        if (type == GST_MESSAGE_ASYNC_DONE) pending_ms = -1;
        // The card retains an open, paused player until Stop or navigation.
        // Rewind at EOS so a second Play starts from the beginning.
        if (type == GST_MESSAGE_EOS) {
            playing = false;
            gst_element_set_state(player, GST_STATE_PAUSED);
            if (!seek_player(0, 0)) type = GST_MESSAGE_ERROR;
        }
        if (type == GST_MESSAGE_ERROR) {
            gst_object_unref(bus);
            close_player();
            return -1;
        }
    }
    gst_object_unref(bus);
    if (command == 5) return playing;
    if (command == 2 || command == 3) {
        playing = command == 3;
        if (gst_element_set_state(player, playing ? GST_STATE_PLAYING : GST_STATE_PAUSED) == GST_STATE_CHANGE_FAILURE) {
            close_player();
            return -1;
        }
    }
    if (command == 4 && !seek_player(ms, 0)) { close_player(); return -1; }
    if (pending_ms >= 0) return pending_ms;
    gint64 at = 0;
    return gst_element_query_position(player, GST_FORMAT_TIME, &at) ? at / GST_MSECOND : 0;
}
