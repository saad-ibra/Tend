#ifndef TEND_WHISPER_BRIDGE_H
#define TEND_WHISPER_BRIDGE_H

#include "tend_ai_common.h"
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Initializes a whisper_context from a GGML quantized .bin model file.
// Returns opaque handle or NULL on error.
TEND_EXPORT void * tend_whisper_init(const char * model_path);

// Transcribes 16kHz mono float32 PCM samples normalized to [-1.0, 1.0].
// Returns UTF-8 byte length written to out_buf (>= 0) on success, or negative error code.
TEND_EXPORT int32_t tend_whisper_transcribe_pcm(
    void * handle,
    const float * samples,
    int32_t n_samples,
    int32_t n_threads,
    char * out_buf,
    int32_t out_buf_size
);

// Decodes a 16-bit PCM WAV file (resamples/downmixes to 16kHz mono if needed) and transcribes it.
// Returns UTF-8 byte length written to out_buf (>= 0) on success, or negative error code.
TEND_EXPORT int32_t tend_whisper_transcribe_wav(
    void * handle,
    const char * wav_path,
    int32_t n_threads,
    char * out_buf,
    int32_t out_buf_size
);

// Frees whisper_context resources.
TEND_EXPORT void tend_whisper_free(void * handle);

#ifdef __cplusplus
}
#endif

#endif // TEND_WHISPER_BRIDGE_H
