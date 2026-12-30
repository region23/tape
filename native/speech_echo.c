#include "speech_echo.h"
#include <onnxruntime_c_api.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// The network keeps its memory outside: every *_out goes back in next time.
static const struct { const char *in, *out; int64_t shape[3]; size_t rank; } States[] = {
    {"io", "io_out", {2,512}, 2}, {"ola", "ola_out", {512}, 1}, {"flags", "flags_out", {5}, 1},
    {"tde_stats", "tde_stats_out", {4,16}, 2}, {"tde_maps", "tde_maps_out", {3,16,100}, 3},
    {"tde_vec", "tde_vec_out", {117}, 1}, {"hist", "hist_out", {100,514}, 2},
    {"lp_xw", "lp_xw_out", {2,4,514}, 3}, {"lp_h", "lp_h_out", {64,32}, 2},
    {"post_xd", "post_xd_out", {20,514}, 2}, {"post_t", "post_t_out", {16,514}, 2},
    {"post_s", "post_s_out", {9,257}, 2},
};
enum { Count = sizeof States / sizeof *States, Flags = 2, Post = Count - 1, Inputs = 5 };

struct Echo {
    OrtEnv *env;
    OrtSessionOptions *options;
    OrtSession *session;
    OrtMemoryInfo *memory;
    OrtValue *values[Inputs], *result, *states[2][Count];
    void *data[2][Count];
    float mic[EchoFrame], far[EchoFrame], out[EchoFrame], post[10];
    int32_t heard, search;
    int turn;
};

static const OrtApi *ort;

static bool ok(OrtStatus *status) {
    if (!status) return true;
    fprintf(stderr, "%s\n", ort->GetErrorMessage(status));
    ort->ReleaseStatus(status);
    return false;
}

static bool tensor(Echo *e, void *data, const int64_t *shape, size_t rank, bool whole, OrtValue **value) {
    size_t n = 4; // Both types used here take four bytes.
    for (size_t i = 0; i < rank; ++i) n *= (size_t)shape[i];
    return ok(ort->CreateTensorWithDataAsOrtValue(e->memory, data, n, shape, rank,
        whole ? ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32 : ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, value));
}

// A path would need wide characters on Windows, bytes work everywhere.
static void *contents(const char *path, size_t *size) {
    FILE *f = fopen(path, "rb");
    if (!f) return NULL;
    void *data = NULL;
    long n = fseek(f, 0, SEEK_END) ? -1 : ftell(f);
    if (n > 0 && n < 1 << 26 && !fseek(f, 0, SEEK_SET) && (data = malloc((size_t)n)) &&
        fread(data, 1, (size_t)n, f) != (size_t)n) {
        free(data);
        data = NULL;
    }
    fclose(f);
    *size = data ? (size_t)n : 0;
    return data;
}

static bool start(Echo *e, const void *model, size_t size) {
    if (!ok(ort->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "tape", &e->env)) ||
        !ok(ort->DisableTelemetryEvents(e->env)) ||
        !ok(ort->CreateSessionOptions(&e->options)) ||
        !ok(ort->SetIntraOpNumThreads(e->options, 1)) || !ok(ort->SetInterOpNumThreads(e->options, 1)) ||
        !ok(ort->CreateSessionFromArray(e->env, model, size, e->options, &e->session)) ||
        !ok(ort->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &e->memory))) return false;
    // The authors' "off": no suppression after the network. Stronger settings
    // hide more of the echo, but they also turned "Thursday at ten" into "2:15".
    // Echo that is left is found by comparing the texts.
    const float plain[10] = {0, 0, 2, .12589254f, .9394131f, 2, .7f, .98f, .1f, .4f};
    memcpy(e->post, plain, sizeof plain);
    e->search = 1; // The delay between the tracks is not known in advance.
    const int64_t frame = EchoFrame, ten = 10;
    if (!tensor(e, e->mic, &frame, 1, false, &e->values[0]) || !tensor(e, e->far, &frame, 1, false, &e->values[1]) ||
        !tensor(e, &e->heard, NULL, 0, true, &e->values[2]) || !tensor(e, &e->search, NULL, 0, true, &e->values[3]) ||
        !tensor(e, e->post, &ten, 1, false, &e->values[4]) || !tensor(e, e->out, &frame, 1, false, &e->result)) return false;
    for (int side = 0; side < 2; ++side) {
        for (int i = 0; i < Count; ++i) {
            size_t n = 1;
            for (size_t k = 0; k < States[i].rank; ++k) n *= (size_t)States[i].shape[k];
            if (!(e->data[side][i] = calloc(n, 4)) ||
                !tensor(e, e->data[side][i], States[i].shape, States[i].rank, i == Flags, &e->states[side][i])) return false;
        }
    }
    ((int32_t *)e->data[0][Flags])[4] = -1;
    float *post = e->data[0][Post];
    for (int i = 0; i < 257; ++i) post[8*257 + i] = 1;
    return true;
}

Echo *echo_open(const char *path) {
    const OrtApiBase *base = OrtGetApiBase();
    ort = base ? base->GetApi(ORT_API_VERSION) : NULL;
    if (!ort) return NULL;
    size_t size = 0;
    void *model = contents(path, &size);
    Echo *e = model ? calloc(1, sizeof *e) : NULL;
    if (e && !start(e, model, size)) {
        echo_close(e);
        e = NULL;
    }
    free(model);
    return e;
}

bool echo_frame(Echo *e, const float *mic, const float *far, bool heard, float *out) {
    memcpy(e->mic, mic, sizeof e->mic);
    memcpy(e->far, far, sizeof e->far);
    e->heard = heard;
    const char *names[Inputs + Count] = {"mic", "ref", "far_active", "tde_on", "post"}, *results[1 + Count] = {"out"};
    const OrtValue *in[Inputs + Count];
    OrtValue *next[1 + Count] = {e->result};
    for (int i = 0; i < Inputs; ++i) in[i] = e->values[i];
    for (int i = 0; i < Count; ++i) {
        names[Inputs + i] = States[i].in;
        in[Inputs + i] = e->states[e->turn][i];
        results[1 + i] = States[i].out;
        next[1 + i] = e->states[!e->turn][i];
    }
    if (!ok(ort->Run(e->session, NULL, names, in, Inputs + Count, results, 1 + Count, next))) return false;
    e->turn = !e->turn;
    for (int i = 0; i < EchoFrame; ++i) out[i] = isfinite(e->out[i]) ? fmaxf(-1, fminf(1, e->out[i])) : 0;
    return true;
}

void echo_close(Echo *e) {
    if (!e) return;
    for (int i = 0; i < Inputs; ++i) if (e->values[i]) ort->ReleaseValue(e->values[i]);
    if (e->result) ort->ReleaseValue(e->result);
    for (int side = 0; side < 2; ++side) {
        for (int i = 0; i < Count; ++i) {
            if (e->states[side][i]) ort->ReleaseValue(e->states[side][i]);
            free(e->data[side][i]);
        }
    }
    if (e->session) ort->ReleaseSession(e->session);
    if (e->options) ort->ReleaseSessionOptions(e->options);
    if (e->memory) ort->ReleaseMemoryInfo(e->memory);
    if (e->env) ort->ReleaseEnv(e->env);
    free(e);
}
