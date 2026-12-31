// What the parts of bloodflow-clean share.
#pragma once

#include "llama.h"
#include "nlohmann/json.hpp"

#include <atomic>
#include <cstdint>
#include <memory>
#include <string>
#include <vector>

using json = nlohmann::json;

// main.cpp
void say(const json & line);
bool read_line(std::string & line);
[[noreturn]] void leave(int code);
[[noreturn]] void fail(const char * why);
int thread_count();
// llama.cpp said that it does not know this kind of model.
extern std::atomic<bool> g_unknown_kind;

struct Job {
    int64_t id = 0;
    std::string prompt;
    int max_tokens = 256;
};

// chat.cpp: the template that a chat model brings along, applied to one system and one user message.
class Chat {
  public:
    Chat();
    ~Chat();
    bool open(const llama_model * model, const std::string & system);
    // The tokens of a conversation that is waiting for the answer. Empty when the template cannot do it.
    std::vector<llama_token> tokens(const std::string & user) const;

  private:
    struct Parts;
    std::unique_ptr<Parts> parts;
};

// model.cpp
class Model {
  public:
    bool load(const std::string & path, bool cpu, uint32_t context);
    // From now on every prompt is a message to a chat model that has been told `system`.
    bool talk(const std::string & system);
    void warm();
    // null when it was cancelled.
    json answer(const Job & job, const std::atomic<int64_t> & cancelled);

  private:
    bool feed(const llama_token * tokens, size_t count, llama_pos at);
    std::vector<llama_token> tokens_of(const std::string & prompt) const;
    llama_token likeliest() const;

    llama_model * model = nullptr;
    llama_context * ctx = nullptr;
    const llama_vocab * vocab = nullptr;
    llama_batch_ext * batch = nullptr;
    std::unique_ptr<Chat> chat;
    std::vector<llama_token> seen; // What the context holds, so that a shared beginning is read only once.
};

std::vector<llama_token> tokenized(const llama_vocab * vocab, const std::string & text, bool start, bool special);

// prepare.cpp
void prepare(const json & order);
