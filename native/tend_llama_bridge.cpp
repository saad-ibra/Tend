#include "tend_llama_bridge.h"
#include "llama.h"

#include <algorithm>
#include <clocale>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <vector>

namespace {

struct LlamaHolder {
    llama_model * model = nullptr;
    llama_context * ctx = nullptr;
    int32_t n_ctx = 1024;
    int32_t n_batch = 256;
    std::mutex mtx;
};

void batch_set_tokens(llama_batch_ext * batch, const llama_token * tokens, int32_t n_tokens, llama_pos pos_0) {
    llama_batch_ext_clear(batch);
    for (int32_t i = 0; i < n_tokens; ++i) {
        const int32_t idx = llama_batch_ext_add_token(batch, 0, tokens[i]);
        const llama_pos pos = pos_0 + i;
        llama_batch_ext_set_pos(batch, idx, &pos);
    }
    llama_batch_ext_set_output_logits(batch, n_tokens - 1, true);
}

std::string strip_thinking_blocks(const std::string & input) {
    const std::string close_tag = "</think>";
    const size_t close_pos = input.rfind(close_tag);
    if (close_pos != std::string::npos) {
        size_t start = close_pos + close_tag.size();
        while (start < input.size() && (input[start] == '\n' || input[start] == '\r' || input[start] == ' ')) {
            start++;
        }
        return input.substr(start);
    }
    return input;
}

} // namespace

extern "C" {

TEND_EXPORT void * tend_llama_init(
    const char * model_path,
    int32_t n_ctx,
    int32_t n_threads
) {
    if (!model_path) return nullptr;
    std::setlocale(LC_NUMERIC, "C");

    llama_log_set([](enum ggml_log_level level, const char * text, void *) {
        if (level == GGML_LOG_LEVEL_ERROR) {
            fprintf(stderr, "[tend_llama] %s", text);
        }
    }, nullptr);

    llama_backend_init();

    llama_model_params mparams = llama_model_default_params();
    mparams.n_gpu_layers = 0; // Pure CPU arm64-v8a / safe mid-range execution
    mparams.load_mode = LLAMA_LOAD_MODE_MMAP;
    mparams.use_extra_bufts = false; // Prevent duplicating weight buffers in RAM on top of mmap

    llama_model * model = llama_model_load_from_file(model_path, mparams);
    if (!model) {
        return nullptr;
    }

    const int32_t effective_ctx = n_ctx > 128 ? n_ctx : 1024;
    const int32_t effective_batch = std::min<int32_t>(effective_ctx, 256);
    const int32_t effective_threads = n_threads > 0 ? n_threads : 4;

    llama_context_params cparams = llama_context_default_params();
    cparams.n_ctx = static_cast<uint32_t>(effective_ctx);
    cparams.n_batch = static_cast<uint32_t>(effective_batch);
    cparams.n_threads = effective_threads;
    cparams.n_threads_batch = effective_threads;
    cparams.no_perf = true;

    llama_context * ctx = llama_init_from_model(model, cparams);
    if (!ctx) {
        llama_model_free(model);
        return nullptr;
    }

    auto * holder = new LlamaHolder();
    holder->model = model;
    holder->ctx = ctx;
    holder->n_ctx = effective_ctx;
    holder->n_batch = effective_batch;
    return holder;
}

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
) {
    if (!handle || !user_prompt || !out_buf || out_buf_size <= 0) {
        return -1;
    }

    auto * holder = static_cast<LlamaHolder *>(handle);
    std::lock_guard<std::mutex> lock(holder->mtx);

    if (!holder->model || !holder->ctx) return -2;

    if (out_tokens_generated) {
        *out_tokens_generated = 0;
    }

    // Reset KV cache per turn to keep RAM footprint bounded and stable
    llama_memory_clear(llama_get_memory(holder->ctx), true);

    std::vector<llama_chat_message> messages;
    if (system_prompt && std::strlen(system_prompt) > 0) {
        messages.push_back({"system", system_prompt});
    }
    messages.push_back({"user", user_prompt});

    const char * tmpl = llama_model_chat_template(holder->model, nullptr);
    std::string formatted_prompt;

    if (tmpl && std::strlen(tmpl) > 0) {
        std::vector<char> formatted(static_cast<size_t>(holder->n_ctx * 4));
        int32_t len = llama_chat_apply_template(
            tmpl,
            messages.data(),
            messages.size(),
            true,
            formatted.data(),
            static_cast<int32_t>(formatted.size())
        );
        if (len > static_cast<int32_t>(formatted.size())) {
            formatted.resize(static_cast<size_t>(len));
            len = llama_chat_apply_template(
                tmpl,
                messages.data(),
                messages.size(),
                true,
                formatted.data(),
                static_cast<int32_t>(formatted.size())
            );
        }
        if (len > 0) {
            formatted_prompt.assign(formatted.data(), static_cast<size_t>(len));
        }
    }

    if (formatted_prompt.empty()) {
        // ChatML fallback template
        if (system_prompt && std::strlen(system_prompt) > 0) {
            formatted_prompt += "<|im_start|>system\n" + std::string(system_prompt) + "<|im_end|>\n";
        }
        formatted_prompt += "<|im_start|>user\n" + std::string(user_prompt) + "<|im_end|>\n<|im_start|>assistant\n";
    }

    const llama_vocab * vocab = llama_model_get_vocab(holder->model);

    const int n_prompt = -llama_tokenize(
        vocab,
        formatted_prompt.c_str(),
        static_cast<int32_t>(formatted_prompt.size()),
        nullptr,
        0,
        true,
        true
    );
    if (n_prompt <= 0) {
        return -3;
    }

    std::vector<llama_token> prompt_tokens(static_cast<size_t>(n_prompt));
    if (llama_tokenize(
            vocab,
            formatted_prompt.c_str(),
            static_cast<int32_t>(formatted_prompt.size()),
            prompt_tokens.data(),
            static_cast<int32_t>(prompt_tokens.size()),
            true,
            true) < 0) {
        return -4;
    }

    const int32_t max_prompt_tokens = std::max<int32_t>(64, holder->n_ctx - 128);
    if (static_cast<int32_t>(prompt_tokens.size()) > max_prompt_tokens) {
        prompt_tokens.resize(static_cast<size_t>(max_prompt_tokens));
    }

    llama_sampler_chain_params sparams = llama_sampler_chain_default_params();
    sparams.no_perf = true;
    llama_sampler * smpl = llama_sampler_chain_init(sparams);

    if (grammar_str && std::strlen(grammar_str) > 0) {
        llama_sampler * g_smpl = llama_sampler_init_grammar(vocab, grammar_str, "root");
        if (g_smpl) {
            llama_sampler_chain_add(smpl, g_smpl);
        }
    }

    if (temperature <= 0.01f) {
        llama_sampler_chain_add(smpl, llama_sampler_init_greedy());
    } else {
        llama_sampler_chain_add(
            smpl,
            llama_sampler_init_penalties(llama_vocab_n_tokens(vocab), 64, 1.1f, 0.0f, 0.0f)
        );
        llama_sampler_chain_add(smpl, llama_sampler_init_min_p(0.05f, 1));
        llama_sampler_chain_add(smpl, llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(smpl, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    }

    llama_batch_ext * batch = llama_batch_ext_init(holder->ctx);

    // Process prompt in n_batch chunks
    int32_t pos = 0;
    while (pos < static_cast<int32_t>(prompt_tokens.size())) {
        const int32_t chunk = std::min<int32_t>(
            holder->n_batch,
            static_cast<int32_t>(prompt_tokens.size()) - pos
        );
        batch_set_tokens(batch, prompt_tokens.data() + pos, chunk, pos);
        if (llama_process(holder->ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0) {
            llama_batch_ext_free(batch);
            llama_sampler_free(smpl);
            return -5;
        }
        pos += chunk;
    }

    const int32_t effective_max = max_tokens > 0 ? max_tokens : 256;
    std::string response;
    int32_t generated = 0;

    while (generated < effective_max && pos < holder->n_ctx - 1) {
        const llama_token next_id = llama_sampler_sample(smpl, holder->ctx, -1);
        if (llama_vocab_is_eog(vocab, next_id)) {
            break;
        }

        char piece_buf[256];
        const int n = llama_token_to_piece(vocab, next_id, piece_buf, sizeof(piece_buf), 0, true);
        if (n > 0) {
            response.append(piece_buf, static_cast<size_t>(n));
        }

        generated++;
        batch_set_tokens(batch, &next_id, 1, pos);
        pos++;

        if (llama_process(holder->ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0) {
            break;
        }
    }

    llama_batch_ext_free(batch);
    llama_sampler_free(smpl);

    if (out_tokens_generated) {
        *out_tokens_generated = generated;
    }

    const std::string clean = strip_thinking_blocks(response);
    const int32_t to_copy = std::min<int32_t>(static_cast<int32_t>(clean.size()), out_buf_size - 1);
    if (to_copy > 0) {
        std::memcpy(out_buf, clean.data(), static_cast<size_t>(to_copy));
    }
    out_buf[to_copy] = '\0';
    return to_copy;
}

TEND_EXPORT int32_t tend_llama_model_desc(
    void * handle,
    char * out_buf,
    int32_t out_buf_size
) {
    if (!handle || !out_buf || out_buf_size <= 0) return -1;
    auto * holder = static_cast<LlamaHolder *>(handle);
    if (!holder->model) return -2;
    return llama_model_desc(holder->model, out_buf, static_cast<size_t>(out_buf_size));
}

TEND_EXPORT void tend_llama_free(void * handle) {
    if (!handle) return;
    auto * holder = static_cast<LlamaHolder *>(handle);
    {
        std::lock_guard<std::mutex> lock(holder->mtx);
        if (holder->ctx) {
            llama_free(holder->ctx);
            holder->ctx = nullptr;
        }
        if (holder->model) {
            llama_model_free(holder->model);
            holder->model = nullptr;
        }
    }
    delete holder;
}

}
