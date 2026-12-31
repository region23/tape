// ReDimNet2 B2 VoxCeleb LM, ONNX Runtime CPU. The model includes its own
// waveform normalization, pre-emphasis and mel bank. Tape supplies one
// isolated 2–8 second clip over stdin. No profile or recording paths here.
#include <onnxruntime_c_api.h>
#include <math.h>
#include <stdio.h>
#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#endif

enum { Rate = 16000, Dim = 192 };

static bool extract(const ORTCHAR_T *model, float *pcm, size_t count, float output[Dim]) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) return false;
    OrtEnv *env = NULL;
    OrtSessionOptions *options = NULL;
    OrtSession *session = NULL;
    OrtMemoryInfo *memory = NULL;
    OrtValue *in = NULL, *out = NULL;
    const char *input = "pcm", *result = "embedding";
    const int64_t samples[] = {1, (int64_t)count}, shape[] = {1, Dim};
    OrtStatus *error = NULL;
#define CHECK(call) do { if ((error = api->call) != NULL) goto done; } while (0)
    CHECK(CreateEnv(ORT_LOGGING_LEVEL_ERROR, "tape", &env));
    CHECK(DisableTelemetryEvents(env));
    CHECK(CreateSessionOptions(&options));
    CHECK(SetIntraOpNumThreads(options, 2));
    CHECK(SetInterOpNumThreads(options, 1));
    // The pinned export already contains the CPU graph fusions. Repeating
    // optimization for each short clip would dominate process startup.
    CHECK(SetSessionGraphOptimizationLevel(options, ORT_DISABLE_ALL));
    CHECK(CreateSession(env, model, options, &session));
    CHECK(CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memory));
    CHECK(CreateTensorWithDataAsOrtValue(memory, pcm, count * sizeof(float), samples, 2,
                                        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &in));
    CHECK(CreateTensorWithDataAsOrtValue(memory, output, Dim * sizeof(float), shape, 2,
                                        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &out));
    const OrtValue *inputs[] = {in};
    CHECK(Run(session, NULL, &input, inputs, 1, &result, 1, &out));
#undef CHECK
done:
    if (out) api->ReleaseValue(out);
    if (in) api->ReleaseValue(in);
    if (memory) api->ReleaseMemoryInfo(memory);
    if (session) api->ReleaseSession(session);
    if (options) api->ReleaseSessionOptions(options);
    if (env) api->ReleaseEnv(env);
    if (!error) return true;
    api->ReleaseStatus(error);
    return false;
}

#ifdef _WIN32
int wmain(int argc, wchar_t **argv) {
    if (_setmode(_fileno(stdin), _O_BINARY) < 0) return 2;
#else
int main(int argc, char **argv) {
#endif
    if (argc != 3) return 2;
    size_t n = 0;
    for (const ORTCHAR_T *p = argv[2]; *p; ++p) {
        if (*p < '0' || *p > '9') return 2;
        n = n * 10 + (*p - '0');
        if (n > 8 * Rate) return 2;
    }
    if (n < 2 * Rate) return 2;
    static int16_t input[8 * Rate];
    static float pcm[8 * Rate];
    if (fread(input, sizeof *input, n, stdin) != n || fgetc(stdin) != EOF || ferror(stdin)) return 3;
    bool constant = true;
    for (size_t i = 0; i < n; i++) {
        if (input[i] != input[0]) constant = false;
        pcm[i] = input[i] / 32768.0f;
    }
    float vector[Dim];
    if (constant || !extract(argv[1], pcm, n, vector)) return 4;
    double norm = 0;
    for (int i = 0; i < Dim; i++) norm += (double)vector[i] * vector[i];
    if (!isfinite(norm) || norm < 1e-24) return 5;
    for (int i = 0; i < Dim; i++) printf("%c%.9g", i ? ',' : '[', vector[i]);
    puts("]");
    return fflush(stdout) || ferror(stdout);
}
