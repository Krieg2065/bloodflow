// Our own small programs beside the app: pipes to their input and output that never block the main thread.
// The same interface as src/mac/native/helper.m.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

enum { MOST_HELPERS = 8, MOST_WAITING = 4 << 20, PIPE_BYTES = 1 << 20, WRITE_BYTES = 4096 };

struct bytes {
    uint8_t *data;
    size_t len, cap;
};

struct helper {
    uint64_t id; // 0: this place is free.
    HANDLE process, job, input, output;
    struct bytes unread, unsent;
};

static struct helper g_helpers[MOST_HELPERS]; // Main thread only.
static uint64_t g_next_helper = 1;

static bool add(struct bytes *b, const void *data, size_t len) {
    if (b->len + len > b->cap) {
        size_t cap = b->cap * 2 > b->len + len ? b->cap * 2 : b->len + len + 4096;
        uint8_t *grown = realloc(b->data, cap);
        if (grown == NULL) return false;
        b->data = grown;
        b->cap = cap;
    }
    memcpy(b->data + b->len, data, len);
    b->len += len;
    return true;
}

static void drop_first(struct bytes *b, size_t len) {
    memmove(b->data, b->data + len, b->len - len);
    b->len -= len;
}

static void shut(HANDLE *h) {
    if (*h != NULL && *h != INVALID_HANDLE_VALUE) CloseHandle(*h);
    *h = NULL;
}

static struct helper *find(uint64_t id) {
    for (int i = 0; i < MOST_HELPERS; i++) {
        if (id != 0 && g_helpers[i].id == id) return &g_helpers[i];
    }
    return NULL;
}

static void forget(struct helper *h) {
    shut(&h->input);
    shut(&h->output);
    // The job ends whatever still runs in it.
    shut(&h->job);
    shut(&h->process);
    free(h->unread.data);
    free(h->unsent.data);
    memset(h, 0, sizeof *h);
}

static wchar_t *wide_from(const uint8_t *text, size_t len, const wchar_t *before, const wchar_t *after) {
    int units = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)text, (int)len, NULL, 0);
    if (units <= 0) return NULL;
    size_t head = wcslen(before), tail = wcslen(after);
    wchar_t *out = calloc(head + (size_t)units + tail + 1, sizeof *out);
    if (out == NULL) return NULL;
    memcpy(out, before, head * sizeof *out);
    MultiByteToWideChar(CP_UTF8, 0, (const char *)text, (int)len, out + head, units);
    memcpy(out + head + units, after, tail * sizeof *out);
    return out;
}

// Starts it with nothing of ours but the three handles, and without a window.
static bool launch(struct helper *h, wchar_t *program, wchar_t *command, HANDLE in, HANDLE out, HANDLE nowhere) {
    HANDLE given[3] = {in, out, nowhere};
    SIZE_T size = 0;
    InitializeProcThreadAttributeList(NULL, 1, 0, &size);
    STARTUPINFOEXW start = {0};
    start.StartupInfo.cb = sizeof start;
    start.StartupInfo.dwFlags = STARTF_USESTDHANDLES;
    start.StartupInfo.hStdInput = in;
    start.StartupInfo.hStdOutput = out;
    start.StartupInfo.hStdError = nowhere;
    start.lpAttributeList = malloc(size);
    if (start.lpAttributeList == NULL) return false;
    bool ok = InitializeProcThreadAttributeList(start.lpAttributeList, 1, 0, &size);
    if (ok) {
        PROCESS_INFORMATION made = {0};
        ok = UpdateProcThreadAttribute(start.lpAttributeList, 0, PROC_THREAD_ATTRIBUTE_HANDLE_LIST, given, sizeof given, NULL, NULL) &&
             CreateProcessW(program, command, NULL, NULL, TRUE, CREATE_NO_WINDOW | CREATE_SUSPENDED | EXTENDED_STARTUPINFO_PRESENT, NULL, NULL,
                            &start.StartupInfo, &made);
        if (ok) {
            h->process = made.hProcess;
            // It must not outlive us, even if we crash.
            h->job = CreateJobObjectW(NULL, NULL);
            if (h->job != NULL) {
                JOBOBJECT_EXTENDED_LIMIT_INFORMATION limits = {0};
                limits.BasicLimitInformation.LimitFlags = JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE | JOB_OBJECT_LIMIT_ACTIVE_PROCESS;
                limits.BasicLimitInformation.ActiveProcessLimit = 1;
                SetInformationJobObject(h->job, JobObjectExtendedLimitInformation, &limits, sizeof limits);
                AssignProcessToJobObject(h->job, made.hProcess);
            }
            ResumeThread(made.hThread);
            CloseHandle(made.hThread);
        }
        DeleteProcThreadAttributeList(start.lpAttributeList);
    }
    free(start.lpAttributeList);
    return ok;
}

// Returns 0 and the reason in `detail` when it did not start.
uint64_t td_win_helper_start(const uint8_t *program, size_t len, int64_t *detail) {
    struct helper *h = NULL;
    for (int i = 0; i < MOST_HELPERS && h == NULL; i++) {
        if (g_helpers[i].id == 0) h = &g_helpers[i];
    }
    if (h == NULL) return 0;
    wchar_t *path = wide_from(program, len, L"", L"");
    wchar_t *command = wide_from(program, len, L"\"", L"\"");
    SECURITY_ATTRIBUTES shared = {sizeof shared, NULL, TRUE};
    HANDLE in = NULL, out = NULL;
    HANDLE nowhere = CreateFileW(L"NUL", GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, &shared, OPEN_EXISTING, 0, NULL);
    bool ok = path != NULL && command != NULL && nowhere != INVALID_HANDLE_VALUE && CreatePipe(&in, &h->input, &shared, PIPE_BYTES) &&
              CreatePipe(&h->output, &out, &shared, PIPE_BYTES);
    if (ok) {
        SetHandleInformation(h->input, HANDLE_FLAG_INHERIT, 0);
        SetHandleInformation(h->output, HANDLE_FLAG_INHERIT, 0);
        DWORD now = PIPE_READMODE_BYTE | PIPE_NOWAIT;
        ok = SetNamedPipeHandleState(h->input, &now, NULL, NULL) && launch(h, path, command, in, out, nowhere);
    }
    if (!ok) *detail = (int64_t)GetLastError();
    free(path);
    free(command);
    shut(&in);
    shut(&out);
    shut(&nowhere);
    if (!ok) {
        forget(h);
        return 0;
    }
    h->id = g_next_helper++;
    return h->id;
}

static void push_unsent(struct helper *h) {
    while (h->input != NULL && h->unsent.len > 0) {
        DWORD wanted = h->unsent.len < WRITE_BYTES ? (DWORD)h->unsent.len : WRITE_BYTES, sent = 0;
        if (!WriteFile(h->input, h->unsent.data, wanted, &sent, NULL)) {
            shut(&h->input);
            return;
        }
        // The pipe is full.
        if (sent == 0) return;
        drop_first(&h->unsent, sent);
    }
}

bool td_win_helper_send(uint64_t id, const uint8_t *line, size_t len) {
    struct helper *h = find(id);
    if (h == NULL || h->input == NULL || h->unsent.len > MOST_WAITING) return false;
    if (!add(&h->unsent, line, len) || !add(&h->unsent, "\n", 1)) return false;
    push_unsent(h);
    return h->input != NULL;
}

static void pull_unread(struct helper *h) {
    uint8_t piece[16384];
    while (h->output != NULL && h->unread.len <= MOST_WAITING) {
        DWORD there = 0, got = 0;
        if (!PeekNamedPipe(h->output, NULL, 0, NULL, &there, NULL)) {
            shut(&h->output);
            shut(&h->input);
            return;
        }
        if (there == 0) return;
        if (!ReadFile(h->output, piece, there < sizeof piece ? there : sizeof piece, &got, NULL) || !add(&h->unread, piece, got)) {
            shut(&h->output);
            shut(&h->input);
        }
    }
}

// The next line without its end. -1: none yet. -2: none ever again; the helper is forgotten then.
// A line that does not fit is dropped and counts as none.
int64_t td_win_helper_read(uint64_t id, uint8_t *out, size_t cap) {
    struct helper *h = find(id);
    if (h == NULL) return -2;
    push_unsent(h);
    pull_unread(h);
    const uint8_t *end = h->unread.len == 0 ? NULL : memchr(h->unread.data, '\n', h->unread.len);
    if (end == NULL) {
        if (h->output != NULL) return -1;
        forget(h);
        return -2;
    }
    size_t len = (size_t)(end - h->unread.data);
    bool fits = len <= cap;
    if (fits) memcpy(out, h->unread.data, len);
    drop_first(&h->unread, len + 1);
    return fits ? (int64_t)len : -1;
}

void td_win_helper_stop(uint64_t id) {
    struct helper *h = find(id);
    if (h == NULL) return;
    TerminateProcess(h->process, 1);
    forget(h);
}
