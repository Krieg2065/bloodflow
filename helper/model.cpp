#include "clean.h"

#include <algorithm>
#include <chrono>

static const uint32_t PIECE = 256;

std::vector<llama_token> tokenized(const llama_vocab * vocab, const std::string & text, bool start, bool special) {
    std::vector<llama_token> tokens(text.size() + 8);
    const int n = llama_tokenize(vocab, text.c_str(), (int32_t) text.size(), tokens.data(), (int32_t) tokens.size(), start, special);
    tokens.resize(std::max(n, 0));
    return tokens;
}

bool Model::load(const std::string & path, bool cpu, uint32_t context) {
    llama_model_params mp = llama_model_default_params();
    mp.n_gpu_layers = cpu ? 0 : -1;
    mp.load_mode = LLAMA_LOAD_MODE_MMAP;
    // No second copy of the weights in another order.
    mp.use_extra_bufts = false;
    ggml_backend_dev_t none[] = {nullptr};
    if (cpu) mp.devices = none;
    model = llama_model_load_from_file(path.c_str(), mp);
    if (model == nullptr) return false;
    llama_context_params cp = llama_context_default_params();
    cp.n_ctx = context;
    cp.n_batch = PIECE;
    cp.n_ubatch = PIECE;
    cp.n_seq_max = 1;
    // Only the last word of a prompt needs an opinion about what follows; one for each would take 150 MB.
    cp.n_outputs_max = 1;
    cp.n_threads = cp.n_threads_batch = thread_count();
    cp.no_perf = true;
    // Half the memory for what has been read, where the model allows it.
    cp.type_k = cp.type_v = GGML_TYPE_Q8_0;
    ctx = llama_init_from_model(model, cp);
    if (ctx == nullptr) {
        cp.type_k = cp.type_v = GGML_TYPE_F16;
        ctx = llama_init_from_model(model, cp);
    }
    if (ctx == nullptr) return false;
    vocab = llama_model_get_vocab(model);
    batch = llama_batch_ext_init(ctx);
    return batch != nullptr;
}

bool Model::talk(const std::string & system) {
    chat = std::make_unique<Chat>();
    return chat->open(model, system);
}

std::vector<llama_token> Model::tokens_of(const std::string & prompt) const {
    return chat ? chat->tokens(prompt) : tokenized(vocab, prompt, true, false);
}

// The first run prepares the graphics code and reads a chat model's instructions; nobody should wait for that later.
void Model::warm() {
    const auto tokens = tokens_of("text:");
    if (!tokens.empty() && feed(tokens.data(), tokens.size(), 0)) seen = tokens;
    llama_synchronize(ctx);
}

bool Model::feed(const llama_token * tokens, size_t count, llama_pos at) {
    for (size_t from = 0; from < count; from += PIECE) {
        const size_t n = std::min(count - from, (size_t) PIECE);
        llama_batch_ext_clear(batch);
        for (size_t i = 0; i < n; i++) {
            const int32_t slot = llama_batch_ext_add_token(batch, 0, tokens[from + i]);
            if (slot < 0) return false;
            const llama_pos pos = at + (llama_pos) (from + i);
            llama_batch_ext_set_pos(batch, slot, &pos);
            llama_batch_ext_set_output_logits(batch, slot, from + i == count - 1);
        }
        if (llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0) return false;
    }
    return true;
}

llama_token Model::likeliest() const {
    const float * logits = llama_get_logits_ith(ctx, -1);
    return (llama_token) (std::max_element(logits, logits + llama_vocab_n_tokens(vocab)) - logits);
}

json Model::answer(const Job & job, const std::atomic<int64_t> & cancelled) {
    const auto began = std::chrono::steady_clock::now();
    const auto tokens = tokens_of(job.prompt);
    const size_t size = llama_n_ctx(ctx);
    if (tokens.empty() || tokens.size() + 8 > size) return {{"id", job.id}, {"error", "too long"}};
    // Keep the beginning both have in common, but read at least one token to get an answer.
    size_t same = 0;
    while (same < seen.size() && same + 1 < tokens.size() && seen[same] == tokens[same]) same++;
    llama_memory_t memory = llama_get_memory(ctx);
    if (!llama_memory_seq_rm(memory, 0, (llama_pos) same, -1)) {
        llama_memory_clear(memory, false);
        same = 0;
    }
    seen = tokens;
    if (!feed(tokens.data() + same, tokens.size() - same, (llama_pos) same)) {
        seen.clear();
        llama_memory_clear(memory, false);
        return {{"id", job.id}, {"error", "decode"}};
    }
    std::string text;
    bool ended = false;
    const int most = std::min(job.max_tokens, (int) (size - tokens.size()) - 1);
    for (int i = 0; i < most; i++) {
        if (cancelled >= job.id) return nullptr;
        const llama_token next = likeliest();
        if (llama_vocab_is_eog(vocab, next)) {
            ended = true;
            break;
        }
        char piece[256];
        const int len = llama_token_to_piece(vocab, next, piece, sizeof piece, 0, false);
        if (len > 0) text.append(piece, len);
        if (!feed(&next, 1, (llama_pos) seen.size())) return {{"id", job.id}, {"error", "decode"}};
        seen.push_back(next);
    }
    const auto ms = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - began).count();
    return {{"id", job.id}, {"text", text}, {"ended", ended}, {"ms", ms}};
}
