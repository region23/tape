// Common I/O for the macOS benchmark adapters. Match Tape's PCM conversion
// and one-hour bound. Keep file I/O outside both inference timers.
#pragma once
#include <limits.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>

static float *bench_wav(const char *path, int *n) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    float *pcm = NULL;
    char header[12], tag[4];
    uint32_t size;
    int valid = 0;
    if (fread(header, 1, 12, f) != 12 || memcmp(header, "RIFF", 4) || memcmp(header + 8, "WAVE", 4))
        goto done;
    while (fread(tag, 1, 4, f) == 4 && fread(&size, 4, 1, f)) {
        if (!memcmp(tag, "fmt ", 4)) {
            // Little-endian PCM format, mono, 16000 Hz, 32000 B/s, 2 B/frame, 16 bits.
            const uint16_t expected[] = {1, 1, 16000, 0, 32000, 0, 2, 16};
            uint16_t format[8];
            if (size < sizeof format || !fread(format, sizeof format, 1, f) ||
                memcmp(format, expected, sizeof format)) break;
            size -= sizeof format;
            valid = 1;
        } else if (!memcmp(tag, "data", 4)) {
            if (!valid || !size || size % 2 || size > 2 * 16000 * 3600) break;
            *n = (int)(size / 2);
            pcm = malloc(*n * sizeof *pcm);
            if (!pcm) break;
            for (int i = 0; i < *n;) {
                int16_t block[16000];
                int count = *n - i < 16000 ? *n - i : 16000;
                if (fread(block, sizeof *block, count, f) != (size_t)count) {
                    free(pcm);
                    pcm = NULL;
                    break;
                }
                for (int j = 0; j < count; ++j) pcm[i++] = block[j] / 32768.0f;
            }
            break;
        }
        if (fseek(f, (long)size + (size & 1), SEEK_CUR)) break;
    }
done:
    fclose(f);
    return pcm;
}

static double bench_seconds(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec + t.tv_nsec / 1e9;
}

static FILE *bench_output(const char *prefix, int warm) {
    char path[PATH_MAX];
    int n = snprintf(path, sizeof path, "%s.%s.rttm", prefix, warm ? "warm" : "cold");
    return n > 0 && (size_t)n < sizeof path ? fopen(path, "w") : NULL;
}

static int bench_segment(FILE *f, double start, double end, int speaker) {
    return isfinite(start) && start >= 0 && isfinite(end) && end > start && speaker >= 0 &&
           fprintf(f, "SPEAKER bench 1 %.6f %.6f <NA> <NA> s%d <NA> <NA>\n", start, end - start, speaker) > 0;
}

static int bench_report(double cold, double warm) {
    struct rusage usage;
    if (getrusage(RUSAGE_SELF, &usage)) return 1;
    // Darwin reports ru_maxrss in bytes, excluding some device allocations.
    return printf("%.9f\t%.9f\t%ld\n", cold, warm, usage.ru_maxrss) < 0 || fflush(stdout);
}
