/*
 * Flutter Llama - llama.cpp Bridge for iOS
 *
 * This file provides a C++ bridge between Swift and llama.cpp
 * Updated for latest llama.cpp API
 */

#import <Foundation/Foundation.h>
#include <string>
#include <vector>
#include <mutex>

// Include llama.cpp headers
#include "../../llama.cpp/include/llama.h"

// ── Debug file logger ────────────────────────────────────────────────────────
// Uses vsnprintf (pure C) — avoids NSString format crashes with %s args.
static void bud_log(const char* fmt, ...) {
    char buf[2048];
    va_list args;
    va_start(args, fmt);
    vsnprintf(buf, sizeof(buf), fmt, args);
    va_end(args);

    NSLog(@"[BudDebug] %s", buf);

    @try {
        NSString* docs = NSSearchPathForDirectoriesInDomains(
            NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        NSString* budDir = [docs stringByAppendingPathComponent:@"Bud"];
        NSString* logPath = [budDir stringByAppendingPathComponent:@"debug.log"];

        [[NSFileManager defaultManager] createDirectoryAtPath:budDir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];

        time_t t = time(nullptr);
        struct tm* tm_info = localtime(&t);
        char tsbuf[32];
        strftime(tsbuf, sizeof(tsbuf), "%H:%M:%S", tm_info);

        NSString* line = [NSString stringWithFormat:@"[%s] %s\n", tsbuf, buf];
        NSData* data = [line dataUsingEncoding:NSUTF8StringEncoding];

        NSFileHandle* fh = [NSFileHandle fileHandleForWritingAtPath:logPath];
        if (!fh) {
            [data writeToFile:logPath atomically:NO];
        } else {
            [fh seekToEndOfFile];
            [fh writeData:data];
            [fh closeFile];
        }
    } @catch (...) {}
}
// ────────────────────────────────────────────────────────────────────────────

// Global state
static llama_model* g_model = nullptr;
static llama_context* g_context = nullptr;
static const llama_vocab* g_vocab = nullptr;
static llama_sampler* g_sampler = nullptr;
static std::mutex g_mutex;
static bool g_should_stop = false;
static std::vector<std::string> g_stream_tokens;
static size_t g_stream_pos = 0;

// True streaming state — generation happens one token per llama_generate_stream_next() call
static std::vector<llama_token> g_prompt_tokens;
static bool g_generation_active = false;
static int32_t g_tokens_remaining = 0;

extern "C" {

// Initialize and load model
bool llama_init_model(
    const char* model_path,
    int32_t n_threads,
    int32_t n_gpu_layers,
    int32_t context_size,
    int32_t batch_size,
    int32_t physical_batch_size,
    bool use_gpu,
    bool verbose,
    bool flash_attn,
    int32_t key_cache_type,
    int32_t value_cache_type,
    bool use_mlock,
    bool use_mmap
) {
    std::lock_guard<std::mutex> lock(g_mutex);

    bud_log("=== llama_init_model START ===");
    bud_log("gpu_layers=%d ctx=%d batch=%d ubatch=%d threads=%d",
            n_gpu_layers, context_size, batch_size, physical_batch_size, n_threads);
    bud_log("flash=%d key_cache=%d val_cache=%d mlock=%d mmap=%d use_gpu=%d",
            (int)flash_attn, key_cache_type, value_cache_type, (int)use_mlock, (int)use_mmap, (int)use_gpu);
    bud_log("model path: %.200s", model_path);

    bud_log("STEP 1: freeing existing model");
    if (g_sampler) { llama_sampler_free(g_sampler); g_sampler = nullptr; }
    if (g_context) { llama_free(g_context); g_context = nullptr; }
    if (g_model)   { llama_model_free(g_model); g_model = nullptr; }
    bud_log("STEP 1: done");

    bud_log("STEP 2: ggml_backend_load_all");
    ggml_backend_load_all();
    bud_log("STEP 2: done");

    bud_log("STEP 3: setting model params (use_gpu=%d n_gpu_layers=%d)", use_gpu, n_gpu_layers);
    llama_model_params model_params = llama_model_default_params();
    model_params.n_gpu_layers = use_gpu ? n_gpu_layers : 0;
    model_params.use_mlock    = use_mlock;
    model_params.use_mmap     = use_mmap;
    bud_log("STEP 3: done (effective n_gpu_layers=%d)", model_params.n_gpu_layers);

    bud_log("STEP 4: llama_model_load_from_file");
    g_model = llama_model_load_from_file(model_path, model_params);
    if (!g_model) {
        bud_log("STEP 4: FAILED — model is null");
        return false;
    }
    bud_log("STEP 4: done");

    bud_log("STEP 5: llama_model_get_vocab");
    g_vocab = llama_model_get_vocab(g_model);
    bud_log("STEP 5: done");

    bud_log("STEP 6: building context params (flash_attn=%d type_k=%d type_v=%d)", flash_attn, key_cache_type, value_cache_type);
    llama_context_params ctx_params = llama_context_default_params();
    ctx_params.n_ctx           = context_size;
    ctx_params.n_batch         = batch_size;
    ctx_params.n_ubatch        = physical_batch_size > 0 ? physical_batch_size : batch_size;
    ctx_params.n_threads       = n_threads;
    ctx_params.n_threads_batch = n_threads;
    ctx_params.flash_attn_type = flash_attn
        ? LLAMA_FLASH_ATTN_TYPE_ENABLED
        : LLAMA_FLASH_ATTN_TYPE_DISABLED;
    ctx_params.type_k          = (enum ggml_type)key_cache_type;
    ctx_params.type_v          = (enum ggml_type)value_cache_type;
    bud_log("STEP 6: done");

    bud_log("STEP 7: llama_init_from_model (context creation — may allocate KV cache)");
    g_context = llama_init_from_model(g_model, ctx_params);
    if (!g_context) {
        bud_log("STEP 7: FAILED — context is null");
        llama_model_free(g_model);
        g_model = nullptr;
        return false;
    }
    bud_log("STEP 7: done (n_ctx=%d)", llama_n_ctx(g_context));

    bud_log("STEP 8: initializing sampler chain");
    auto sparams = llama_sampler_chain_default_params();
    sparams.no_perf = false;
    g_sampler = llama_sampler_chain_init(sparams);
    llama_sampler_chain_add(g_sampler, llama_sampler_init_temp(0.8f));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_top_p(0.95f, 1));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_top_k(40));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_dist(1234));
    bud_log("STEP 8: done");

    bud_log("=== llama_init_model SUCCESS ===");
    return true;
}

// Generate text
bool llama_generate(
    const char* prompt,
    float temperature,
    float top_p,
    int32_t top_k,
    int32_t max_tokens,
    float repeat_penalty,
    char* output,
    int32_t output_size,
    int32_t* tokens_generated
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    
    if (!g_model || !g_context || !g_vocab) {
        NSLog(@"[llama_cpp_bridge] Model not loaded");
        return false;
    }
    
    NSLog(@"[llama_cpp_bridge] Generating with prompt: %.50s...", prompt);
    
    std::string prompt_text(prompt);
    
    // Tokenize prompt
    const int n_prompt = -llama_tokenize(g_vocab, prompt_text.c_str(), prompt_text.size(), NULL, 0, true, true);
    std::vector<llama_token> prompt_tokens(n_prompt);
    
    if (llama_tokenize(g_vocab, prompt_text.c_str(), prompt_text.size(), prompt_tokens.data(), prompt_tokens.size(), true, true) < 0) {
        NSLog(@"[llama_cpp_bridge] Failed to tokenize prompt");
        return false;
    }
    
    // Create batch
    llama_batch batch = llama_batch_get_one(prompt_tokens.data(), prompt_tokens.size());
    
    // Decode prompt
    if (llama_decode(g_context, batch) != 0) {
        NSLog(@"[llama_cpp_bridge] Failed to decode prompt");
        return false;
    }
    
    // Update sampler with new parameters
    llama_sampler_free(g_sampler);
    
    auto sparams = llama_sampler_chain_default_params();
    g_sampler = llama_sampler_chain_init(sparams);
    llama_sampler_chain_add(g_sampler, llama_sampler_init_temp(temperature));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_top_p(top_p, 1));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_top_k(top_k));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_dist(1234));
    
    // Generate tokens
    std::string result;
    int n_gen = 0;
    int n_pos = prompt_tokens.size();
    
    g_should_stop = false;
    
    for (int i = 0; i < max_tokens; i++) {
        if (g_should_stop) {
            NSLog(@"[llama_cpp_bridge] Generation stopped by user");
            break;
        }
        
        // Sample next token
        llama_token new_token = llama_sampler_sample(g_sampler, g_context, -1);
        
        // Check for EOS
        if (llama_vocab_is_eog(g_vocab, new_token)) {
            NSLog(@"[llama_cpp_bridge] EOS token reached");
            break;
        }
        
        // Convert token to text
        char token_str[256] = {0};
        int n = llama_token_to_piece(g_vocab, new_token, token_str, sizeof(token_str) - 1, 0, true);
        if (n > 0) {
            token_str[n] = '\0';
            result.append(token_str);
        }
        
        // Prepare for next iteration
        batch = llama_batch_get_one(&new_token, 1);
        n_pos++;
        
        if (llama_decode(g_context, batch) != 0) {
            NSLog(@"[llama_cpp_bridge] Failed to decode token");
            break;
        }
        
        n_gen++;
    }
    
    // Copy result
    size_t copy_len = std::min(result.length(), (size_t)(output_size - 1));
    memcpy(output, result.c_str(), copy_len);
    output[copy_len] = '\0';
    *tokens_generated = n_gen;
    
    NSLog(@"[llama_cpp_bridge] Generated %d tokens", n_gen);
    return true;
}

// Initialize streaming generation — tokenizes prompt and evaluates it, returns immediately.
// Each subsequent call to llama_generate_stream_next() generates exactly one token.
bool llama_generate_stream_init(
    const char* prompt,
    float temperature,
    float top_p,
    int32_t top_k,
    int32_t max_tokens,
    float repeat_penalty
) {
    std::lock_guard<std::mutex> lock(g_mutex);

    if (!g_model || !g_context || !g_vocab) {
        bud_log("llama_generate_stream_init: model not loaded");
        return false;
    }

    g_should_stop = false;
    g_stream_tokens.clear();
    g_stream_pos = 0;
    g_generation_active = false;
    g_tokens_remaining = max_tokens;

    // Tokenize prompt
    const int n_ctx = llama_n_ctx(g_context);
    g_prompt_tokens.resize(n_ctx);
    int n = llama_tokenize(g_vocab, prompt, (int)strlen(prompt),
        g_prompt_tokens.data(), n_ctx, true, true);
    if (n < 0) {
        bud_log("llama_generate_stream_init: tokenize failed");
        return false;
    }
    g_prompt_tokens.resize(n);

    // Clear KV cache so the new prompt starts from a clean state
    llama_memory_clear(llama_get_memory(g_context), true);
    llama_batch batch = llama_batch_get_one(g_prompt_tokens.data(), (int)g_prompt_tokens.size());
    if (llama_decode(g_context, batch) != 0) {
        bud_log("llama_generate_stream_init: prompt decode failed");
        return false;
    }

    // Reinitialize sampler with per-request params
    if (g_sampler) llama_sampler_free(g_sampler);
    auto sparams = llama_sampler_chain_default_params();
    g_sampler = llama_sampler_chain_init(sparams);
    llama_sampler_chain_add(g_sampler, llama_sampler_init_temp(temperature));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_top_p(top_p, 1));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_top_k(top_k));
    llama_sampler_chain_add(g_sampler, llama_sampler_init_dist(1234));

    g_generation_active = true;
    bud_log("llama_generate_stream_init: ready, prompt=%d tokens, max=%d", n, max_tokens);
    return true;
}

// Generate exactly one token and write it to output. Returns false when done.
bool llama_generate_stream_next(
    char* output,
    int32_t output_size
) {
    std::lock_guard<std::mutex> lock(g_mutex);

    if (!g_generation_active || g_should_stop || g_tokens_remaining <= 0) {
        g_generation_active = false;
        return false;
    }

    // Sample one token
    llama_token token = llama_sampler_sample(g_sampler, g_context, -1);
    llama_sampler_accept(g_sampler, token);

    // Check EOS
    if (llama_vocab_is_eog(g_vocab, token)) {
        g_generation_active = false;
        return false;
    }

    // Convert token to string
    int n = llama_token_to_piece(g_vocab, token, output, output_size - 1, 0, true);
    if (n < 0) { g_generation_active = false; return false; }
    if (n < output_size) output[n] = '\0';

    // Decode token into KV cache — prepares context for the next sample
    llama_batch batch = llama_batch_get_one(&token, 1);
    if (llama_decode(g_context, batch) != 0) {
        g_generation_active = false;
        return false;
    }

    g_tokens_remaining--;
    return true;
}

// End streaming generation and reset state.
void llama_generate_stream_end() {
    std::lock_guard<std::mutex> lock(g_mutex);
    g_generation_active = false;
    g_should_stop = true;
    g_prompt_tokens.clear();
    bud_log("llama_generate_stream_end: done");
}

// Get model information
void llama_get_model_info(
    int64_t* n_params,
    int32_t* n_layers,
    int32_t* context_size
) {
    std::lock_guard<std::mutex> lock(g_mutex);
    
    if (!g_model || !g_context) {
        *n_params = 0;
        *n_layers = 0;
        *context_size = 0;
        return;
    }
    
    *n_params = llama_model_n_params(g_model);
    *n_layers = llama_model_n_layer(g_model);
    *context_size = llama_n_ctx(g_context);
}

// Free model
void llama_cpp_bridge_free_model() {
    std::lock_guard<std::mutex> lock(g_mutex);
    
    NSLog(@"[llama_cpp_bridge] Freeing model");
    
    if (g_sampler) {
        llama_sampler_free(g_sampler);
        g_sampler = nullptr;
    }
    
    if (g_context) {
        llama_free(g_context);
        g_context = nullptr;
    }
    
    if (g_model) {
        llama_model_free(g_model);
        g_model = nullptr;
    }
    
    g_vocab = nullptr;
    
    NSLog(@"[llama_cpp_bridge] Model freed successfully");
}

// Stop generation — intentionally lock-free so it takes effect immediately
// without waiting for the current llama_decode call to release g_mutex.
void llama_stop_generation() {
    g_should_stop = true;
}

} // extern "C"
