#include "clean.h"

#include "jinja/lexer.h"
#include "jinja/parser.h"
#include "jinja/runtime.h"
#include "jinja/value.h"
#include "json.h"

struct Chat::Parts {
    std::string source, bos, eos;
    jinja::program program;
    std::string system;
    const llama_vocab * vocab = nullptr;
};

Chat::Chat() = default;
Chat::~Chat() = default;

static std::string piece_of(const llama_vocab * vocab, llama_token token) {
    if (token == LLAMA_TOKEN_NULL) return "";
    char piece[256];
    const int n = llama_token_to_piece(vocab, token, piece, sizeof piece, 0, true);
    return n > 0 ? std::string(piece, n) : "";
}

bool Chat::open(const llama_model * model, const std::string & system) {
    const char * source = llama_model_chat_template(model, nullptr);
    if (source == nullptr || *source == 0) return false;
    try {
        auto p = std::make_unique<Parts>();
        p->source = source;
        p->system = system;
        p->vocab = llama_model_get_vocab(model);
        p->bos = piece_of(p->vocab, llama_vocab_bos(p->vocab));
        p->eos = piece_of(p->vocab, llama_vocab_eos(p->vocab));
        jinja::lexer lexer;
        p->program = jinja::parse_from_tokens(lexer.tokenize(p->source));
        parts = std::move(p);
    } catch (const std::exception &) {
        return false;
    }
    return !tokens("Hello.").empty();
}

// What the template wrote may name control tokens; what was dictated is only ever words.
static std::vector<llama_token> render(const std::string & source, const jinja::program & program, const std::string & bos,
                                       const std::string & eos, const llama_vocab * vocab, const json & messages) {
    const json inputs = {
        {"messages", messages}, {"add_generation_prompt", true}, {"enable_thinking", false}, {"thinking", false}, {"tools", nullptr},
    };
    jinja::context ctx(source);
    jinja::global_from_json(ctx, common_json::parse(inputs.dump()), jinja::MARK_INPUT);
    ctx.set_val("bos_token", jinja::mk_val<jinja::value_string>(bos));
    ctx.set_val("eos_token", jinja::mk_val<jinja::value_string>(eos));
    jinja::runtime runtime(ctx);
    const auto out = jinja::runtime::gather_string_parts(runtime.execute(program));
    std::vector<llama_token> tokens;
    std::string all;
    // Neighbours of the same kind go in together: cutting a word would change its tokens.
    std::string run;
    bool run_is_input = false;
    const auto flush = [&] {
        if (run.empty()) return;
        const auto more = tokenized(vocab, run, false, !run_is_input);
        tokens.insert(tokens.end(), more.begin(), more.end());
        run.clear();
    };
    for (const auto & part : out->as_string().parts) {
        if (part.val.empty()) continue;
        if (part.is_input() != run_is_input) {
            flush();
            run_is_input = part.is_input();
        }
        run += part.val;
        all += part.val;
    }
    // A template that opens the thinking by itself: close it again.
    const size_t end = all.find_last_not_of(" \n");
    if (!run_is_input && end != std::string::npos && end >= 6 && all.compare(end - 6, 7, "<think>") == 0) run += "\n</think>\n\n";
    flush();
    if (llama_vocab_get_add_bos(vocab) && (tokens.empty() || tokens[0] != llama_vocab_bos(vocab))) tokens.insert(tokens.begin(), llama_vocab_bos(vocab));
    return tokens;
}

std::vector<llama_token> Chat::tokens(const std::string & user) const {
    const Parts & p = *parts;
    try {
        const json both = json::array({{{"role", "system"}, {"content", p.system}}, {{"role", "user"}, {"content", user}}});
        return render(p.source, p.program, p.bos, p.eos, p.vocab, both);
    } catch (const std::exception &) {}
    // Some templates refuse a system message.
    try {
        const json one = json::array({{{"role", "user"}, {"content", p.system + "\n\n" + user}}});
        return render(p.source, p.program, p.bos, p.eos, p.vocab, one);
    } catch (const std::exception &) {}
    return {};
}
