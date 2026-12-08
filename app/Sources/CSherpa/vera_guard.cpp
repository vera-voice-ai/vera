// A C++ exception thrown inside sherpa-onnx (onnxruntime's Ort::Exception) runs through the C API to the caller; in
// Swift nothing can catch it and the app aborts (2026-11-27: Ort::Value::CreateTensor threw in Silero VAD's RunV4).
// Here it is caught at the bridge and turned into a return code: the caller resets the detector and listens on.
#include "vera_sherpa.h"
#include <cstdio>
#include <exception>

extern "C" int vera_vad_accept_safe(void *vad, const float *samples, int32_t n, char *error, int32_t error_size) {
  try {
    vera_vad_accept(vad, samples, n);
    return 0;
  } catch (const std::exception &e) {
    if (error && error_size > 0) std::snprintf(error, (size_t)error_size, "%s", e.what());
  } catch (...) {
    if (error && error_size > 0) std::snprintf(error, (size_t)error_size, "unknown C++ exception");
  }
  return -1;
}
