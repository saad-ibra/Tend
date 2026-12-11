#include "tend_whisper_bridge.h"
#include "whisper.h"

#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <mutex>
#include <string>
#include <vector>

namespace {

struct WhisperHolder {
    whisper_context * ctx = nullptr;
    std::mutex mtx;
};

uint16_t read_u16_le(const uint8_t * p) {
    return static_cast<uint16_t>(p[0]) | (static_cast<uint16_t>(p[1]) << 8);
}

uint32_t read_u32_le(const uint8_t * p) {
    return static_cast<uint32_t>(p[0]) |
           (static_cast<uint32_t>(p[1]) << 8) |
           (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

bool decode_wav_to_16khz_mono(const char * wav_path, std::vector<float> & out_pcm) {
    if (!wav_path) return false;
    std::ifstream file(wav_path, std::ios::binary | std::ios::ate);
    if (!file.is_open()) return false;

    const std::streamsize file_size = file.tellg();
    if (file_size < 44) return false;
    file.seekg(0, std::ios::beg);

    std::vector<uint8_t> raw(static_cast<size_t>(file_size));
    if (!file.read(reinterpret_cast<char *>(raw.data()), file_size)) return false;

    if (std::memcmp(raw.data(), "RIFF", 4) != 0 || std::memcmp(raw.data() + 8, "WAVE", 4) != 0) {
        return false;
    }

    uint16_t audio_format = 0;
    uint16_t num_channels = 0;
    uint32_t sample_rate = 0;
    uint16_t bits_per_sample = 0;
    const uint8_t * data_ptr = nullptr;
    uint32_t data_size = 0;

    size_t pos = 12;
    while (pos + 8 <= raw.size()) {
        const char * chunk_id = reinterpret_cast<const char *>(raw.data() + pos);
        const uint32_t chunk_size = read_u32_le(raw.data() + pos + 4);
        pos += 8;

        if (pos + chunk_size > raw.size()) {
            // Handle truncated data chunks gracefully
            if (std::memcmp(chunk_id, "data", 4) == 0) {
                data_ptr = raw.data() + pos;
                data_size = static_cast<uint32_t>(raw.size() - pos);
            }
            break;
        }

        if (std::memcmp(chunk_id, "fmt ", 4) == 0 && chunk_size >= 16) {
            audio_format = read_u16_le(raw.data() + pos);
            num_channels = read_u16_le(raw.data() + pos + 2);
            sample_rate = read_u32_le(raw.data() + pos + 4);
            bits_per_sample = read_u16_le(raw.data() + pos + 14);
        } else if (std::memcmp(chunk_id, "data", 4) == 0) {
            data_ptr = raw.data() + pos;
            data_size = chunk_size;
        }

        pos += chunk_size + (chunk_size & 1u);
    }

    if (!data_ptr || data_size == 0 || audio_format != 1 || bits_per_sample != 16 || num_channels == 0 || sample_rate == 0) {
        return false;
    }

    const size_t bytes_per_frame = static_cast<size_t>(num_channels) * 2;
    const size_t num_frames = data_size / bytes_per_frame;
    if (num_frames == 0) return false;

    std::vector<float> mono(num_frames, 0.0f);
    for (size_t i = 0; i < num_frames; ++i) {
        float acc = 0.0f;
        for (uint16_t ch = 0; ch < num_channels; ++ch) {
            const uint8_t * s = data_ptr + (i * bytes_per_frame) + (ch * 2);
            const int16_t val = static_cast<int16_t>(read_u16_le(s));
            acc += static_cast<float>(val) / 32768.0f;
        }
        mono[i] = acc / static_cast<float>(num_channels);
    }

    if (sample_rate == WHISPER_SAMPLE_RATE) {
        out_pcm = std::move(mono);
        return true;
    }

    // Linear resample to 16kHz
    const double ratio = static_cast<double>(WHISPER_SAMPLE_RATE) / static_cast<double>(sample_rate);
    const size_t target_len = static_cast<size_t>(static_cast<double>(num_frames) * ratio);
    out_pcm.resize(target_len);
    for (size_t i = 0; i < target_len; ++i) {
        const double src_idx = static_cast<double>(i) / ratio;
        const size_t idx0 = static_cast<size_t>(src_idx);
        const size_t idx1 = std::min(idx0 + 1, num_frames - 1);
        const float frac = static_cast<float>(src_idx - static_cast<double>(idx0));
        out_pcm[i] = mono[idx0] * (1.0f - frac) + mono[idx1] * frac;
    }
    return true;
}

std::string trim_copy(const std::string & s) {
    size_t start = 0;
    while (start < s.size() && std::isspace(static_cast<unsigned char>(s[start]))) {
        start++;
    }
    size_t end = s.size();
    while (end > start && std::isspace(static_cast<unsigned char>(s[end - 1]))) {
        end--;
    }
    return s.substr(start, end - start);
}

} // namespace

extern "C" {

TEND_EXPORT void * tend_whisper_init(const char * model_path) {
    if (!model_path) return nullptr;

    whisper_log_set([](enum ggml_log_level level, const char * text, void *) {
        if (level >= GGML_LOG_LEVEL_ERROR) {
            fprintf(stderr, "[tend_whisper] %s", text);
        }
    }, nullptr);

    whisper_context_params cparams = whisper_context_default_params();
    cparams.use_gpu = false;
    cparams.flash_attn = false;

    whisper_context * ctx = whisper_init_from_file_with_params(model_path, cparams);
    if (!ctx) {
        return nullptr;
    }

    auto * holder = new WhisperHolder();
    holder->ctx = ctx;
    return holder;
}

TEND_EXPORT int32_t tend_whisper_transcribe_pcm(
    void * handle,
    const float * samples,
    int32_t n_samples,
    int32_t n_threads,
    char * out_buf,
    int32_t out_buf_size
) {
    if (!handle || !samples || n_samples <= 0 || !out_buf || out_buf_size <= 0) {
        return -1;
    }

    auto * holder = static_cast<WhisperHolder *>(handle);
    std::lock_guard<std::mutex> lock(holder->mtx);

    if (!holder->ctx) return -2;

    whisper_full_params wparams = whisper_full_default_params(WHISPER_SAMPLING_GREEDY);
    wparams.n_threads        = n_threads > 0 ? n_threads : 4;
    wparams.language         = "en";
    wparams.translate        = false;
    wparams.no_context       = true;
    wparams.no_timestamps    = true;
    wparams.single_segment   = false;
    wparams.print_special    = false;
    wparams.print_progress   = false;
    wparams.print_realtime   = false;
    wparams.print_timestamps = false;
    wparams.suppress_blank   = true;
    wparams.suppress_nst     = true;

    // Trim leading/trailing sub-threshold silence beyond 240ms padding to reduce latency & hallucinations
    const float * speech_ptr = samples;
    int32_t speech_len = n_samples;
    if (n_samples > WHISPER_SAMPLE_RATE) {
        const int32_t win = 320; // 20ms @ 16kHz
        const int32_t pad = 3840; // 240ms padding
        int32_t first_active = -1;
        int32_t last_active = -1;
        for (int32_t off = 0; off + win <= n_samples; off += win) {
            double acc = 0.0;
            for (int32_t j = 0; j < win; ++j) {
                const float v = samples[off + j];
                acc += static_cast<double>(v) * static_cast<double>(v);
            }
            if (std::sqrt(acc / win) >= 0.005) {
                if (first_active < 0) first_active = off;
                last_active = off + win;
            }
        }
        if (first_active >= 0 && last_active > first_active) {
            const int32_t start = std::max<int32_t>(0, first_active - pad);
            const int32_t end = std::min<int32_t>(n_samples, last_active + pad);
            if (end - start >= WHISPER_SAMPLE_RATE / 4) {
                speech_ptr = samples + start;
                speech_len = end - start;
            }
        }
    }

    // Proportionally shrink encoder audio_ctx to avoid paying 30s compute on short utterances
    const double speech_sec = static_cast<double>(speech_len) / static_cast<double>(WHISPER_SAMPLE_RATE);
    const int32_t model_ctx = whisper_model_n_audio_ctx(holder->ctx);
    const int32_t max_ctx = model_ctx > 0 ? model_ctx : 1500;
    int32_t scaled_ctx = static_cast<int32_t>(std::ceil((speech_sec / 30.0) * static_cast<double>(max_ctx))) + 96;
    scaled_ctx = std::clamp(scaled_ctx, std::min<int32_t>(256, max_ctx), max_ctx);
    if (scaled_ctx & 1) scaled_ctx = std::min<int32_t>(max_ctx, scaled_ctx + 1);
    wparams.audio_ctx = scaled_ctx;

    if (whisper_full(holder->ctx, wparams, speech_ptr, speech_len) != 0) {
        return -3;
    }

    std::string combined;
    const int n_segments = whisper_full_n_segments(holder->ctx);
    for (int i = 0; i < n_segments; ++i) {
        const char * seg = whisper_full_get_segment_text(holder->ctx, i);
        if (seg) {
            combined += seg;
        }
    }

    const std::string clean = trim_copy(combined);
    const int32_t to_copy = std::min<int32_t>(static_cast<int32_t>(clean.size()), out_buf_size - 1);
    if (to_copy > 0) {
        std::memcpy(out_buf, clean.data(), static_cast<size_t>(to_copy));
    }
    out_buf[to_copy] = '\0';
    return to_copy;
}

TEND_EXPORT int32_t tend_whisper_transcribe_wav(
    void * handle,
    const char * wav_path,
    int32_t n_threads,
    char * out_buf,
    int32_t out_buf_size
) {
    if (!handle || !wav_path || !out_buf || out_buf_size <= 0) {
        return -1;
    }

    std::vector<float> pcm;
    if (!decode_wav_to_16khz_mono(wav_path, pcm) || pcm.empty()) {
        return -4;
    }

    return tend_whisper_transcribe_pcm(
        handle,
        pcm.data(),
        static_cast<int32_t>(pcm.size()),
        n_threads,
        out_buf,
        out_buf_size
    );
}

TEND_EXPORT void tend_whisper_free(void * handle) {
    if (!handle) return;
    auto * holder = static_cast<WhisperHolder *>(handle);
    {
        std::lock_guard<std::mutex> lock(holder->mtx);
        if (holder->ctx) {
            whisper_free(holder->ctx);
            holder->ctx = nullptr;
        }
    }
    delete holder;
}

}
