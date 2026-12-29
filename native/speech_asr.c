// Stdin receives mono PCM16LE at 16 kHz. Return TinyASR's own per-piece
// JSON to Blood, which owns timestamps, turn-taking and persistence.
#include "tinyasr.h"
#include <stdio.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

static int drain(tinyasr_file *session) {
    const char *json;
    while ((json = tinyasr_file_next(session)) != NULL) {
        if (puts(json) == EOF) return 1;
    }
    return 0;
}

int main(int argc, char **argv) {
    if (argc != 4 || tinyasr_version() != 10) return 2;
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
#endif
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
        for (size_t i = 0; i < count; ++i) samples[i] = input[i] / 32768.0f;
        tinyasr_file_push(session, samples, count);
        failed = drain(session);
    }
    tinyasr_file_finish(session);
    failed = failed || ferror(stdin) || drain(session) || fflush(stdout);
    tinyasr_file_free(session);
    tinyasr_free(model);
    return failed;
}
