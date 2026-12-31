// Test-only adapter to the speech.cpp C ABI. No voice embeddings or identities.
#include "bench.h"
#include <speech.h>

static int save(const speech_result *result, const char *prefix, int warm) {
    if (!result || speech_result_stop(result) != SPEECH_STOP_COMPLETE ||
        !speech_result_segment_count(result)) return 0;
    FILE *f = bench_output(prefix, warm);
    if (!f) return 0;
    int ok = 1;
    for (size_t i = 0; i < speech_result_segment_count(result); ++i) {
        double start, end;
        int speaker = speech_result_segment_speaker(result, i);
        if (speech_result_segment(result, i, &start, &end, NULL) != SPEECH_OK ||
            !bench_segment(f, start, end, speaker)) {
            ok = 0;
            break;
        }
    }
    return !fclose(f) && ok;
}

int main(int argc, char **argv) {
    if (argc != 5 || (strcmp(argv[1], "cpu") && strcmp(argv[1], "metal"))) {
        fprintf(stderr, "usage: nemotron cpu|metal MODEL.gguf INPUT.wav OUTPUT_PREFIX\n");
        return 2;
    }
    const char *device = !strcmp(argv[1], "cpu") ? "CPU" : "MTL0";
    int n = 0;
    float *pcm = bench_wav(argv[3], &n);
    if (!pcm) {
        fprintf(stderr, "Expected 16 kHz mono PCM16 WAV\n");
        return 2;
    }

    int status = 1;
    speech_load_params *params = NULL;
    speech_model *model = NULL;
    speech_model_info *info = NULL;
    speech_request *request = NULL;
    double elapsed[2];
    double begin = bench_seconds();
    if (speech_load_params_new(&params) != SPEECH_OK ||
        speech_load_params_set_device(params, device) != SPEECH_OK ||
        speech_load_params_set_threads(params, 2) != SPEECH_OK ||
        speech_model_load(argv[2], params, &model) != SPEECH_OK ||
        speech_model_get_info(model, &info) != SPEECH_OK) goto failed;
    // Refuse to report a silent fallback as GPU time.
    if (!speech_model_info_device(info) || strcmp(speech_model_info_device(info), device) ||
        (!strcmp(device, "CPU") && speech_model_info_threads(info) != 2)) {
        fprintf(stderr, "Unexpected speech.cpp device or CPU thread count\n");
        goto done;
    }
    for (int warm = 0; warm <= 1; ++warm) {
        if (warm) begin = bench_seconds();
        if (speech_request_new(model, &request) != SPEECH_OK ||
            speech_request_set_audio(request, pcm, n, 16000) != SPEECH_OK ||
            speech_request_set_string(request, SPEECH_OPT_STREAMING_MODE, "offline") != SPEECH_OK ||
            speech_diarize(request) != SPEECH_OK) goto failed;
        elapsed[warm] = bench_seconds() - begin;
        if (!save(speech_request_result(request), argv[4], warm)) {
            fprintf(stderr, "Missing diarization segments or RTTM output error\n");
            goto done;
        }
        speech_request_free(request);
        request = NULL;
    }
    status = bench_report(elapsed[0], elapsed[1]);
    goto done;
failed:
    fprintf(stderr, "speech.cpp (%s): %s\n", device, speech_last_error());
done:
    speech_request_free(request);
    speech_model_info_free(info);
    speech_model_free(model);
    speech_load_params_free(params);
    free(pcm);
    return status;
}
