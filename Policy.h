#pragma once
#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

// Accept return PC or the corresponding call instruction, not a region.
static inline bool cbgAt(uintptr_t pc, uintptr_t base, uintptr_t ret) {
    return base && pc>=base && ((pc-base)==ret || (pc-base)==ret-4);
}
static inline bool cbgStack(const uintptr_t *pc, size_t n, uintptr_t sb, uintptr_t cb) {
    if (!pc || !sb || !cb || sb==cb || n<3 || n>64) return false;
    for (size_t i=0; i+2<n; i++) {
        if (!cbgAt(pc[i],sb,0xa1c38) || !cbgAt(pc[i+1],cb,0x2b17c)) continue;
        for (size_t j=i+2; j<n; j++) if (cbgAt(pc[j],cb,0x2ab48)) return true;
    }
    return false;
}
