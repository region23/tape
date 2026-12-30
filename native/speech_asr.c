// Stdin receives mono PCM16LE at 16 kHz. Return TinyASR's own per-piece
// JSON to Blood, which owns timestamps, turn-taking and persistence.
// With an echo model stdin holds pairs: the microphone and the other side.
// The second is then removed from the first before recognition.
#include "speech_echo.h"
#include "tinyasr.h"
#include <stdio.h>
#include <string.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

enum { Tail = 16000, Second = 16000, Hangover = 300 };

typedef struct {
    Echo *model;
    float mic[EchoFrame], far[EchoFrame];
    float past[EchoDelay + EchoFrame]; // The original sound, as late as the answer.
    float ready[Second]; // Block size affects where the recognizer splits speech.
    size_t fill, done, skip;
    long quiet; // Samples since the other side was last heard, -1 at first.
} Cleaner;

static int drain(tinyasr_file *session) {
    const char *json;
    while ((json = tinyasr_file_next(session)) != NULL) {
        if (puts(json) == EOF) return 1;
    }
    return 0;
}

// Where nothing was played for a second there is no echo: keep the original.
static int cancel(Cleaner *c, tinyasr_file *session) {
    float peak = 0, out[EchoFrame];
    for (int i = 0; i < EchoFrame; ++i) {
        float v = c->far[i] < 0 ? -c->far[i] : c->far[i];
        if (v > peak) peak = v;
    }
    if (peak < 0.001f) {
        // Dither would mislead the delay estimate.
        memset(c->far, 0, sizeof c->far);
        if (c->quiet >= 0) c->quiet += EchoFrame;
    } else {
        c->quiet = 0;
    }
    memmove(c->past, c->past + EchoFrame, sizeof c->past - sizeof c->mic);
    memcpy(c->past + EchoDelay, c->mic, sizeof c->mic);
    // The network goes on adapting for three seconds of silence, as its authors do.
    if (!echo_frame(c->model, c->mic, c->far, c->quiet >= 0 && c->quiet <= Hangover * EchoFrame, out)) return 1;
    for (int i = 0; i < EchoFrame; ++i) {
        if (c->skip) { --c->skip; continue; }
        // How long the other side had been silent when this sample was recorded.
        long quiet = c->quiet - EchoDelay - EchoFrame + i;
        c->ready[c->done++] = c->quiet < 0 || quiet > Tail ? c->past[i] : out[i];
        if (c->done == Second) {
            tinyasr_file_push(session, c->ready, Second);
            c->done = 0;
        }
    }
    c->fill = 0;
    return drain(session);
}

int main(int argc, char **argv) {
    if ((argc != 4 && argc != 5) || tinyasr_version() != 10) return 2;
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
#endif
    static Cleaner echo = {.quiet = -1, .skip = EchoDelay};
    if (argc == 5 && !(echo.model = echo_open(argv[4]))) return 5;
    char error[512] = {0};
    tinyasr_models *model = tinyasr_load_file(argv[1], argv[2], error, sizeof error);
    if (!model) {
        fprintf(stderr, "%s\n", error);
        return 3;
    }
    tinyasr_set_threads(model, 2);
    tinyasr_file *session = tinyasr_file_new(model, argv[3], 4, error, sizeof error);
    if (!session) {
        fprintf(stderr, "%s\n", error);
        tinyasr_free(model);
        return 4;
    }

    int16_t input[16000];
    float samples[16000];
    int failed = 0;
    size_t count;
    while (!failed && (count = fread(input, sizeof *input, 16000, stdin))) {
        if (echo.model) {
            for (size_t i = 0; i + 1 < count && !failed; i += 2) {
                echo.mic[echo.fill] = input[i] / 32768.0f;
                echo.far[echo.fill] = input[i + 1] / 32768.0f;
                if (++echo.fill == EchoFrame) failed = cancel(&echo, session);
            }
            continue;
        }
        for (size_t i = 0; i < count; ++i) samples[i] = input[i] / 32768.0f;
        tinyasr_file_push(session, samples, count);
        failed = drain(session);
    }
    if (echo.model) {
        // The rest of the last frame, then silence until the answer to it is out.
        for (int late = (int)echo.fill + EchoDelay; late > 0 && !failed; late -= EchoFrame) {
            memset(echo.mic + echo.fill, 0, (EchoFrame - echo.fill) * sizeof(float));
            memset(echo.far + echo.fill, 0, (EchoFrame - echo.fill) * sizeof(float));
            failed = cancel(&echo, session);
        }
        tinyasr_file_push(session, echo.ready, echo.done);
        echo_close(echo.model);
    }
    tinyasr_file_finish(session);
    failed = failed || ferror(stdin) || drain(session) || fflush(stdout);
    tinyasr_file_free(session);
    tinyasr_free(model);
    return failed;
}
