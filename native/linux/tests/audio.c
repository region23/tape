// Run only through audio.sh, which provides a private, hardware-free server.
#include "../audio.c"
#include <assert.h>
#include <math.h>
#include <pulse/simple.h>
#include <signal.h>
#include <stdio.h>
#include <sys/wait.h>

static bool unrelated;
static void select_stream(const char *id, const char *label, void *data) {
    if (g_str_has_prefix(label, "TapeFixture ")) *(char **)data = g_strdup(id);
    if (g_str_has_prefix(label, "Unrelated ")) unrelated = true;
}

static double level(int16_t *samples, int frequency) {
    double x = 0, y = 0;
    for (int i = 0; i < RATE / 2; i++) {
        double angle = 2 * G_PI * frequency * i / RATE;
        x += samples[i] * sin(angle);
        y += samples[i] * cos(angle);
    }
    return hypot(x, y) * 4 / RATE;
}

static int read_pair(int16_t *mic, int16_t *call, int frames) {
    return tape_capture_read((unsigned char *)mic, frames * 2, (unsigned char *)call, frames * 2);
}

static void verify_pair(void) {
    int16_t mic[RATE], call[RATE];
    int total = 0;
    while (total < RATE) {
        int n = read_pair(mic + total, call + total, RATE - total);
        assert(n >= 0);
        total += n;
        if (!n) g_usleep(10000);
    }
    double selected = level(call + RATE / 2, 440), unrelated = level(call + RATE / 2, 650);
    double microphone = level(mic + RATE / 2, 880);
    printf("levels: selected %.1f, unrelated %.1f, microphone %.1f\n", selected, unrelated, microphone);
    assert(selected > 100 && unrelated < selected * 0.02);
    assert(microphone > 100 && level(mic + RATE / 2, 440) < microphone * 0.02);
    assert(!tape_capture_missing());
}

// A child with two distinct PulseAudio connections acts as a conferencing
// app. Its only inputs come from this fixture's private virtual devices.
static int duplex(const char *mode) {
    pa_sample_spec spec = { PA_SAMPLE_S16LE, RATE, 1 };
    if (!strcmp(mode, "Phone")) g_setenv("PULSE_PROP_media.role", "phone", TRUE);
    const char *device = !strcmp(mode, "Monitor") ? "mix.monitor" : "fake_mic";
    pa_simple *mic = pa_simple_new(NULL, mode, PA_STREAM_RECORD, device, "Hidden title", &spec, NULL, NULL, NULL);
    pa_simple *speaker = pa_simple_new(NULL, mode, PA_STREAM_PLAYBACK, "mix", "https://hidden.invalid", &spec, NULL, NULL, NULL);
    if (!mic || !speaker) return 1;
    int16_t pcm[320] = {0};
    while (pa_simple_write(speaker, pcm, sizeof(pcm), NULL) == 0 &&
           pa_simple_read(mic, pcm, sizeof(pcm), NULL) == 0) {}
    return 0;
}

static void detection(char *mode, int flag) {
    char *args[] = { "./test-audio", mode, NULL };
    GPid pid;
    assert(g_spawn_async(NULL, args, NULL, G_SPAWN_DO_NOT_REAP_CHILD, NULL, NULL, &pid, NULL));
    char rows[16385] = {0};
    g_autofree char *needle = g_strdup_printf("/test-audio:%s · #", mode);
    int seen = 0;
    for (int i = 0; i < 50 && seen < 3; ++i) {
        g_usleep(50000);
        int n = tape_call_scan(rows, sizeof(rows) - 1);
        if (n < 0) continue;
        rows[n] = 0;
        assert(!strstr(rows, "hidden.invalid") && !strstr(rows, "Hidden title"));
        char **lines = g_strsplit(rows, "\n", -1);
        for (char **line = lines; *line; line++) {
            if (strstr(*line, needle) && **line == flag + '0') seen++;
            if (strstr(*line, ":Unrelated ") || strstr(*line, ":Microphone ")) assert(**line == '4');
        }
        g_strfreev(lines);
    }
    if (seen < 3) fprintf(stderr, "%s expected %d, saw:\n%s", mode, flag, rows);
    assert(seen == 3 && !active);
    kill(pid, SIGTERM);
    waitpid(pid, NULL, 0);
}

static void check_identity(void) {
    pa_proplist *props = pa_proplist_new();
    pa_proplist_sets(props, PA_PROP_APPLICATION_PROCESS_BINARY, "/opt/browser/Browser-Dev");
    pa_proplist_sets(props, PA_PROP_APPLICATION_PROCESS_ID, "111");
    Owner app = stream_owner(1, props);
    assert(!strcmp(app.binary, "browser-dev"));
    Session session = { .listeners = g_array_new(FALSE, FALSE, sizeof(Owner)) };
    g_array_append_val(session.listeners, app);
    pa_proplist_sets(props, PA_PROP_MEDIA_ROLE, "communication");
    app.client = 2;
    assert(activity(&session, &app, props) == 7);
    app.pid++;
    assert(activity(&session, &app, props) == 4); // Same binary but another process.
    app.pid--;
    app.binary[0] = 0;
    assert(activity(&session, &app, props) == 4); // Insufficient metadata across clients.
    app.pid = getpid();
    assert(!external(&app));
    g_array_unref(session.listeners);
    pa_proplist_free(props);
}

int main(int argc, char **argv) {
    const char *server = g_getenv("PULSE_SERVER");
    if (!server || !g_str_has_prefix(server, "unix:/tmp/tape-synthetic.") || !g_str_has_suffix(server, "/native")) return 1;
    if (argc == 2) return duplex(argv[1]);
    check_identity();
    assert(tape_audio_available(2) == 1);
    assert(tape_audio_available(1) == -1); // Output monitor as default microphone.
    int status;
    assert(g_spawn_command_line_sync("pactl set-default-source fake_mic", NULL, NULL, &status, NULL) && !status);
    assert(tape_audio_available(1) == 1);
    detection("Monitor", 4);
    detection("Duplex", 6);
    detection("Phone", 7);
    char *args[] = { "paplay", "-d", "mix", "--client-name=TapeFixture", "440.wav", NULL };
    GPid player;
    assert(g_spawn_async(NULL, args, NULL, G_SPAWN_SEARCH_PATH | G_SPAWN_DO_NOT_REAP_CHILD, NULL, NULL, &player, NULL));
    char *id = NULL;
    for (int i = 0; !id && i < 50; i++) {
        g_usleep(50000);
        tape_sources(select_stream, &id);
    }
    assert(unrelated && id && !tape_capture_start(id, strlen(id) - 1));
    assert(tape_capture_start(id, strlen(id)));
    char scan[16385] = {0};
    assert(tape_call_scan(scan, 1) == -1 && !scan[0]);
    assert(tape_call_scan(scan, sizeof(scan) - 1) > 0 && strstr(scan, id));
    assert(!strstr(scan, "6 ") && !strstr(scan, "7 "));
    verify_pair();
    tape_capture_pause(true);
    int16_t mic, call;
    g_usleep(300000);
    assert(!read_pair(&mic, &call, 1));
    tape_capture_pause(false);
    verify_pair();
    kill(player, SIGTERM);
    waitpid(player, NULL, 0);
    int n = 0;
    for (int i = 0; i < 100 && n >= 0; ++i) {
        g_usleep(10000);
        n = read_pair(&mic, &call, 1);
    }
    assert(n < 0);
    tape_capture_stop();
    assert(!tape_capture_start(id, strlen(id)));
    g_free(id);
    return 0;
}
