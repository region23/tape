// Standalone benchmark of Tape's speaker C API. sherpa.sh supplies the
// matching c-api.h for each binary. No identity matching or voice profiles.
#include "bench.h"
#include <string.h>

static int write_turns(const SherpaOnnxOfflineSpeakerDiarizationResult *result,
                       const char *prefix, int warm) {
    int count = SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result);
    if (count <= 0) return 0;
    const SherpaOnnxOfflineSpeakerDiarizationSegment *turns =
        SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result);
    if (!turns) return 0;
    FILE *f = bench_output(prefix, warm);
    int ok = f != NULL;
    for (int i = 0; ok && i < count; ++i) {
        ok = bench_segment(f, turns[i].start, turns[i].end, turns[i].speaker);
    }
    if (f && fclose(f)) ok = 0;
    SherpaOnnxOfflineSpeakerDiarizationDestroySegment(turns);
    return ok;
}

int main(int argc, char **argv) {
    int once = argc == 5 && !strcmp(argv[4], "--quality-only");
    if (argc != 4 && !once) {
        fprintf(stderr, "Usage: %s THRESHOLD WAV OUTPUT_PREFIX [--quality-only]\n", argv[0]);
        return 2;
    }
    if (strcmp(SherpaOnnxGetVersionStr(), SHERPA_VERSION)) {
        fprintf(stderr, "Expected sherpa-onnx %s\n", SHERPA_VERSION);
        return 2;
    }
    char *end;
    float threshold = strtof(argv[1], &end);
    if (*end || !(threshold > 0 && threshold <= 2)) return 2;
    int n;
    float *pcm = bench_wav(argv[2], &n);
    if (!pcm) return 1;
    // Keep in sync with native/speech_speakers.c, varying only threshold.
    SherpaOnnxOfflineSpeakerDiarizationConfig config = {
        .segmentation = {.pyannote.model = ".speech/segment.onnx", .provider = "cpu", .num_threads = 2},
        .embedding = {.model = ".speech/speaker.onnx", .provider = "cpu", .num_threads = 2},
        .clustering = {.num_clusters = -1, .threshold = threshold},
        .min_duration_on = 0.25f, .min_duration_off = 0.35f
    };
    double elapsed[2];
    double start = bench_seconds();
    const SherpaOnnxOfflineSpeakerDiarization *sd =
        SherpaOnnxCreateOfflineSpeakerDiarization(&config);
    int ok = sd != NULL;
    for (int warm = 0; ok && warm < (once ? 1 : 2); ++warm) {
        if (warm) start = bench_seconds();
        const SherpaOnnxOfflineSpeakerDiarizationResult *result =
            SherpaOnnxOfflineSpeakerDiarizationProcess(sd, pcm, n);
        elapsed[warm] = bench_seconds() - start;
        ok = result && write_turns(result, argv[3], warm);
        if (result) SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result);
    }
    if (sd) SherpaOnnxDestroyOfflineSpeakerDiarization(sd);
    free(pcm);
    if (!ok) {
        fprintf(stderr, "sherpa-onnx %s failed to produce speech RTTM\n", SHERPA_VERSION);
        return 1;
    }
    return once ? 0 : bench_report(elapsed[0], elapsed[1]);
}
