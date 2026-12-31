// What this computer has: a connection that may cost money, space on the disk, memory.
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>

// Whether the connection costs money. Only newer systems can tell; the others count as free.
bool td_win_is_metered(void) {
    struct { int level, cost; BOOLEAN near_limit, over_limit, roaming; } hint = {0};
    HMODULE lib = LoadLibraryExW(L"iphlpapi.dll", NULL, LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (lib == NULL) return false;
    typedef DWORD(WINAPI * Ask)(void *);
    Ask ask = (Ask)(void *)GetProcAddress(lib, "GetNetworkConnectivityHint");
    bool metered = ask != NULL && ask(&hint) == 0 && (hint.cost == 2 || hint.cost == 3 || hint.roaming);
    FreeLibrary(lib);
    return metered;
}

static wchar_t *wide_from(const uint8_t *text, size_t len) {
    int units = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, (const char *)text, (int)len, NULL, 0);
    wchar_t *out = units <= 0 ? NULL : calloc((size_t)units + 1, sizeof *out);
    if (out != NULL) MultiByteToWideChar(CP_UTF8, 0, (const char *)text, (int)len, out, units);
    return out;
}

uint64_t td_win_free_space(const uint8_t *dir, size_t len) {
    wchar_t *path = wide_from(dir, len);
    ULARGE_INTEGER free_bytes = {0};
    if (path == NULL || !GetDiskFreeSpaceExW(path, &free_bytes, NULL, NULL)) free_bytes.QuadPart = 0;
    free(path);
    return free_bytes.QuadPart;
}

uint64_t td_win_memory(void) {
    MEMORYSTATUSEX s = {.dwLength = sizeof s};
    return GlobalMemoryStatusEx(&s) ? s.ullTotalPhys : 0;
}
