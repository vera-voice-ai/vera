// Vera's thin bridge to the sherpa-onnx C API. The library is loaded at run time from the app bundle
// (dlopen), so Vera builds and tests without it; nothing is searched for on the machine.
#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Loads libsherpa-onnx-c-api.dylib from `path`. 0 on success, otherwise -1 and `vera_sherpa_error()` says why.
int vera_sherpa_load(const char *path);
const char *vera_sherpa_error(void);
const char *vera_sherpa_version(void);
void vera_sherpa_free(char *text);

// Silero VAD: speech or not, for 512-sample windows at 16 kHz.
void *vera_vad_create(const char *model, float threshold, float min_silence, float min_speech, float max_speech);
void vera_vad_accept(void *vad, const float *samples, int32_t n);
/// The same, with a C++ exception from inside the library caught: 0 — fine, -1 — it threw (`error` says what).
int vera_vad_accept_safe(void *vad, const float *samples, int32_t n, char *error, int32_t error_size);
int vera_vad_detected(void *vad);
/// Pops every finished speech segment; returns how many there were.
int vera_vad_pop_all(void *vad);
void vera_vad_reset(void *vad);
void vera_vad_destroy(void *vad);

// Non-streaming NeMo CTC (GigaAM): one call decodes a whole piece of audio. The text is malloc'd.
void *vera_offline_create_nemo_ctc(const char *model, const char *tokens, int32_t feature_dim, int32_t threads);
// Non-streaming NeMo transducer (GigaAM v4, RNN-T with punctuation): the same decode calls as the CTC one.
void *vera_offline_create_nemo_transducer(const char *encoder, const char *decoder, const char *joiner,
                                          const char *tokens, int32_t feature_dim, int32_t threads);
char *vera_offline_decode(void *recognizer, const float *samples, int32_t n, int32_t sample_rate);
void vera_offline_destroy(void *recognizer);
/* A decode with token times (for video: cuts and captions). The result is the caller's until vera_result_destroy. */
void *vera_offline_decode_timed(void *recognizer, const float *samples, int32_t n, int32_t sample_rate);
const char *vera_result_text(void *result);
int32_t vera_result_count(void *result);
const char *vera_result_token(void *result, int32_t i);
/* seconds from the start of the samples; -1 when the model gives no times */
float vera_result_time(void *result, int32_t i);
void vera_result_destroy(void *result);


#ifdef __cplusplus
}
#endif
