// Replaces the app with a newer one: checks the downloaded installer, holds on to it so that nobody can change it any
// more, and starts it. The installer waits until the app has ended; see packaging/windows/BloodFlow.iss.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <bcrypt.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

// Keep in step with src/win/shell/updates.blood.
enum { NEW_FINE, NEW_DAMAGED, NEW_NO_START };
enum { KEY_BYTES = 65, HALF = 32, PIECE = 1 << 18 };

static wchar_t *g_path = NULL; // Main thread, except while the check runs.
static HANDLE g_file = INVALID_HANDLE_VALUE;
static uint64_t g_bytes = 0;
static char g_sha256[65];
static volatile LONG g_problem = NEW_FINE;
static volatile LONG g_ended = 0;

static wchar_t *wide_from(const uint8_t *text, size_t len) {
    int units = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)text, (int)len, NULL, 0);
    wchar_t *out = units <= 0 ? NULL : calloc((size_t)units + 1, sizeof *out);
    if (out != NULL) MultiByteToWideChar(CP_UTF8, 0, (const char *)text, (int)len, out, units);
    return out;
}

// GetVersionEx tells programs without a manifest entry an older version.
void td_win_update_system(uint32_t *major, uint32_t *minor, uint32_t *build) {
    typedef LONG(WINAPI * Ask)(OSVERSIONINFOW *);
    OSVERSIONINFOW v = {.dwOSVersionInfoSize = sizeof v};
    HMODULE lib = GetModuleHandleW(L"ntdll.dll");
    Ask ask = lib == NULL ? NULL : (Ask)(void *)GetProcAddress(lib, "RtlGetVersion");
    if (ask != NULL) ask(&v);
    *major = v.dwMajorVersion;
    *minor = v.dwMinorVersion;
    *build = v.dwBuildNumber;
}

static wchar_t *own_folder(wchar_t *out, DWORD cap) {
    DWORD n = GetModuleFileNameW(NULL, out, cap);
    if (n == 0 || n >= cap) return NULL;
    wchar_t *slash = wcsrchr(out, L'\\');
    if (slash == NULL) return NULL;
    slash[1] = 0;
    return out;
}

// The installer leaves its uninstaller beside the app; the copy from the zip file has none.
bool td_win_update_is_installed(void) {
    wchar_t path[2048];
    if (own_folder(path, 2000) == NULL) return false;
    wcscat(path, L"unins000.exe");
    return GetFileAttributesW(path) != INVALID_FILE_ATTRIBUTES;
}

static bool digest(BCRYPT_ALG_HANDLE sha, const uint8_t *data, size_t len, uint8_t out[32]) {
    return BCryptHash(sha, NULL, 0, (PUCHAR)data, (ULONG)len, out, 32) == 0;
}

// `key` is a P-256 point, uncompressed; `signature` is r and s.
bool td_win_update_signed(const uint8_t *text, size_t text_len, const uint8_t *signature, size_t signature_len,
                          const uint8_t *key, size_t key_len) {
    if (key_len != KEY_BYTES || key[0] != 4 || signature_len != 2 * HALF) return false;
    struct { BCRYPT_ECCKEY_BLOB head; uint8_t point[2 * HALF]; } blob = {.head = {BCRYPT_ECDSA_PUBLIC_P256_MAGIC, HALF}};
    memcpy(blob.point, key + 1, sizeof blob.point);
    BCRYPT_ALG_HANDLE curve = NULL, sha = NULL;
    BCRYPT_KEY_HANDLE public_key = NULL;
    uint8_t sum[32], seal[2 * HALF];
    memcpy(seal, signature, sizeof seal);
    bool good = BCryptOpenAlgorithmProvider(&curve, BCRYPT_ECDSA_P256_ALGORITHM, NULL, 0) == 0 &&
                BCryptOpenAlgorithmProvider(&sha, BCRYPT_SHA256_ALGORITHM, NULL, 0) == 0 && digest(sha, text, text_len, sum) &&
                BCryptImportKeyPair(curve, NULL, BCRYPT_ECCPUBLIC_BLOB, &public_key, (PUCHAR)&blob, sizeof blob, 0) == 0 &&
                BCryptVerifySignature(public_key, NULL, sum, sizeof sum, seal, sizeof seal, 0) == 0;
    if (public_key != NULL) BCryptDestroyKey(public_key);
    if (sha != NULL) BCryptCloseAlgorithmProvider(sha, 0);
    if (curve != NULL) BCryptCloseAlgorithmProvider(curve, 0);
    return good;
}

// The open file keeps others from changing it from here to the end of this process.
static bool is_the_file(void) {
    BCRYPT_ALG_HANDLE sha = NULL;
    BCRYPT_HASH_HANDLE hash = NULL;
    LARGE_INTEGER size = {0};
    uint8_t *piece = malloc(PIECE), sum[32];
    DWORD got = 0;
    bool good = piece != NULL && GetFileSizeEx(g_file, &size) && (uint64_t)size.QuadPart == g_bytes &&
                BCryptOpenAlgorithmProvider(&sha, BCRYPT_SHA256_ALGORITHM, NULL, 0) == 0 &&
                BCryptCreateHash(sha, &hash, NULL, 0, NULL, 0, 0) == 0;
    while (good && (good = ReadFile(g_file, piece, PIECE, &got, NULL)) && got > 0) good = BCryptHashData(hash, piece, got, 0) == 0;
    good = good && BCryptFinishHash(hash, sum, sizeof sum, 0) == 0;
    for (int i = 0; good && i < 32; i++) {
        const char *digits = "0123456789abcdef";
        good = g_sha256[2 * i] == digits[sum[i] >> 4] && g_sha256[2 * i + 1] == digits[sum[i] & 15];
    }
    if (hash != NULL) BCryptDestroyHash(hash);
    if (sha != NULL) BCryptCloseAlgorithmProvider(sha, 0);
    free(piece);
    return good;
}

static void let_go(void) {
    if (g_file != INVALID_HANDLE_VALUE) CloseHandle(g_file);
    g_file = INVALID_HANDLE_VALUE;
}

static DWORD WINAPI look_over(void *unused) {
    (void)unused;
    g_file = CreateFileW(g_path, GENERIC_READ, FILE_SHARE_READ, NULL, OPEN_EXISTING, FILE_FLAG_SEQUENTIAL_SCAN, NULL);
    bool good = g_file != INVALID_HANDLE_VALUE && is_the_file();
    if (!good) let_go();
    InterlockedExchange(&g_problem, good ? NEW_FINE : NEW_DAMAGED);
    InterlockedExchange(&g_ended, 1);
    return 0;
}

void td_win_update_prepare(const uint8_t *file, size_t file_len, uint64_t bytes, const uint8_t *sha256, size_t sha256_len) {
    let_go();
    free(g_path);
    g_path = wide_from(file, file_len);
    g_bytes = bytes;
    memset(g_sha256, 0, sizeof g_sha256);
    if (sha256_len == 64) memcpy(g_sha256, sha256, 64);
    g_ended = 0;
    HANDLE thread = g_path == NULL ? NULL : CreateThread(NULL, 0, look_over, NULL, 0, NULL);
    if (thread != NULL) {
        CloseHandle(thread);
        return;
    }
    g_problem = NEW_NO_START;
    g_ended = 1;
}

bool td_win_update_prepared(uint32_t *problem) {
    if (InterlockedExchange(&g_ended, 0) == 0) return false;
    *problem = (uint32_t)g_problem;
    return true;
}

// The app must quit after true: the installer is waiting for that. It starts the app again, the old one if need be.
bool td_win_update_install(bool window) {
    if (g_file == INVALID_HANDLE_VALUE) return false;
    size_t units = 2 * wcslen(g_path) + 200;
    wchar_t *line = calloc(units, sizeof *line);
    if (line == NULL) return false;
    // The log lies beside the installer.
    _snwprintf(line, units - 1, L"\"%ls\" /VERYSILENT /SUPPRESSMSGBOXES /NORESTART /NOCANCEL /BLOODFLOWUPDATE=1 /LOG=\"%ls.log\"", g_path, g_path);
    SetEnvironmentVariableW(L"BLOODFLOW_REOPENED", window ? L"window" : L"quiet");
    STARTUPINFOW start = {.cb = sizeof start};
    PROCESS_INFORMATION made = {0};
    bool good = CreateProcessW(g_path, line, NULL, NULL, FALSE, CREATE_BREAKAWAY_FROM_JOB, NULL, NULL, &start, &made) ||
                CreateProcessW(g_path, line, NULL, NULL, FALSE, 0, NULL, NULL, &start, &made);
    free(line);
    if (good) {
        CloseHandle(made.hThread);
        CloseHandle(made.hProcess);
    }
    return good;
}

uint64_t td_win_idle_ms(void) {
    LASTINPUTINFO last = {.cbSize = sizeof last};
    return GetLastInputInfo(&last) ? (uint64_t)(DWORD)(GetTickCount() - last.dwTime) : 0;
}
