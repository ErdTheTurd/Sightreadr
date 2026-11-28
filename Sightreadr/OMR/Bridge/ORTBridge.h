#ifndef SIGHTREADR_ORT_BRIDGE_H
#define SIGHTREADR_ORT_BRIDGE_H

#include <stdint.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Opaque ONNX Runtime session.
typedef struct ORTSession *ORTSessionRef;

/// Owns 32 KV-cache OrtValues for the homr decoder (cache_in0..31).
typedef struct ORTDecoderCache ORTDecoderCache;

/// Free a malloc'd error string returned by the bridge. No-op on NULL.
void ort_free_error(char *err);

/// Create a CPU session for the model at `modelPath`.
/// On success returns NULL and writes the session to `*out`.
/// On failure returns a malloc'd error string (caller frees with ort_free_error).
char *ort_session_create(const char *modelPath, int intraThreads, ORTSessionRef *out);

/// Release a session created by ort_session_create. Safe with NULL.
void ort_session_release(ORTSessionRef session);

/// Run the homr encoder: input float32 [1,1,256,1280] -> output float32 [1,1280,512] (caller-allocated).
char *ort_run_encoder(ORTSessionRef session, const float *input, float *output);

/// Allocate an empty decoder cache (step 0 / zero-length tensors).
char *ort_decoder_cache_create(ORTDecoderCache **out);

/// Reset cache to step-0 empty tensors (releases previous OrtValues).
char *ort_decoder_cache_reset(ORTDecoderCache *cache);

/// Release a decoder cache. Safe with NULL.
void ort_decoder_cache_release(ORTDecoderCache *cache);

/// One homr decoder step.
/// `tokens`: rhythms, pitchs, lifts, articulations, slurs (int64).
/// `context`: [1, contextLen, 512] row-major; contextLen is 1280 at step 0, else 0.
/// `step`: cache_len / current sequence index.
/// `outArgmax`: rhythm, pitch, lift, position, articulation, slur.
char *ort_run_decoder_step(ORTSessionRef session,
                           const int64_t tokens[5],
                           const float *context,
                           int64_t contextLen,
                           int64_t step,
                           ORTDecoderCache *cache,
                           int32_t outArgmax[6]);

#ifdef __cplusplus
}
#endif

#endif /* SIGHTREADR_ORT_BRIDGE_H */
