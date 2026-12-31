/*
 * Two process-wide words for the low-level hook callbacks.
 *
 * Why C: SetWindowsHookExW gives its callback no context pointer, and Blood has no mutable
 * globals, so a Blood callback has nowhere to find its state. Everything else is Blood.
 *
 * Written before the hook thread exists and afterwards only by that thread; the atomics cover
 * the hand-over at start and stop.
 */
#include <stdatomic.h>
#include <stdint.h>

static _Atomic uint64_t td_hook_cells[2];

uint64_t td_hook_cell_get(uint32_t slot) {
    return slot < 2 ? atomic_load(&td_hook_cells[slot]) : 0;
}

void td_hook_cell_set(uint32_t slot, uint64_t value) {
    if (slot < 2) {
        atomic_store(&td_hook_cells[slot], value);
    }
}
