#ifndef TEND_LLAMA_BRIDGE_H
#define TEND_LLAMA_BRIDGE_H

#include "tend_ai_common.h"
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Loads a GGUF quantized LLM using mmap and allocates context with mobile-safe memory settings.
// Returns opaque handle or NULL on error.
TEND_EXPORT void * tend_llama_init(
    const char * model_path,
    int32_t n_ctx,
    int32_t n_threads
);

// Generates a completion for a (system_prompt, user_prompt) turn using the model's GGUF chat template.
// If grammar_str is non-null/non-empty, constrains output using GBNF grammar.
// Clears KV cache at the start of the turn to guarantee stable RAM across calls.
// Returns UTF-8 byte length written to out_buf (>= 0), or negative error code.
TEND_EXPORT int32_t tend_llama_generate(
    void * handle,
    const char * system_prompt,
    const char * user_prompt,
    const char * grammar_str,
    int32_t max_tokens,
    float temperature,
    char * out_buf,
    int32_t out_buf_size,
    int32_t * out_tokens_generated
);

// Returns the embedded model description / metadata string length written into out_buf.
TEND_EXPORT int32_t tend_llama_model_desc(
    void * handle,
    char * out_buf,
    int32_t out_buf_size
);

// Frees llama_context and llama_model.
TEND_EXPORT void tend_llama_free(void * handle);

#ifdef __cplusplus
}
#endif

#endif // TEND_LLAMA_BRIDGE_H
