#include "clean.h"

#include "ggml.h"
extern "C" {
#include "hash/sha256/sha256.h"
}

#include <algorithm>
#include <cstdio>
#include <thread>

// The SHA-256 of a file, "" when it cannot be read. Tells how far it is on the way.
static std::string digest_of(const std::string & path, uint64_t & bytes) {
    FILE * f = ggml_fopen(path.c_str(), "rb");
    if (f == nullptr) return "";
    std::vector<unsigned char> piece(1 << 20);
    sha256_t state;
    sha256_init(&state);
    uint64_t done = 0, told = 0;
    for (size_t n; (n = fread(piece.data(), 1, piece.size(), f)) > 0;) {
        sha256_update(&state, piece.data(), n);
        done += n;
        if (done - told >= 32u << 20) {
            told = done;
            say({{"step", "checking"}, {"bytes", done}});
        }
    }
    const bool whole = ferror(f) == 0;
    fclose(f);
    if (!whole) return "";
    unsigned char raw[SHA256_DIGEST_SIZE];
    sha256_final(&state, raw);
    std::string hex;
    for (const unsigned char b : raw) {
        char two[3];
        snprintf(two, sizeof two, "%02x", b);
        hex += two;
    }
    bytes = done;
    return hex;
}

void prepare(const json & order) {
    // Nothing more is expected; a closed input means the app is gone or has changed its mind.
    std::thread([] {
        std::string line;
        while (read_line(line)) {}
        leave(2);
    }).detach();
    const std::string from = order.value("from", ""), to = order.value("to", ""), wanted = order.value("sha256", "");
    uint64_t bytes = 0;
    const std::string digest = digest_of(from, bytes);
    if (digest.empty()) fail("read");
    if (!wanted.empty() && digest != wanted) fail("digest");
    if (!to.empty()) {
        say({{"step", "converting"}});
        llama_model_quantize_params qp = llama_model_quantize_default_params();
        qp.ftype = LLAMA_FTYPE_MOSTLY_Q4_K_M;
        qp.allow_requantize = true;
        qp.nthread = thread_count();
        if (llama_model_quantize(from.c_str(), to.c_str(), &qp) != 0) fail("convert");
    }
    say({{"done", true}, {"sha256", digest}, {"bytes", bytes}});
}
