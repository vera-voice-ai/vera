#include "vera_sherpa.h"
#include "vendor/sherpa-onnx-c-api.h"
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define FN(name) static __typeof__(name) *p_##name
FN(SherpaOnnxGetVersionStr);
FN(SherpaOnnxCreateVoiceActivityDetector); FN(SherpaOnnxDestroyVoiceActivityDetector);
FN(SherpaOnnxVoiceActivityDetectorAcceptWaveform); FN(SherpaOnnxVoiceActivityDetectorDetected);
FN(SherpaOnnxVoiceActivityDetectorEmpty); FN(SherpaOnnxVoiceActivityDetectorPop); FN(SherpaOnnxVoiceActivityDetectorReset);
FN(SherpaOnnxCreateOfflineRecognizer); FN(SherpaOnnxDestroyOfflineRecognizer);
FN(SherpaOnnxCreateOfflineStream); FN(SherpaOnnxDestroyOfflineStream); FN(SherpaOnnxAcceptWaveformOffline);
FN(SherpaOnnxDecodeOfflineStream); FN(SherpaOnnxGetOfflineStreamResult); FN(SherpaOnnxDestroyOfflineRecognizerResult);

static char error_text[512];
static int loaded = 0;

const char *vera_sherpa_error(void) { return error_text; }

int vera_sherpa_load(const char *path) {
  if (loaded) return 0;
  void *h = dlopen(path, RTLD_NOW | RTLD_LOCAL);
  if (!h) { snprintf(error_text, sizeof error_text, "%s", dlerror()); return -1; }
#define LOAD(name) if (!(p_##name = (__typeof__(p_##name))dlsym(h, #name))) { \
    snprintf(error_text, sizeof error_text, "нет функции %s", #name); return -1; }
  LOAD(SherpaOnnxGetVersionStr);
  LOAD(SherpaOnnxCreateVoiceActivityDetector); LOAD(SherpaOnnxDestroyVoiceActivityDetector);
  LOAD(SherpaOnnxVoiceActivityDetectorAcceptWaveform); LOAD(SherpaOnnxVoiceActivityDetectorDetected);
  LOAD(SherpaOnnxVoiceActivityDetectorEmpty); LOAD(SherpaOnnxVoiceActivityDetectorPop); LOAD(SherpaOnnxVoiceActivityDetectorReset);
  LOAD(SherpaOnnxCreateOfflineRecognizer); LOAD(SherpaOnnxDestroyOfflineRecognizer);
  LOAD(SherpaOnnxCreateOfflineStream); LOAD(SherpaOnnxDestroyOfflineStream); LOAD(SherpaOnnxAcceptWaveformOffline);
  LOAD(SherpaOnnxDecodeOfflineStream); LOAD(SherpaOnnxGetOfflineStreamResult); LOAD(SherpaOnnxDestroyOfflineRecognizerResult);
  loaded = 1;
  return 0;
}

const char *vera_sherpa_version(void) { return loaded ? p_SherpaOnnxGetVersionStr() : ""; }
void vera_sherpa_free(char *text) { free(text); }
static char *copy(const char *s) { return strdup(s ? s : ""); }

void *vera_vad_create(const char *model, float threshold, float min_silence, float min_speech, float max_speech) {
  if (!loaded) return NULL;
  SherpaOnnxVadModelConfig c; memset(&c, 0, sizeof c);
  c.silero_vad.model = model;
  c.silero_vad.threshold = threshold;
  c.silero_vad.min_silence_duration = min_silence;
  c.silero_vad.min_speech_duration = min_speech;
  c.silero_vad.max_speech_duration = max_speech;
  c.silero_vad.window_size = 512;
  c.sample_rate = 16000;
  c.num_threads = 1;
  c.provider = "cpu";
  return (void *)p_SherpaOnnxCreateVoiceActivityDetector(&c, 30.0f);
}
void vera_vad_accept(void *v, const float *s, int32_t n) { p_SherpaOnnxVoiceActivityDetectorAcceptWaveform(v, s, n); }
int vera_vad_detected(void *v) { return p_SherpaOnnxVoiceActivityDetectorDetected(v); }
int vera_vad_pop_all(void *v) {
  int n = 0;
  while (!p_SherpaOnnxVoiceActivityDetectorEmpty(v)) { p_SherpaOnnxVoiceActivityDetectorPop(v); n++; }
  return n;
}
void vera_vad_reset(void *v) { p_SherpaOnnxVoiceActivityDetectorReset(v); }
void vera_vad_destroy(void *v) { if (v) p_SherpaOnnxDestroyVoiceActivityDetector(v); }

void *vera_offline_create_nemo_ctc(const char *model, const char *tokens, int32_t feature_dim, int32_t threads) {
  if (!loaded) return NULL;
  SherpaOnnxOfflineRecognizerConfig c; memset(&c, 0, sizeof c);
  c.feat_config.sample_rate = 16000;
  c.feat_config.feature_dim = feature_dim;
  c.model_config.nemo_ctc.model = model;
  c.model_config.tokens = tokens;
  c.model_config.num_threads = threads;
  c.model_config.provider = "cpu";
  c.decoding_method = "greedy_search";
  return (void *)p_SherpaOnnxCreateOfflineRecognizer(&c);
}
void *vera_offline_create_nemo_transducer(const char *encoder, const char *decoder, const char *joiner,
                                          const char *tokens, int32_t feature_dim, int32_t threads) {
  if (!loaded) return NULL;
  SherpaOnnxOfflineRecognizerConfig c; memset(&c, 0, sizeof c);
  c.feat_config.sample_rate = 16000;
  c.feat_config.feature_dim = feature_dim;
  c.model_config.transducer.encoder = encoder;
  c.model_config.transducer.decoder = decoder;
  c.model_config.transducer.joiner = joiner;
  c.model_config.model_type = "nemo_transducer";
  c.model_config.tokens = tokens;
  c.model_config.num_threads = threads;
  c.model_config.provider = "cpu";
  c.decoding_method = "greedy_search";
  return (void *)p_SherpaOnnxCreateOfflineRecognizer(&c);
}
char *vera_offline_decode(void *r, const float *s, int32_t n, int32_t rate) {
  const SherpaOnnxOfflineStream *st = p_SherpaOnnxCreateOfflineStream(r);
  p_SherpaOnnxAcceptWaveformOffline(st, rate, s, n);
  p_SherpaOnnxDecodeOfflineStream(r, st);
  const SherpaOnnxOfflineRecognizerResult *res = p_SherpaOnnxGetOfflineStreamResult(st);
  char *text = copy(res ? res->text : "");
  if (res) p_SherpaOnnxDestroyOfflineRecognizerResult(res);
  p_SherpaOnnxDestroyOfflineStream(st);
  return text;
}
void vera_offline_destroy(void *r) { if (r) p_SherpaOnnxDestroyOfflineRecognizer(r); }
void *vera_offline_decode_timed(void *r, const float *s, int32_t n, int32_t rate) {
  const SherpaOnnxOfflineStream *st = p_SherpaOnnxCreateOfflineStream(r);
  p_SherpaOnnxAcceptWaveformOffline(st, rate, s, n);
  p_SherpaOnnxDecodeOfflineStream(r, st);
  const SherpaOnnxOfflineRecognizerResult *res = p_SherpaOnnxGetOfflineStreamResult(st);
  p_SherpaOnnxDestroyOfflineStream(st);
  return (void *)res;
}
const char *vera_result_text(void *res) { return res && ((const SherpaOnnxOfflineRecognizerResult *)res)->text ? ((const SherpaOnnxOfflineRecognizerResult *)res)->text : ""; }
int32_t vera_result_count(void *res) { return res ? ((const SherpaOnnxOfflineRecognizerResult *)res)->count : 0; }
const char *vera_result_token(void *res, int32_t i) {
  const SherpaOnnxOfflineRecognizerResult *r = res;
  return (r && r->tokens_arr && i >= 0 && i < r->count) ? r->tokens_arr[i] : "";
}
float vera_result_time(void *res, int32_t i) {
  const SherpaOnnxOfflineRecognizerResult *r = res;
  return (r && r->timestamps && i >= 0 && i < r->count) ? r->timestamps[i] : -1.0f;
}
void vera_result_destroy(void *res) { if (res) p_SherpaOnnxDestroyOfflineRecognizerResult(res); }

