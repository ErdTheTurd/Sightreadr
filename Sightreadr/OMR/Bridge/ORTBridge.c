#include "ORTBridge.h"

#include <stdlib.h>
#include <string.h>

#include <TargetConditionals.h>

#if TARGET_OS_IOS && !TARGET_OS_MACCATALYST

#include <onnxruntime/onnxruntime_c_api.h>

struct ORTSession {
    OrtSession *session;
};

struct ORTDecoderCache {
    OrtValue *values[32];
};

static const OrtApi *g_api = NULL;
static OrtEnv *g_env = NULL;

static char *ort_strdup(const char *msg) {
    if (!msg) {
        msg = "unknown error";
    }
    size_t n = strlen(msg) + 1;
    char *copy = (char *)malloc(n);
    if (!copy) {
        return NULL;
    }
    memcpy(copy, msg, n);
    return copy;
}

static char *ort_status_error(OrtStatus *status) {
    if (!status) {
        return NULL;
    }
    const char *msg = g_api->GetErrorMessage(status);
    char *err = ort_strdup(msg);
    g_api->ReleaseStatus(status);
    return err ? err : ort_strdup("out of memory copying ORT status");
}

#define ORT_CHECK(expr)                                                         \
    do {                                                                        \
        OrtStatus *_st = (expr);                                                \
        if (_st) {                                                              \
            return ort_status_error(_st);                                       \
        }                                                                       \
    } while (0)

static char *ensure_api_and_env(void) {
    if (!g_api) {
        const OrtApiBase *base = OrtGetApiBase();
        if (!base) {
            return ort_strdup("OrtGetApiBase returned NULL");
        }
        g_api = base->GetApi(ORT_API_VERSION);
        if (!g_api) {
            return ort_strdup("OrtGetApiBase()->GetApi returned NULL");
        }
    }
    if (!g_env) {
        OrtStatus *st = g_api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "Sightreadr", &g_env);
        if (st) {
            return ort_status_error(st);
        }
    }
    return NULL;
}

static int32_t argmax_f32(const float *data, size_t count) {
    if (!data || count == 0) {
        return 0;
    }
    size_t best = 0;
    float bestVal = data[0];
    for (size_t i = 1; i < count; i++) {
        if (data[i] > bestVal) {
            bestVal = data[i];
            best = i;
        }
    }
    return (int32_t)best;
}

static char *create_empty_cache_tensors(ORTDecoderCache *cache) {
    OrtAllocator *allocator = NULL;
    ORT_CHECK(g_api->GetAllocatorWithDefaultOptions(&allocator));

    int64_t shape[4] = {1, 8, 0, 64};
    for (int i = 0; i < 32; i++) {
        if (cache->values[i]) {
            g_api->ReleaseValue(cache->values[i]);
            cache->values[i] = NULL;
        }
        ORT_CHECK(g_api->CreateTensorAsOrtValue(
            allocator, shape, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &cache->values[i]));
    }
    return NULL;
}

void ort_free_error(char *err) {
    free(err);
}

char *ort_session_create(const char *modelPath, int intraThreads, ORTSessionRef *out) {
    if (!out) {
        return ort_strdup("out is NULL");
    }
    *out = NULL;
    if (!modelPath) {
        return ort_strdup("modelPath is NULL");
    }

    char *err = ensure_api_and_env();
    if (err) {
        return err;
    }

    OrtSessionOptions *opts = NULL;
    OrtSession *session = NULL;
    ORTSessionRef wrap = NULL;

    OrtStatus *st = g_api->CreateSessionOptions(&opts);
    if (st) {
        return ort_status_error(st);
    }

    st = g_api->SetIntraOpNumThreads(opts, intraThreads > 0 ? intraThreads : 1);
    if (st) {
        g_api->ReleaseSessionOptions(opts);
        return ort_status_error(st);
    }

    st = g_api->SetSessionGraphOptimizationLevel(opts, ORT_ENABLE_ALL);
    if (st) {
        g_api->ReleaseSessionOptions(opts);
        return ort_status_error(st);
    }

    st = g_api->CreateSession(g_env, modelPath, opts, &session);
    g_api->ReleaseSessionOptions(opts);
    if (st) {
        return ort_status_error(st);
    }

    wrap = (ORTSessionRef)calloc(1, sizeof(struct ORTSession));
    if (!wrap) {
        g_api->ReleaseSession(session);
        return ort_strdup("out of memory");
    }
    wrap->session = session;
    *out = wrap;
    return NULL;
}

void ort_session_release(ORTSessionRef session) {
    if (!session) {
        return;
    }
    if (g_api && session->session) {
        g_api->ReleaseSession(session->session);
    }
    free(session);
}

char *ort_run_encoder(ORTSessionRef session, const float *input, float *output) {
    if (!session || !session->session) {
        return ort_strdup("session is NULL");
    }
    if (!input || !output) {
        return ort_strdup("input/output is NULL");
    }

    char *err = ensure_api_and_env();
    if (err) {
        return err;
    }

    OrtMemoryInfo *memInfo = NULL;
    OrtValue *inputTensor = NULL;
    OrtValue *outputTensor = NULL;

    const int64_t inShape[4] = {1, 1, 256, 1280};
    const size_t inBytes = (size_t)1 * 1 * 256 * 1280 * sizeof(float);
    const int64_t outShape[3] = {1, 1280, 512};
    const size_t outElems = (size_t)1 * 1280 * 512;
    const size_t outBytes = outElems * sizeof(float);

    OrtStatus *st = g_api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memInfo);
    if (st) {
        return ort_status_error(st);
    }

    st = g_api->CreateTensorWithDataAsOrtValue(
        memInfo, (void *)input, inBytes, inShape, 4,
        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputTensor);
    if (st) {
        g_api->ReleaseMemoryInfo(memInfo);
        return ort_status_error(st);
    }

    st = g_api->CreateTensorWithDataAsOrtValue(
        memInfo, (void *)output, outBytes, outShape, 3,
        ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &outputTensor);
    if (st) {
        g_api->ReleaseValue(inputTensor);
        g_api->ReleaseMemoryInfo(memInfo);
        return ort_status_error(st);
    }

    const char *inputNames[] = {"input"};
    const char *outputNames[] = {"output"};
    OrtValue *inputs[] = {inputTensor};
    OrtValue *outputs[] = {outputTensor};

    st = g_api->Run(session->session, NULL,
                    inputNames, (const OrtValue *const *)inputs, 1,
                    outputNames, 1, outputs);

    g_api->ReleaseValue(inputTensor);
    g_api->ReleaseValue(outputTensor);
    g_api->ReleaseMemoryInfo(memInfo);

    if (st) {
        return ort_status_error(st);
    }
    return NULL;
}

char *ort_decoder_cache_create(ORTDecoderCache **out) {
    if (!out) {
        return ort_strdup("out is NULL");
    }
    *out = NULL;

    char *err = ensure_api_and_env();
    if (err) {
        return err;
    }

    ORTDecoderCache *cache = (ORTDecoderCache *)calloc(1, sizeof(ORTDecoderCache));
    if (!cache) {
        return ort_strdup("out of memory");
    }

    err = create_empty_cache_tensors(cache);
    if (err) {
        ort_decoder_cache_release(cache);
        return err;
    }

    *out = cache;
    return NULL;
}

char *ort_decoder_cache_reset(ORTDecoderCache *cache) {
    if (!cache) {
        return ort_strdup("cache is NULL");
    }
    char *err = ensure_api_and_env();
    if (err) {
        return err;
    }
    return create_empty_cache_tensors(cache);
}

void ort_decoder_cache_release(ORTDecoderCache *cache) {
    if (!cache) {
        return;
    }
    if (g_api) {
        for (int i = 0; i < 32; i++) {
            if (cache->values[i]) {
                g_api->ReleaseValue(cache->values[i]);
                cache->values[i] = NULL;
            }
        }
    }
    free(cache);
}

char *ort_run_decoder_step(ORTSessionRef session,
                           const int64_t tokens[5],
                           const float *context,
                           int64_t contextLen,
                           int64_t step,
                           ORTDecoderCache *cache,
                           int32_t outArgmax[6]) {
    if (!session || !session->session) {
        return ort_strdup("session is NULL");
    }
    if (!tokens || !cache || !outArgmax) {
        return ort_strdup("tokens/cache/outArgmax is NULL");
    }
    if (contextLen < 0 || step < 0) {
        return ort_strdup("contextLen/step must be >= 0");
    }
    if (contextLen > 0 && !context) {
        return ort_strdup("context is NULL when contextLen > 0");
    }

    char *err = ensure_api_and_env();
    if (err) {
        return err;
    }

    OrtMemoryInfo *memInfo = NULL;
    OrtAllocator *allocator = NULL;
    OrtStatus *st = g_api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memInfo);
    if (st) {
        return ort_status_error(st);
    }
    st = g_api->GetAllocatorWithDefaultOptions(&allocator);
    if (st) {
        g_api->ReleaseMemoryInfo(memInfo);
        return ort_status_error(st);
    }

    /* 39 inputs: 5 token streams + context + cache_len + 32 cache_in */
    enum { kInputCount = 39, kOutputCount = 39 };
    OrtValue *inputs[kInputCount];
    memset(inputs, 0, sizeof(inputs));
    OrtValue *outputs[kOutputCount];
    memset(outputs, 0, sizeof(outputs));

    char *fail = NULL;

    int64_t tokShape[2] = {1, 1};
    int64_t rhythm = tokens[0];
    int64_t pitch = tokens[1];
    int64_t lift = tokens[2];
    int64_t artic = tokens[3];
    int64_t slur = tokens[4];
    int64_t *tokenPtrs[5] = {&rhythm, &pitch, &lift, &artic, &slur};

    for (int i = 0; i < 5; i++) {
        st = g_api->CreateTensorWithDataAsOrtValue(
            memInfo, tokenPtrs[i], sizeof(int64_t), tokShape, 2,
            ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[i]);
        if (st) {
            fail = ort_status_error(st);
            goto cleanup;
        }
    }

    /* context [1, N, 512] */
    int64_t ctxShape[3] = {1, contextLen, 512};
    size_t ctxBytes = (size_t)contextLen * 512 * sizeof(float);
    if (contextLen == 0) {
        st = g_api->CreateTensorAsOrtValue(
            allocator, ctxShape, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[5]);
    } else {
        st = g_api->CreateTensorWithDataAsOrtValue(
            memInfo, (void *)context, ctxBytes, ctxShape, 3,
            ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[5]);
    }
    if (st) {
        fail = ort_status_error(st);
        goto cleanup;
    }

    /* cache_len [1] */
    int64_t cacheLenVal = step;
    int64_t cacheLenShape[1] = {1};
    st = g_api->CreateTensorWithDataAsOrtValue(
        memInfo, &cacheLenVal, sizeof(int64_t), cacheLenShape, 1,
        ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[6]);
    if (st) {
        fail = ort_status_error(st);
        goto cleanup;
    }

    for (int i = 0; i < 32; i++) {
        if (!cache->values[i]) {
            fail = ort_strdup("decoder cache entry is NULL");
            goto cleanup;
        }
        inputs[7 + i] = cache->values[i];
    }

    static const char *inputNames[kInputCount] = {
        "rhythms", "pitchs", "lifts", "articulations", "slurs",
        "context", "cache_len",
        "cache_in0",  "cache_in1",  "cache_in2",  "cache_in3",
        "cache_in4",  "cache_in5",  "cache_in6",  "cache_in7",
        "cache_in8",  "cache_in9",  "cache_in10", "cache_in11",
        "cache_in12", "cache_in13", "cache_in14", "cache_in15",
        "cache_in16", "cache_in17", "cache_in18", "cache_in19",
        "cache_in20", "cache_in21", "cache_in22", "cache_in23",
        "cache_in24", "cache_in25", "cache_in26", "cache_in27",
        "cache_in28", "cache_in29", "cache_in30", "cache_in31",
    };

    static const char *outputNames[kOutputCount] = {
        "out_rhythms", "out_pitchs", "out_lifts", "out_positions",
        "out_articulations", "out_slurs", "attention",
        "cache_out0",  "cache_out1",  "cache_out2",  "cache_out3",
        "cache_out4",  "cache_out5",  "cache_out6",  "cache_out7",
        "cache_out8",  "cache_out9",  "cache_out10", "cache_out11",
        "cache_out12", "cache_out13", "cache_out14", "cache_out15",
        "cache_out16", "cache_out17", "cache_out18", "cache_out19",
        "cache_out20", "cache_out21", "cache_out22", "cache_out23",
        "cache_out24", "cache_out25", "cache_out26", "cache_out27",
        "cache_out28", "cache_out29", "cache_out30", "cache_out31",
    };

    st = g_api->Run(session->session, NULL,
                    inputNames, (const OrtValue *const *)inputs, kInputCount,
                    outputNames, kOutputCount, outputs);
    if (st) {
        fail = ort_status_error(st);
        goto cleanup;
    }

    /* Argmax of each logits stream [1,1,V] */
    static const size_t logitSizes[6] = {278, 72, 7, 5, 89, 5};
    for (int i = 0; i < 6; i++) {
        float *data = NULL;
        st = g_api->GetTensorMutableData(outputs[i], (void **)&data);
        if (st) {
            fail = ort_status_error(st);
            goto cleanup;
        }
        outArgmax[i] = argmax_f32(data, logitSizes[i]);
    }

    /* Replace cache with cache_out0..31 (outputs[7..38]) */
    for (int i = 0; i < 32; i++) {
        if (cache->values[i]) {
            g_api->ReleaseValue(cache->values[i]);
        }
        cache->values[i] = outputs[7 + i];
        outputs[7 + i] = NULL; /* ownership transferred */
    }

cleanup:
    /* Release logit/attention (and any cache_out not transferred). */
    for (int i = 0; i < kOutputCount; i++) {
        if (outputs[i]) {
            g_api->ReleaseValue(outputs[i]);
            outputs[i] = NULL;
        }
    }
    /* Release created inputs 0..6 only; 7..38 are borrowed cache values. */
    for (int i = 0; i < 7; i++) {
        if (inputs[i]) {
            g_api->ReleaseValue(inputs[i]);
            inputs[i] = NULL;
        }
    }
    g_api->ReleaseMemoryInfo(memInfo);
    return fail;
}

#else /* !iOS — stubs so macOS / visionOS still compile */

void ort_free_error(char *err) {
    free(err);
}

static char *stub_error(void) {
    const char *msg = "ONNX Runtime is only available on iOS";
    size_t n = strlen(msg) + 1;
    char *copy = (char *)malloc(n);
    if (!copy) {
        return NULL;
    }
    memcpy(copy, msg, n);
    return copy;
}

char *ort_session_create(const char *modelPath, int intraThreads, ORTSessionRef *out) {
    (void)modelPath;
    (void)intraThreads;
    if (out) {
        *out = NULL;
    }
    return stub_error();
}

void ort_session_release(ORTSessionRef session) {
    (void)session;
}

char *ort_run_encoder(ORTSessionRef session, const float *input, float *output) {
    (void)session;
    (void)input;
    (void)output;
    return stub_error();
}

char *ort_decoder_cache_create(ORTDecoderCache **out) {
    if (out) {
        *out = NULL;
    }
    return stub_error();
}

char *ort_decoder_cache_reset(ORTDecoderCache *cache) {
    (void)cache;
    return stub_error();
}

void ort_decoder_cache_release(ORTDecoderCache *cache) {
    (void)cache;
}

char *ort_run_decoder_step(ORTSessionRef session,
                           const int64_t tokens[5],
                           const float *context,
                           int64_t contextLen,
                           int64_t step,
                           ORTDecoderCache *cache,
                           int32_t outArgmax[6]) {
    (void)session;
    (void)tokens;
    (void)context;
    (void)contextLen;
    (void)step;
    (void)cache;
    (void)outArgmax;
    return stub_error();
}

#endif /* TARGET_OS_IOS && !TARGET_OS_MACCATALYST */
