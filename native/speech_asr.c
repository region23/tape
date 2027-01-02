// Stdin receives mono PCM16LE at 16 kHz. Return TinyASR's own per-piece
// JSON to Blood, which owns timestamps, turn-taking and persistence.
// With an echo model stdin holds pairs: the microphone and the other side.
// The second is then removed from the first before recognition.
#include "speech_echo.h"
#include "tinyasr.h"
#include "tinylid.h"
#include <sherpa-onnx/c-api/c-api.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#ifdef __APPLE__
#include <sys/sysctl.h>
#endif
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

enum { Tail = 16000, Second = 16000, Hangover = 300 };

// On Apple Silicon use up to four performance cores for the ASR encoder.
// Avoid mixing clusters on smaller Macs. TinyLID has its own thread budget.
static unsigned asr_threads(void) {
#if defined(__APPLE__) && defined(__aarch64__)
    int cores = 0;
    size_t size = sizeof cores;
    if (sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, NULL, 0) == 0 &&
        size == sizeof cores && cores >= 4) return 4;
#endif
    return 2;
}

// Silero already removed silence for the classifier. Do not run TinyLID's
// optional second VAD, which would discard the original sample positions.
static TinylidModel *load_lid(const char *path) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    long length = fseek(f, 0, SEEK_END) ? -1 : ftell(f);
    uint8_t *bytes = length > 0 && length < 16 * 1024 * 1024 ? malloc((size_t)length) : NULL;
    TinylidModel *model = NULL;
    if (bytes && !fseek(f, 0, SEEK_SET) && fread(bytes, 1, (size_t)length, f) == (size_t)length)
        model = tinylid_load(bytes, (size_t)length);
    free(bytes);
    fclose(f);
    return model;
}

static int detect(const char *model, const char *silero) {
    TinylidModel *lid = load_lid(model);
    if (!lid) return 6;
    tinylid_set_threads(lid, 2);
    enum { Window = 512 };
    SherpaOnnxVadModelConfig config = {
        .silero_vad = { .model = silero, .threshold = .45f, .min_silence_duration = .096f,
            .min_speech_duration = .128f, .window_size = Window, .max_speech_duration = 12 },
        .sample_rate = Second, .num_threads = 1, .provider = "cpu"
    };
    const SherpaOnnxVoiceActivityDetector *vad = SherpaOnnxCreateVoiceActivityDetector(&config, 32);
    if (!vad) { tinylid_free(lid); return 6; }
    int16_t input[Window];
    float samples[Window];
    long long base = 0;
    int at = 0, last = 0, failed = 0;
    for (;;) {
        size_t n = fread(input, sizeof *input, Window, stdin);
        if (n) {
            for (size_t i = 0; i < Window; ++i) samples[i] = i < n ? input[i] / 32768.0f : 0;
            SherpaOnnxVoiceActivityDetectorAcceptWaveform(vad, samples, Window);
            at += (int)n;
        }
        // Bound both the VAD ring and its 32-bit sample counter, including
        // continuous speech or a very long track without any speech.
        if (!SherpaOnnxVoiceActivityDetectorDetected(vad)) last = at;
        int reset = at - last >= 20 * Second || at >= 3600 * Second;
        if (reset || n < Window) SherpaOnnxVoiceActivityDetectorFlush(vad);
        while (!SherpaOnnxVoiceActivityDetectorEmpty(vad)) {
            const SherpaOnnxSpeechSegment *s = SherpaOnnxVoiceActivityDetectorFront(vad);
            if (!s) { failed = 1; break; }
            char lang[8];
            float confidence = 0;
            int end = s->start + s->n;
            if (end > at) end = at;
            if (s->start < 0 || end <= s->start ||
                tinylid_detect(lid, s->samples, end - s->start, "ru,en,uk", lang, sizeof lang, &confidence) != 1 ||
                printf("{\"start\":%lld,\"end\":%lld,\"language\":\"%s\",\"confidence\":%.6f}\n",
                    base + s->start, base + end, lang, confidence) < 0) failed = 1;
            SherpaOnnxDestroySpeechSegment(s);
            SherpaOnnxVoiceActivityDetectorPop(vad);
            if (failed) break;
        }
        if (failed || n < Window) break;
        if (reset) {
            SherpaOnnxVoiceActivityDetectorReset(vad);
            base += at;
            at = last = 0;
        }
    }
    SherpaOnnxDestroyVoiceActivityDetector(vad);
    tinylid_free(lid);
    return failed || ferror(stdin) || fflush(stdout);
}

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

// Blood supplies a strictly increasing list of changes of language, in
// samples, followed by a blank line and a single stream of original PCM.
typedef struct { size_t start; char lang[3]; } Change;
typedef struct {
    tinyasr_models *model;
    tinyasr_file *file;
    Change *plan;
    size_t count, next, pos;
} Decoder;

static int read_plan(Decoder *d) {
    char line[48], extra;
    size_t capacity = 0;
    while (fgets(line, sizeof line, stdin)) {
        if (!strcmp(line, "\n")) return !d->count;
        Change change;
        if (sscanf(line, "%10zu %2s %c", &change.start, change.lang, &extra) != 2 ||
            (d->count ? change.start <= d->plan[d->count - 1].start : change.start != 0) ||
            (strcmp(change.lang, "ru") && strcmp(change.lang, "uk") && strcmp(change.lang, "en"))) return 1;
        if (d->count == capacity) {
            if (capacity >= 1048576) return 1;
            capacity = capacity ? capacity * 2 : 32;
            Change *p = realloc(d->plan, capacity * sizeof *p);
            if (!p) return 1;
            d->plan = p;
        }
        d->plan[d->count++] = change;
    }
    return 1;
}

static int start_file(Decoder *d, const char *lang) {
    char error[512] = {0};
    d->file = tinyasr_file_new(d->model, lang, 4, error, sizeof error);
    if (!d->file) { fprintf(stderr, "%s\n", error); return 1; }
    return 0;
}

static int finish_file(Decoder *d) {
    if (!d->file) return 0;
    tinyasr_file_finish(d->file);
    int failed = drain(d->file);
    tinyasr_file_free(d->file);
    d->file = NULL;
    return failed;
}

static int feed(Decoder *d, const float *pcm, size_t count) {
    while (count) {
        if (d->next < d->count && d->pos == d->plan[d->next].start) {
            if (finish_file(d) || start_file(d, d->plan[d->next++].lang)) return 1;
            // Each new session's timestamps are relative to its first sample.
            if (printf("@%zu\n", d->pos) < 0) return 1;
        }
        size_t n = count;
        if (d->next < d->count && d->plan[d->next].start - d->pos < n)
            n = d->plan[d->next].start - d->pos;
        tinyasr_file_push(d->file, pcm, n);
        if (drain(d->file)) return 1;
        d->pos += n;
        pcm += n;
        count -= n;
    }
    return 0;
}

// Where nothing was played for a second there is no echo: keep the original.
static int cancel(Cleaner *c, Decoder *d) {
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
            if (feed(d, c->ready, Second)) return 1;
            c->done = 0;
        }
    }
    c->fill = 0;
    return 0;
}

int main(int argc, char **argv) {
    if ((argc != 4 && argc != 5) || tinyasr_version() != 10) return 2;
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
#endif
    if (argc == 4 && !strcmp(argv[3], "lid")) return detect(argv[1], argv[2]);
    static Cleaner echo = {.quiet = -1, .skip = EchoDelay};
    if (argc == 5 && !(echo.model = echo_open(argv[4]))) return 5;
    char error[512] = {0};
    tinyasr_models *model = tinyasr_load_file(argv[1], argv[2], error, sizeof error);
    if (!model) {
        fprintf(stderr, "%s\n", error);
        return 3;
    }
    tinyasr_set_threads(model, asr_threads());
    Decoder d = {.model = model};
    if (!strcmp(argv[3], "auto") ? read_plan(&d) : start_file(&d, argv[3])) {
        free(d.plan);
        if (echo.model) echo_close(echo.model);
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
                if (++echo.fill == EchoFrame) failed = cancel(&echo, &d);
            }
            continue;
        }
        for (size_t i = 0; i < count; ++i) samples[i] = input[i] / 32768.0f;
        failed = feed(&d, samples, count);
    }
    if (echo.model) {
        // The rest of the last frame, then silence until the answer to it is out.
        for (int late = (int)echo.fill + EchoDelay; late > 0 && !failed; late -= EchoFrame) {
            memset(echo.mic + echo.fill, 0, (EchoFrame - echo.fill) * sizeof(float));
            memset(echo.far + echo.fill, 0, (EchoFrame - echo.fill) * sizeof(float));
            failed = cancel(&echo, &d);
        }
        if (!failed) failed = feed(&d, echo.ready, echo.done);
        echo_close(echo.model);
    }
    failed = finish_file(&d) || failed || d.next != d.count || ferror(stdin) || fflush(stdout);
    free(d.plan);
    tinyasr_free(model);
    return failed;
}
