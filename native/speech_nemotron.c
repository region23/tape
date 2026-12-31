// speech.cpp's Sortformer C ABI. Blood supplies 16 kHz mono PCM16LE on
// stdin and receives anonymous turns only. No ASR, profiles or file access
// other than loading the local GGUF. Both supported targets are little-endian.
#include <speech.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#endif

enum { Rate = 16000, Speakers = 8 };

static speech_model *load(const char *path, const char *device, int warmup) {
    speech_load_params *params = NULL;
    speech_model *model = NULL;
    if (speech_load_params_new(&params) == SPEECH_OK &&
        speech_load_params_set_device(params, device) == SPEECH_OK &&
        speech_load_params_set_threads(params, 2) == SPEECH_OK &&
        speech_load_params_set_warmup(params, warmup) == SPEECH_OK &&
        speech_model_load(path, params, &model) == SPEECH_OK) {
        fprintf(stderr, "Nemotron: %s\n", device);
    }
    speech_load_params_free(params);
    return model;
}

typedef struct { double start, end; int slot; } Turn;

// The incremental API can deliver a short interruption before the longer
// turn it interrupted. Tape consumes the ordering of speech_diarize().
static int by_start(const void *lhs, const void *rhs) {
    const Turn *a = lhs, *b = rhs;
    if (a->start != b->start) return a->start < b->start ? -1 : 1;
    return a->slot - b->slot;
}

static int emit(const speech_diarization *stream, double duration) {
    const size_t count = speech_diarization_segment_count(stream);
    if (!count) return puts("[]") == EOF || fflush(stdout);
    Turn *turns = calloc(count, sizeof *turns);
    if (!turns) return 1;
    for (size_t i = 0; i < count; ++i) {
        Turn *t = &turns[i];
        if (speech_diarization_segment(stream, i, &t->start, &t->end, &t->slot) != SPEECH_OK ||
            t->slot < 0 || t->slot >= Speakers || !isfinite(t->start) || !isfinite(t->end) ||
            t->start < 0 || t->end <= t->start) {
            free(turns);
            return 1;
        }
    }
    qsort(turns, count, sizeof *turns, by_start);
    int ids[Speakers] = {0}, voices = 0;
    putchar('[');
    for (size_t i = 0; i < count; ++i) {
        Turn t = turns[i];
        // The last padded frame can extend past the actual PCM. In a long
        // meeting it must not overlap the beginning of the next Blood window.
        if (t.start >= duration) break;
        if (t.end > duration) t.end = duration;
        if (!ids[t.slot]) ids[t.slot] = ++voices;
        printf("%s{\"start\":%.4f,\"end\":%.4f,\"speaker\":%d}",
               i ? "," : "", t.start, t.end, ids[t.slot] - 1);
    }
    free(turns);
    puts("]");
    return ferror(stdout) || fflush(stdout);
}

static int run(const char *path, long count) {
    if (count < 1 || count > 3600L * Rate) return 2;
    speech_model *model = NULL;
#ifdef __APPLE__
    // Compile Metal pipelines before consuming stdin so unavailable Metal
    // can fall back to CPU without buffering the recording.
    model = load(path, "MTL0", 1);
#endif
    if (!model) model = load(path, "CPU", 0);
    if (!model) return 3;
    int status = 1;
    speech_request *request = NULL;
    speech_diarization *stream = NULL;
    if (speech_request_new(model, &request) != SPEECH_OK ||
        speech_request_set_string(request, SPEECH_OPT_STREAMING_MODE, "offline") != SPEECH_OK ||
        speech_diarization_start(request, Rate, &stream) != SPEECH_OK) goto done;
    int16_t input[Rate];
    float samples[Rate];
    for (long left = count; left > 0;) {
        size_t n = left < Rate ? (size_t)left : Rate;
        if (fread(input, sizeof *input, n, stdin) != n) goto done;
        for (size_t i = 0; i < n; ++i) samples[i] = input[i] / 32768.0f;
        if (speech_diarization_push(stream, samples, n) != SPEECH_OK) goto done;
        left -= (long)n;
    }
    if (fgetc(stdin) != EOF || ferror(stdin) || speech_diarization_end(stream) != SPEECH_OK) goto done;
    status = emit(stream, (double)count / Rate);
done:
    speech_diarization_free(stream);
    speech_request_free(request);
    speech_model_free(model);
    return status;
}

#ifdef _WIN32
// speech.cpp expects UTF-8 paths, including on Windows.
int wmain(int argc, wchar_t **argv) {
    if (argc != 3 || _setmode(_fileno(stdin), _O_BINARY) < 0) return 2;
    wchar_t *tail;
    long count = wcstol(argv[2], &tail, 10);
    if (*tail) return 2;
    int size = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, argv[1], -1, NULL, 0, NULL, NULL);
    if (!size) return 2;
    char *path = malloc((size_t)size);
    if (!path) return 3;
    int result = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, argv[1], -1, path, size, NULL, NULL)
                     ? run(path, count) : 2;
    free(path);
    return result;
}
#else
int main(int argc, char **argv) {
    if (argc != 3) return 2;
    char *tail;
    long count = strtol(argv[2], &tail, 10);
    return *tail ? 2 : run(argv[1], count);
}
#endif
