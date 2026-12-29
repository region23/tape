// Bridge the two CPU-only sherpa-onnx C APIs. Speech samples come from
// Blood over stdin. No profile storage or identity decisions in the adapter.
#include <sherpa-onnx/c-api/c-api.h>
#include <stdio.h>
#include <stdlib.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

static int embedding(const char *model, const float *pcm, int n) {
    SherpaOnnxSpeakerEmbeddingExtractorConfig config = {
        .model = model, .provider = "cpu", .num_threads = 2
    };
    const SherpaOnnxSpeakerEmbeddingExtractor *extractor =
        SherpaOnnxCreateSpeakerEmbeddingExtractor(&config);
    if (!extractor) return 1;
    const SherpaOnnxOnlineStream *stream =
        SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor);
    int ok = 0;
    if (stream) {
        SherpaOnnxOnlineStreamAcceptWaveform(stream, 16000, pcm, n);
        SherpaOnnxOnlineStreamInputFinished(stream);
        if (SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor, stream)) {
            int dim = SherpaOnnxSpeakerEmbeddingExtractorDim(extractor);
            const float *values =
                SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(extractor, stream);
            if (values) {
                putchar('[');
                for (int i = 0; i < dim; ++i) printf("%s%.9g", i ? "," : "", values[i]);
                puts("]");
                SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(values);
                ok = 1;
            }
        }
        SherpaOnnxDestroyOnlineStream(stream);
    }
    SherpaOnnxDestroySpeakerEmbeddingExtractor(extractor);
    return !ok;
}

static int diarize(const char *segment, const char *model, const float *pcm, int n) {
    SherpaOnnxOfflineSpeakerDiarizationConfig config = {
        .segmentation = {.pyannote.model = segment, .provider = "cpu", .num_threads = 2},
        .embedding = {.model = model, .provider = "cpu", .num_threads = 2},
        .clustering = {.num_clusters = -1, .threshold = 0.5f},
        .min_duration_on = 0.25f, .min_duration_off = 0.35f
    };
    const SherpaOnnxOfflineSpeakerDiarization *sd =
        SherpaOnnxCreateOfflineSpeakerDiarization(&config);
    if (!sd) return 1;
    const SherpaOnnxOfflineSpeakerDiarizationResult *result =
        SherpaOnnxOfflineSpeakerDiarizationProcess(sd, pcm, n);
    int ok = 0;
    if (result) {
        int count = SherpaOnnxOfflineSpeakerDiarizationResultGetNumSegments(result);
        const SherpaOnnxOfflineSpeakerDiarizationSegment *turns =
            SherpaOnnxOfflineSpeakerDiarizationResultSortByStartTime(result);
        if (turns || count == 0) {
            putchar('[');
            for (int i = 0; i < count; ++i) {
                printf("%s{\"start\":%.4f,\"end\":%.4f,\"speaker\":%d}",
                       i ? "," : "", turns[i].start, turns[i].end, turns[i].speaker);
            }
            puts("]");
            ok = 1;
        }
        if (turns) SherpaOnnxOfflineSpeakerDiarizationDestroySegment(turns);
        SherpaOnnxOfflineSpeakerDiarizationDestroyResult(result);
    }
    SherpaOnnxDestroyOfflineSpeakerDiarization(sd);
    return !ok;
}

int main(int argc, char **argv) {
    if (argc != 3 && argc != 4) return 2;
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
#endif
    // The offline API requires contiguous float samples. Bound peak RAM
    // and fail explicitly if the sender supplies the wrong sample count.
    long n = strtol(argv[argc - 1], NULL, 10);
    if (n <= 0 || n > 16000 * 3600) return 2;
    float *pcm = malloc(sizeof(float) * n);
    if (!pcm) return 3;
    int16_t input[16000];
    for (long at = 0; at < n;) {
        long left = n - at;
        size_t count = fread(input, sizeof *input, left < 16000 ? left : 16000, stdin);
        if (!count) {
            free(pcm);
            return 4;
        }
        for (size_t i = 0; i < count; ++i) pcm[at++] = input[i] / 32768.0f;
    }
    int failed = argc == 4 ? diarize(argv[1], argv[2], pcm, (int)n)
                           : embedding(argv[1], pcm, (int)n);
    free(pcm);
    return failed || fflush(stdout);
}
