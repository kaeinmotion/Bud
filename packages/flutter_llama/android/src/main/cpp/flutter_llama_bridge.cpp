/*
 * Flutter Llama - JNI Bridge for Android
 *
 * Full iOS parity: correct sampler chain, true one-token streaming,
 * mirostat v2, dynatemp, min_p, rolling stop buffer, sliding window KV
 * eviction via llama_memory API, KV prefix reuse, adaptive context fallback,
 * flash attention, KV cache quantization, mlock/mmap/n_ubatch, g_kv_valid
 * state tracking, EMA token/sec, Android /proc/meminfo memory pressure check.
 */

#include <jni.h>
#include <string>
#include <vector>
#include <mutex>
#include <cstdio>
#include <cstring>
#include <ctime>
#include <android/log.h>

#define LOG_TAG "FlutterLlamaBridge"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO,  LOG_TAG, __VA_ARGS__)
#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, LOG_TAG, __VA_ARGS__)
#define LOGW(...) __android_log_print(ANDROID_LOG_WARN,  LOG_TAG, __VA_ARGS__)

#include "llama.h"

// ---------------------------------------------------------------------------
// Stop strings (same set as iOS bridge)
// ---------------------------------------------------------------------------
static const std::vector<std::string> kStopStrings = {
    "<|im_end|>", "<|endoftext|>", "<|eot_id|>", "</s>",
    "<|eom_id|>", "<end_of_turn>",
};

// ---------------------------------------------------------------------------
// Memory thresholds (Android OOM killer is more aggressive than iOS jetsam)
// ---------------------------------------------------------------------------
static constexpr size_t kMemAbort = 60ULL  * 1024 * 1024;  // 60 MB
static constexpr size_t kMemWarn  = 120ULL * 1024 * 1024;  // 120 MB

// ---------------------------------------------------------------------------
// Global state
// ---------------------------------------------------------------------------
static llama_model*       g_model   = nullptr;
static llama_context*     g_context = nullptr;
static const llama_vocab* g_vocab   = nullptr;
static llama_sampler*     g_sampler = nullptr;
static std::mutex         g_mutex;

// Stop / generation control
static bool    g_should_stop       = false;
static bool    g_generation_active = false;
static int32_t g_tokens_remaining  = 0;
static int32_t g_n_keep            = 0;   // prompt token count — never evict these
static int32_t g_last_stop_reason  = 0;   // 0=normal, 1=memory, 2=decode, 3=cancel

// KV prefix reuse: store last full turn's tokens so the unchanged system-prompt
// prefix can be skipped on the next call (saves re-decoding ~100-300 tokens).
static std::vector<llama_token> g_prev_full_tokens;
// g_kv_valid: false after stop/error/eviction — forces full prompt re-decode.
static bool g_kv_valid = false;

// Rolling stop-string detection buffer (64-char tail)
static std::string      g_stop_buf;
static constexpr size_t kStopBufMax = 64;

// Token/sec via CLOCK_MONOTONIC + EMA(α=0.2)
static double  g_last_token_ns  = 0.0;
static double  g_tokens_per_sec = 0.0;

// Memory check ticker (check every 8 tokens to amortise syscall cost)
static int32_t s_mem_ticker = 0;

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

static size_t android_available_bytes() {
    FILE* f = fopen("/proc/meminfo", "r");
    if (!f) return SIZE_MAX;
    char line[256];
    size_t avail = SIZE_MAX;
    while (fgets(line, sizeof(line), f)) {
        if (strncmp(line, "MemAvailable:", 13) == 0) {
            unsigned long kb = 0;
            sscanf(line + 13, "%lu", &kb);
            avail = (size_t)kb * 1024;
            break;
        }
    }
    fclose(f);
    return avail;
}

static double now_ns() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (double)ts.tv_sec * 1e9 + (double)ts.tv_nsec;
}

// Append piece to rolling stop buffer; return true if a stop string matched.
static bool check_stop_strings(const std::string& piece) {
    g_stop_buf += piece;
    if (g_stop_buf.size() > kStopBufMax) {
        g_stop_buf.erase(0, g_stop_buf.size() - kStopBufMax);
    }
    for (const auto& s : kStopStrings) {
        if (g_stop_buf.find(s) != std::string::npos) return true;
    }
    return false;
}

static int32_t safe_prompt_token_budget(int32_t max_tokens) {
    if (!g_context) return 0;
    const int32_t n_ctx = (int32_t)llama_n_ctx(g_context);
    const int32_t response_reserve = std::min(std::max(max_tokens, 16), n_ctx / 3);
    return std::max((int32_t)32, n_ctx - response_reserve - 8);
}

static void trim_prompt_tokens_to_fit(std::vector<llama_token>& tokens, int32_t max_tokens) {
    const int32_t budget = safe_prompt_token_budget(max_tokens);
    if (budget > 0 && (int32_t)tokens.size() > budget) {
        const size_t drop = tokens.size() - (size_t)budget;
        tokens.erase(tokens.begin(), tokens.begin() + (long)drop);
        g_kv_valid = false;
        LOGW("Prompt tokens exceeded context budget; dropped oldest %zu tokens", drop);
    }
}

// Build sampler chain from generation parameters.
// Caller must have freed the previous g_sampler before calling.
static llama_sampler* build_sampler(
    float temperature,
    float top_p,
    int   top_k,
    float repeat_penalty,
    float min_p,
    bool  use_mirostat,
    float mirostat_tau,
    float mirostat_eta,
    bool  use_dynatemp,
    float dynatemp_range
) {
    auto sparams = llama_sampler_chain_default_params();
    sparams.no_perf = false;
    llama_sampler* chain = llama_sampler_chain_init(sparams);

    if (temperature < 0.05f) {
        llama_sampler_chain_add(chain, llama_sampler_init_greedy());
    } else if (use_mirostat) {
        // Mirostat v2: surprise-based sampler — stable long-form output.
        // Order: penalties → temp → mirostat_v2 (replaces top_k/top_p/dist).
        llama_sampler_chain_add(chain,
            llama_sampler_init_penalties(64, repeat_penalty, 0.0f, 0.0f));
        llama_sampler_chain_add(chain, llama_sampler_init_temp(temperature));
        llama_sampler_chain_add(chain,
            llama_sampler_init_mirostat_v2(LLAMA_DEFAULT_SEED, mirostat_tau, mirostat_eta));
    } else {
        // Standard path: penalties → temp/dynatemp → top_k → min_p → top_p → dist.
        llama_sampler_chain_add(chain,
            llama_sampler_init_penalties(64, repeat_penalty, 0.0f, 0.0f));
        if (use_dynatemp) {
            // Entropy-based dynamic temperature: ±dynatemp_range around base temp.
            llama_sampler_chain_add(chain,
                llama_sampler_init_temp_ext(temperature, dynatemp_range, 1.0f));
        } else {
            llama_sampler_chain_add(chain, llama_sampler_init_temp(temperature));
        }
        llama_sampler_chain_add(chain, llama_sampler_init_top_k(top_k));
        llama_sampler_chain_add(chain, llama_sampler_init_min_p(min_p, 1));
        llama_sampler_chain_add(chain, llama_sampler_init_top_p(top_p, 1));
        llama_sampler_chain_add(chain, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));
    }

    return chain;
}

// Sliding window KV eviction via llama_memory API (matches iOS).
// When pos_max > 80% of ctx, evict the oldest 25% non-prompt tokens.
// Marks g_kv_valid = false because token positions shift after eviction.
static void maybe_evict_kv(llama_pos pos_max) {
    if (!g_context) return;
    int32_t n_ctx = (int32_t)llama_n_ctx(g_context);
    if (pos_max > (llama_pos)(n_ctx * 0.80f)) {
        int32_t n_discard = n_ctx / 4;
        if (n_discard > 0 && g_n_keep + n_discard < (int32_t)pos_max) {
            llama_memory_t mem = llama_get_memory(g_context);
            llama_memory_seq_rm(mem, 0, g_n_keep, g_n_keep + n_discard);
            llama_memory_seq_add(mem, 0, g_n_keep + n_discard, -1, -n_discard);
            g_kv_valid = false;
            LOGW("KV eviction: removed %d tokens after prompt (pos_max=%d ctx=%d)",
                 n_discard, (int)pos_max, n_ctx);
        }
    }
}

// ---------------------------------------------------------------------------
extern "C" {
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// nativeInitModel — full iOS parity params
// ---------------------------------------------------------------------------
JNIEXPORT jboolean JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeInitModel(
    JNIEnv* env, jobject /*thiz*/,
    jstring  model_path,
    jint     n_threads,
    jint     n_gpu_layers,
    jint     context_size,
    jint     batch_size,
    jint     physical_batch_size,
    jboolean use_gpu,
    jboolean verbose,
    jboolean flash_attn,
    jint     key_cache_type,   // ggml_type enum value
    jint     value_cache_type, // ggml_type enum value
    jboolean use_mlock,
    jboolean use_mmap
) {
    std::lock_guard<std::mutex> lock(g_mutex);

    const char* path = env->GetStringUTFChars(model_path, nullptr);
    LOGI("InitModel: %s", path);
    LOGI("  threads=%d gpu_layers=%d ctx=%d batch=%d ubatch=%d",
         n_threads, n_gpu_layers, context_size, batch_size, physical_batch_size);
    LOGI("  flash=%d type_k=%d type_v=%d mlock=%d mmap=%d use_gpu=%d",
         (int)flash_attn, key_cache_type, value_cache_type,
         (int)use_mlock, (int)use_mmap, (int)use_gpu);

    // Free existing resources
    if (g_sampler)  { llama_sampler_free(g_sampler);  g_sampler  = nullptr; }
    if (g_context)  { llama_free(g_context);           g_context  = nullptr; }
    if (g_model)    { llama_free_model(g_model);       g_model    = nullptr; }
    g_prev_full_tokens.clear();
    g_kv_valid = false;

    ggml_backend_load_all();

    llama_model_params model_params = llama_model_default_params();
    model_params.n_gpu_layers = use_gpu ? n_gpu_layers : 0;
    model_params.use_mlock    = (bool)use_mlock;
    model_params.use_mmap     = (bool)use_mmap;

    g_model = llama_model_load_from_file(path, model_params);
    env->ReleaseStringUTFChars(model_path, path);

    if (!g_model) {
        LOGE("Failed to load model");
        return JNI_FALSE;
    }

    g_vocab = llama_model_get_vocab(g_model);

    llama_context_params ctx_params = llama_context_default_params();
    ctx_params.n_ctx           = (uint32_t)context_size;
    ctx_params.n_batch         = (uint32_t)batch_size;
    ctx_params.n_ubatch        = physical_batch_size > 0
                                    ? (uint32_t)physical_batch_size
                                    : (uint32_t)batch_size;
    ctx_params.n_threads       = (int32_t)n_threads;
    ctx_params.n_threads_batch = (int32_t)n_threads;
    ctx_params.flash_attn_type = (bool)flash_attn
                                    ? LLAMA_FLASH_ATTN_TYPE_ENABLED
                                    : LLAMA_FLASH_ATTN_TYPE_DISABLED;
    ctx_params.type_k          = (enum ggml_type)key_cache_type;
    ctx_params.type_v          = (enum ggml_type)value_cache_type;

    // Adaptive fallback: if KV allocation fails, halve n_ctx up to 3 times.
    // A 2 048-token context uses ~4x less KV memory than 8 192.
    for (int attempt = 0; attempt < 3 && !g_context; attempt++) {
        g_context = llama_init_from_model(g_model, ctx_params);
        if (!g_context && attempt < 2) {
            ctx_params.n_ctx /= 2;
            if (ctx_params.n_ctx < 512) break;
            LOGW("Context alloc failed; retrying with n_ctx=%u", ctx_params.n_ctx);
        }
    }

    if (!g_context) {
        LOGE("Failed to create context after adaptive fallback");
        llama_free_model(g_model);
        g_model = nullptr;
        return JNI_FALSE;
    }

    // Default sampler — rebuilt per-generation with actual params
    auto sparams = llama_sampler_chain_default_params();
    g_sampler = llama_sampler_chain_init(sparams);
    llama_sampler_chain_add(g_sampler, llama_sampler_init_temp(0.8f));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_dist(LLAMA_DEFAULT_SEED));

    LOGI("Model loaded — n_ctx=%u", llama_n_ctx(g_context));
    return JNI_TRUE;
}

// ---------------------------------------------------------------------------
// nativeGenerate (blocking, full response)
// ---------------------------------------------------------------------------
JNIEXPORT jobject JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGenerate(
    JNIEnv* env, jobject /*thiz*/,
    jstring  prompt,
    jfloat   temperature,
    jfloat   top_p,
    jint     top_k,
    jint     max_tokens,
    jfloat   repeat_penalty,
    jfloat   min_p,
    jboolean use_mirostat,
    jfloat   mirostat_tau,
    jfloat   mirostat_eta,
    jboolean use_dynatemp,
    jfloat   dynatemp_range
) {
    std::lock_guard<std::mutex> lock(g_mutex);

    if (!g_model || !g_context || !g_vocab) {
        LOGE("Model not loaded");
        return nullptr;
    }

    const char* prompt_str = env->GetStringUTFChars(prompt, nullptr);
    std::string prompt_text(prompt_str);
    env->ReleaseStringUTFChars(prompt, prompt_str);

    LOGI("Generate (blocking): prompt_len=%zu", prompt_text.size());

    {
        size_t avail = android_available_bytes();
        if (avail < kMemWarn && g_context) {
            LOGW("Low memory before blocking decode (%.1f MB); clearing KV",
                 (double)avail / (1024 * 1024));
            llama_memory_clear(llama_get_memory(g_context), true);
            g_prev_full_tokens.clear();
            g_kv_valid = false;
            avail = android_available_bytes();
        }
        if (avail < kMemAbort) {
            LOGE("Memory critical before blocking decode (%.1f MB); aborting",
                 (double)avail / (1024 * 1024));
            return nullptr;
        }
    }

    const int n_prompt = -llama_tokenize(
        g_vocab, prompt_text.c_str(), (int32_t)prompt_text.size(),
        nullptr, 0, true, true);
    std::vector<llama_token> prompt_tokens(n_prompt);
    if (llama_tokenize(g_vocab, prompt_text.c_str(), (int32_t)prompt_text.size(),
                       prompt_tokens.data(), (int32_t)prompt_tokens.size(),
                       true, true) < 0) {
        LOGE("Tokenize failed");
        return nullptr;
    }
    trim_prompt_tokens_to_fit(prompt_tokens, max_tokens);

    llama_batch batch = llama_batch_get_one(prompt_tokens.data(), (int32_t)prompt_tokens.size());
    if (llama_decode(g_context, batch) != 0) {
        LOGE("Prompt decode failed");
        g_kv_valid = false;
        return nullptr;
    }

    if (g_sampler) llama_sampler_free(g_sampler);
    g_sampler = build_sampler(temperature, top_p, top_k, repeat_penalty,
                              min_p, (bool)use_mirostat, mirostat_tau, mirostat_eta,
                              (bool)use_dynatemp, dynatemp_range);

    g_should_stop = false;
    g_stop_buf.clear();
    g_n_keep = (int32_t)prompt_tokens.size();

    std::string result;
    int n_generated = 0;
    llama_pos pos_max = (llama_pos)prompt_tokens.size();

    for (int i = 0; i < max_tokens && !g_should_stop; i++) {
        llama_token new_token = llama_sampler_sample(g_sampler, g_context, -1);
        llama_sampler_accept(g_sampler, new_token);

        if (llama_vocab_is_eog(g_vocab, new_token)) break;

        char piece[256] = {0};
        int n = llama_token_to_piece(g_vocab, new_token, piece, sizeof(piece) - 1, 0, true);
        if (n > 0) {
            piece[n] = '\0';
            result.append(piece);
            if (check_stop_strings(std::string(piece, n))) break;
        }

        pos_max++;
        maybe_evict_kv(pos_max);

        batch = llama_batch_get_one(&new_token, 1);
        if (llama_decode(g_context, batch) != 0) {
            LOGE("Decode failed at token %d", i);
            g_kv_valid = false;
            break;
        }
        n_generated++;
    }

    LOGI("Generated %d tokens", n_generated);

    jclass result_class = env->FindClass(
        "net/nativemind/flutter_llama/FlutterLlamaPlugin$GenerationResult");
    if (!result_class) { LOGE("GenerationResult class not found"); return nullptr; }

    jmethodID ctor = env->GetMethodID(result_class, "<init>", "(Ljava/lang/String;I)V");
    if (!ctor) { LOGE("GenerationResult ctor not found"); return nullptr; }

    jstring j_result = env->NewStringUTF(result.c_str());
    return env->NewObject(result_class, ctor, j_result, n_generated);
}

// ---------------------------------------------------------------------------
// nativeGenerateStreamInit — KV prefix reuse + prompt decode only
// ---------------------------------------------------------------------------
JNIEXPORT jboolean JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGenerateStreamInit(
    JNIEnv* env, jobject /*thiz*/,
    jstring  prompt,
    jfloat   temperature,
    jfloat   top_p,
    jint     top_k,
    jint     max_tokens,
    jfloat   repeat_penalty,
    jfloat   min_p,
    jboolean use_mirostat,
    jfloat   mirostat_tau,
    jfloat   mirostat_eta,
    jboolean use_dynatemp,
    jfloat   dynatemp_range
) {
    std::lock_guard<std::mutex> lock(g_mutex);

    LOGI("StreamInit");

    if (!g_model || !g_context || !g_vocab) {
        LOGE("Model not loaded");
        return JNI_FALSE;
    }

    g_should_stop       = false;
    g_generation_active = false;
    g_tokens_remaining  = 0;
    g_n_keep            = 0;
    g_last_stop_reason  = 0;
    g_stop_buf.clear();
    g_last_token_ns     = 0.0;
    g_tokens_per_sec    = 0.0;
    s_mem_ticker        = 0;

    const char* prompt_str = env->GetStringUTFChars(prompt, nullptr);
    std::string prompt_text(prompt_str);
    env->ReleaseStringUTFChars(prompt, prompt_str);

    {
        size_t avail = android_available_bytes();
        if (avail < kMemWarn && g_context) {
            LOGW("Low memory before prompt decode (%.1f MB); clearing KV",
                 (double)avail / (1024 * 1024));
            llama_memory_clear(llama_get_memory(g_context), true);
            g_prev_full_tokens.clear();
            g_kv_valid = false;
            avail = android_available_bytes();
        }
        if (avail < kMemAbort) {
            LOGE("Memory critical before prompt decode (%.1f MB); aborting",
                 (double)avail / (1024 * 1024));
            g_last_stop_reason = 1;
            return JNI_FALSE;
        }
    }

    // Tokenize
    const int n = -llama_tokenize(
        g_vocab, prompt_text.c_str(), (int32_t)prompt_text.size(),
        nullptr, 0, true, true);
    std::vector<llama_token> prompt_tokens(n);
    if (llama_tokenize(g_vocab, prompt_text.c_str(), (int32_t)prompt_text.size(),
                       prompt_tokens.data(), (int32_t)prompt_tokens.size(),
                       true, true) < 0) {
        LOGE("Tokenize failed");
        g_kv_valid = false;
        g_last_stop_reason = 2;
        return JNI_FALSE;
    }
    trim_prompt_tokens_to_fit(prompt_tokens, max_tokens);

    // KV prefix reuse: find how many leading tokens match the previous full turn.
    // Skip re-decoding the matching prefix — the KV cache already has those states.
    int32_t reuse_len = 0;
    if (g_kv_valid && !g_prev_full_tokens.empty()) {
        int32_t check_len = (int32_t)std::min(
            g_prev_full_tokens.size(), prompt_tokens.size());
        while (reuse_len < check_len &&
               g_prev_full_tokens[reuse_len] == prompt_tokens[reuse_len]) {
            reuse_len++;
        }
        // Trim KV to reuse_len so only the new suffix needs decoding.
        if (reuse_len > 0) {
            llama_memory_seq_rm(llama_get_memory(g_context), 0, reuse_len, -1);
            LOGI("KV prefix reuse: reused %d tokens, decoding %d new",
                 reuse_len, (int)prompt_tokens.size() - reuse_len);
        }
    }

    // Decode only the new suffix (or the full prompt if no reuse)
    if (g_should_stop) {
        g_kv_valid = false;
        g_last_stop_reason = 3;
        return JNI_FALSE;
    }

    int32_t decode_start = reuse_len;
    int32_t decode_count = (int32_t)prompt_tokens.size() - decode_start;
    if (decode_count > 0) {
        llama_batch batch = llama_batch_get_one(
            prompt_tokens.data() + decode_start, decode_count);
        if (llama_decode(g_context, batch) != 0) {
            LOGE("Prompt decode failed (suffix decode_count=%d)", decode_count);
            g_kv_valid = false;
            g_last_stop_reason = 2;
            return JNI_FALSE;
        }
    }

    // Build sampler
    if (g_sampler) llama_sampler_free(g_sampler);
    g_sampler = build_sampler(temperature, top_p, top_k, repeat_penalty,
                              min_p, (bool)use_mirostat, mirostat_tau, mirostat_eta,
                              (bool)use_dynatemp, dynatemp_range);

    g_n_keep           = (int32_t)prompt_tokens.size();
    g_tokens_remaining = max_tokens;
    g_generation_active = true;
    // Store tokens for next-turn prefix reuse
    g_prev_full_tokens = prompt_tokens;

    LOGI("StreamInit OK — prompt=%d tokens (reused=%d), max=%d",
         g_n_keep, reuse_len, max_tokens);
    return JNI_TRUE;
}

// ---------------------------------------------------------------------------
// nativeGenerateStreamNext — one token per call
// ---------------------------------------------------------------------------
JNIEXPORT jstring JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGenerateStreamNext(
    JNIEnv* env, jobject /*thiz*/
) {
    std::lock_guard<std::mutex> lock(g_mutex);

    if (!g_generation_active || g_should_stop || g_tokens_remaining <= 0) {
        if (g_should_stop) g_last_stop_reason = 3;
        g_generation_active = false;
        return nullptr;
    }

    // Memory pressure check every 8 tokens
    if (++s_mem_ticker >= 8) {
        s_mem_ticker = 0;
        size_t avail = android_available_bytes();
        if (avail < kMemAbort) {
            LOGE("Memory critical (%.1f MB) — aborting", (double)avail / (1024*1024));
            g_generation_active = false;
            g_kv_valid = false;
            g_last_stop_reason = 1;
            return nullptr;
        }
        if (avail < kMemWarn) {
            // Emergency KV clear — frees ~50% of KV without unloading weights.
            LOGW("Memory low (%.1f MB) — clearing KV cache", (double)avail / (1024*1024));
            llama_memory_clear(llama_get_memory(g_context), true);
            g_kv_valid = false;
            g_generation_active = false;
            g_last_stop_reason = 1;
            return nullptr;
        }
    }

    // Sliding window KV eviction
    {
        llama_memory_t mem = llama_get_memory(g_context);
        llama_pos pos_max  = llama_memory_seq_pos_max(mem, 0);
        maybe_evict_kv(pos_max);
    }

    // Sample one token
    llama_token new_token = llama_sampler_sample(g_sampler, g_context, -1);
    llama_sampler_accept(g_sampler, new_token);

    // EOS check
    if (llama_vocab_is_eog(g_vocab, new_token)) {
        g_generation_active = false;
        g_kv_valid = true;
        return nullptr;
    }

    // Convert to string piece
    char piece[256] = {0};
    int nc = llama_token_to_piece(g_vocab, new_token, piece, sizeof(piece) - 1, 0, true);
    if (nc <= 0) {
        // Control token — advance without emitting
        llama_batch next_batch = llama_batch_get_one(&new_token, 1);
        llama_decode(g_context, next_batch);
        g_tokens_remaining--;
        return env->NewStringUTF("");
    }
    piece[nc] = '\0';
    std::string piece_str(piece, nc);

    // EMA token/sec
    double now = now_ns();
    if (g_last_token_ns > 0.0) {
        double delta_s = (now - g_last_token_ns) / 1e9;
        if (delta_s > 0.0) {
            double instant = 1.0 / delta_s;
            g_tokens_per_sec = (g_tokens_per_sec == 0.0)
                ? instant
                : 0.8 * g_tokens_per_sec + 0.2 * instant;
        }
    }
    g_last_token_ns = now;

    // Rolling stop-string detection
    if (check_stop_strings(piece_str)) {
        g_generation_active = false;
        g_kv_valid = true;
        return nullptr;
    }

    // Decode token to prepare next step
    llama_batch next_batch = llama_batch_get_one(&new_token, 1);
    if (llama_decode(g_context, next_batch) != 0) {
        LOGE("Decode failed in StreamNext");
        g_generation_active = false;
        g_kv_valid = false;
        g_last_stop_reason = 2;
        return nullptr;
    }

    g_tokens_remaining--;
    if (g_tokens_remaining <= 0) {
        g_generation_active = false;
        g_kv_valid = true;
    }

    return env->NewStringUTF(piece_str.c_str());
}

JNIEXPORT jint JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGetLastStopReason(
    JNIEnv* /*env*/, jobject /*thiz*/
) {
    return (jint)g_last_stop_reason;
}

// ---------------------------------------------------------------------------
// nativeGenerateStreamEnd
// ---------------------------------------------------------------------------
JNIEXPORT void JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGenerateStreamEnd(
    JNIEnv* /*env*/, jobject /*thiz*/
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    LOGI("StreamEnd");
    g_generation_active = false;
    g_stop_buf.clear();
}

// ---------------------------------------------------------------------------
// nativeGetTokensPerSec
// ---------------------------------------------------------------------------
JNIEXPORT jdouble JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGetTokensPerSec(
    JNIEnv* /*env*/, jobject /*thiz*/
) {
    return (jdouble)g_tokens_per_sec;
}

JNIEXPORT jint JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeCountTokens(
    JNIEnv* env, jobject /*thiz*/, jstring prompt
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_vocab || !prompt) return 0;
    const char* prompt_str = env->GetStringUTFChars(prompt, nullptr);
    const int n = -llama_tokenize(g_vocab, prompt_str, (int32_t)strlen(prompt_str),
                                  nullptr, 0, true, true);
    env->ReleaseStringUTFChars(prompt, prompt_str);
    return n > 0 ? (jint)n : 0;
}

JNIEXPORT jlong JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGetAvailableMemory(
    JNIEnv* /*env*/, jobject /*thiz*/
) {
    size_t avail = android_available_bytes();
    return avail == SIZE_MAX ? 0 : (jlong)avail;
}

JNIEXPORT void JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeClearKvCache(
    JNIEnv* /*env*/, jobject /*thiz*/
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_context) return;
    llama_memory_clear(llama_get_memory(g_context), true);
    g_prev_full_tokens.clear();
    g_kv_valid = false;
    LOGI("KV cache cleared");
}

JNIEXPORT jfloat JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGetContextFill(
    JNIEnv* /*env*/, jobject /*thiz*/
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_context) return 0.0f;
    llama_memory_t mem = llama_get_memory(g_context);
    llama_pos pos_max = llama_memory_seq_pos_max(mem, 0);
    int32_t ctx_size = (int32_t)llama_n_ctx(g_context);
    return ctx_size > 0 ? (jfloat)pos_max / (jfloat)ctx_size : 0.0f;
}

static float kv_bytes_per_element(int32_t t) {
    switch (t) {
        case 0: return 4.0f;           // F32
        case 1: return 2.0f;           // F16
        case 2: case 3: return 0.5f;   // Q4_0, Q4_1
        case 6: case 7: return 0.625f; // Q5_0, Q5_1
        case 8: return 1.0f;           // Q8_0
        default: return 2.0f;
    }
}

JNIEXPORT jlong JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGetKvBytesPerToken(
    JNIEnv* /*env*/, jobject /*thiz*/, jint key_type, jint value_type
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_model) return 512LL * 1024LL;
    int n_layers  = llama_model_n_layer(g_model);
    int n_kv_head = llama_model_n_head_kv(g_model);
    int n_head    = llama_model_n_head(g_model);
    int n_embd    = llama_model_n_embd(g_model);
    int head_dim  = n_head > 0 ? n_embd / n_head : 128;
    const float bytes = (float)(n_layers * n_kv_head * head_dim) *
        (kv_bytes_per_element(key_type) + kv_bytes_per_element(value_type));
    return (jlong)bytes;
}

// ---------------------------------------------------------------------------
// nativeGetModelInfo
// ---------------------------------------------------------------------------
JNIEXPORT jobject JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeGetModelInfo(
    JNIEnv* env, jobject /*thiz*/
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    if (!g_model || !g_context) return nullptr;

    jlong n_params = llama_model_n_params(g_model);
    jint  n_layers = llama_model_n_layer(g_model);
    jint  ctx_size = llama_n_ctx(g_context);

    LOGI("ModelInfo: params=%lld layers=%d ctx=%d",
         (long long)n_params, n_layers, ctx_size);

    jclass cls = env->FindClass(
        "net/nativemind/flutter_llama/FlutterLlamaPlugin$ModelInfo");
    if (!cls) { LOGE("ModelInfo class not found"); return nullptr; }

    jmethodID ctor = env->GetMethodID(cls, "<init>", "(JII)V");
    if (!ctor) { LOGE("ModelInfo ctor not found"); return nullptr; }

    return env->NewObject(cls, ctor, n_params, n_layers, ctx_size);
}

// ---------------------------------------------------------------------------
// nativeFreeModel
// ---------------------------------------------------------------------------
JNIEXPORT void JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeFreeModel(
    JNIEnv* /*env*/, jobject /*thiz*/
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    LOGI("FreeModel");

    g_generation_active = false;
    g_should_stop       = true;
    g_kv_valid          = false;
    g_prev_full_tokens.clear();

    if (g_sampler) { llama_sampler_free(g_sampler);  g_sampler  = nullptr; }
    if (g_context) { llama_free(g_context);           g_context  = nullptr; }
    if (g_model)   { llama_free_model(g_model);       g_model    = nullptr; }
    g_vocab = nullptr;

    LOGI("Model freed");
}

// ---------------------------------------------------------------------------
// nativeStopGeneration
// ---------------------------------------------------------------------------
JNIEXPORT void JNICALL
Java_net_nativemind_flutter_1llama_FlutterLlamaPlugin_nativeStopGeneration(
    JNIEnv* /*env*/, jobject /*thiz*/
) {
    LOGI("Stop requested");
    g_should_stop       = true;
    g_generation_active = false;
    g_kv_valid          = false;
}

} // extern "C"
