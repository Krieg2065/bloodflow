// bloodflow-clean: runs one small language model for BloodFlow and gives all its memory back by ending.
//
// It talks JSON, one object a line, over standard input and output. No network, no files but the two it is told of,
// and nothing is ever logged: the lines hold what the user dictated. A model can be any file from the internet, so it is
// only ever opened in here. The first line says what to do:
//
//   {"do":"serve","model":PATH,"idle_s":300}      then any number of
//       {"id":1,"prompt":"text: ...\nout:","max_tokens":200}   answered by {"id":1,"text":"...","ended":true,"ms":120}
//       {"cancel":1}                                           which then has no answer
//     With "system":TEXT the model is a chat model and each prompt a message to it, in its own chat template.
//   {"do":"prepare","from":PATH,"sha256":HEX,"to":PATH}   checks a model file and writes a smaller one; both optional
//
// It says {"ready":true}, {"step":"checking","bytes":N}, {"step":"converting"}, {"done":true,"sha256":HEX} or
// {"failed":WHY}: "load", "kind", "template", "read", "digest", "convert", "processor", "sandbox", "order", "error".
// It ends when its input closes, so it never outlives the app, and after `idle_s` seconds without work.
#include "clean.h"

#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <mutex>
#include <thread>

#ifdef _WIN32
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#endif
#ifdef __APPLE__
#include <climits>
#include <sandbox.h>
#include <unistd.h>
// In libSystem, but not in the header.
extern "C" int sandbox_init_with_parameters(const char * profile, uint64_t flags, const char * const params[], char ** problem);
#endif

static const size_t MAX_LINE = 65536;

std::atomic<bool> g_unknown_kind{false};
static std::mutex g_out;

void say(const json & line) {
    // An answer that stops early can end in half a character.
    const std::string text = line.dump(-1, ' ', false, json::error_handler_t::replace) + "\n";
    std::lock_guard<std::mutex> lock(g_out);
    fwrite(text.data(), 1, text.size(), stdout);
    fflush(stdout);
}

// Without running destructors: the system takes everything back at once, and faster.
void leave(int code) {
    std::_Exit(code);
}

void fail(const char * why) {
    say({{"failed", why}});
    leave(1);
}

// One line without its end. False when the input is over or the line is too long to be ours.
bool read_line(std::string & line) {
    line.clear();
    for (;;) {
        const int c = getchar();
        if (c == EOF) return false;
        if (c == '\n') return true;
        if (line.size() >= MAX_LINE) return false;
        line.push_back((char) c);
    }
}

int thread_count() {
    // More threads than real cores make it slower, and the user's programs need some too.
    const int logical = (int) std::thread::hardware_concurrency();
    return std::max(1, std::min(4, logical / 2));
}

struct Inbox {
    std::mutex lock;
    std::condition_variable news;
    std::deque<Job> jobs;
    std::atomic<int64_t> cancelled{0}; // Ids grow, so everything up to this one is unwanted.

    void read() {
        std::string line;
        while (read_line(line)) {
            const json j = json::parse(line, nullptr, false);
            if (!j.is_object()) continue;
            if (j.contains("cancel") && j["cancel"].is_number_integer()) {
                cancelled = std::max(cancelled.load(), j["cancel"].get<int64_t>());
                continue;
            }
            if (!j.contains("id") || !j["id"].is_number_integer() || !j.contains("prompt") || !j["prompt"].is_string()) continue;
            Job job;
            job.id = j["id"].get<int64_t>();
            job.prompt = j["prompt"].get<std::string>();
            if (j.contains("max_tokens") && j["max_tokens"].is_number_integer()) job.max_tokens = j["max_tokens"].get<int>();
            {
                std::lock_guard<std::mutex> hold(lock);
                jobs.push_back(std::move(job));
            }
            news.notify_one();
        }
        leave(0);
    }
};

static void serve(const json & order) {
    const auto began = std::chrono::steady_clock::now();
    // Listens from the start, so that a closed input ends a load as well.
    static Inbox inbox;
    std::thread([] { inbox.read(); }).detach();
    static Model m;
    const std::string system = order.value("system", "");
    if (!m.load(order.value("model", ""), order.value("cpu", false), system.empty() ? 1024 : 2048)) fail(g_unknown_kind ? "kind" : "load");
    if (!system.empty() && !m.talk(system)) fail("template");
    m.warm();
    say({{"ready", true}, {"ms", std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - began).count()}});
    const auto idle = std::chrono::seconds(std::max(2, order.value("idle_s", 300)));
    for (;;) {
        Job job;
        {
            std::unique_lock<std::mutex> hold(inbox.lock);
            if (!inbox.news.wait_for(hold, idle, [] { return !inbox.jobs.empty(); })) leave(0);
            job = std::move(inbox.jobs.front());
            inbox.jobs.pop_front();
        }
        if (inbox.cancelled >= job.id) continue;
        const json out = m.answer(job, inbox.cancelled);
        if (!out.is_null()) say(out);
    }
}

// Should a crafted model file ever take this program over, it can neither send nor change anything. Without that
// protection no model is opened at all.
static void lock_down(const json & order) {
#ifdef __APPLE__
    // The system keeps the compiled graphics code in this folder; without it every start takes seconds.
    char cache[1024] = "";
    char real[PATH_MAX] = "/nowhere";
    if (confstr(_CS_DARWIN_USER_CACHE_DIR, cache, sizeof cache) > 0 && realpath(cache, real) == nullptr) strcpy(real, "/nowhere");
    const std::string rules = "(version 1)(allow default)(deny network*)(deny process-exec*)";
    const std::string writes = "(deny file-write*)(allow file-write* (subpath (param \"CACHE\")) (literal \"/dev/null\"))";
    const std::string profile = order.value("to", "").empty() ? rules + writes : rules;
    const char * params[] = {"CACHE", real, nullptr};
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    char * problem = nullptr;
    if (sandbox_init_with_parameters(profile.c_str(), 0, params, &problem) != 0) {
        sandbox_free_error(problem);
        fail("sandbox");
    }
#pragma clang diagnostic pop
#else
    (void) order;
#endif
}

int main() {
#ifdef _WIN32
    _setmode(_fileno(stdin), _O_BINARY);
    _setmode(_fileno(stdout), _O_BINARY);
#endif
    llama_log_set([](ggml_log_level, const char * text, void *) {
        if (strstr(text, "unknown model architecture") != nullptr) g_unknown_kind = true;
    }, nullptr);
    std::string line;
    if (!read_line(line)) return 1;
    const json order = json::parse(line, nullptr, false);
    if (!order.is_object()) return 1;
#if defined(_WIN32) && defined(_M_X64)
    if (!IsProcessorFeaturePresent(40 /* PF_AVX2_INSTRUCTIONS_AVAILABLE */)) fail("processor");
#endif
    try {
        lock_down(order);
        const std::string what = order.value("do", "");
        if (what != "serve" && what != "prepare") fail("order");
        llama_backend_init();
        if (what == "serve") serve(order);
        prepare(order);
    } catch (const std::exception &) {
        fail("error");
    }
    leave(0);
}
