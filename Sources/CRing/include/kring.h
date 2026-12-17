#ifndef KRING_H
#define KRING_H
#include <stdint.h>

/// One diagnostics event. Fixed size so the ring never allocates.
typedef struct {
    uint32_t kind;      // see DiagKind in Swift
    uint32_t device;    // device serial number within this app run
    uint64_t time;      // mach_absolute_time or ns
    double a, b, c, d;  // kind-specific values
    uint32_t i0, i1;
    uint16_t len;       // bytes used in `bytes`
    uint8_t bytes[190];
} KEvent;

typedef struct KRing KRing;

/// Lock-free single-producer / single-consumer ring. capacity is rounded up to a power of two.
KRing *kring_create(uint32_t capacity);
void kring_destroy(KRing *ring);
/// Producer side (HID thread). Returns 0 when full (event dropped), 1 on success.
int kring_push(KRing *ring, const KEvent *event);
/// Consumer side (main thread). Returns 0 when empty.
int kring_pop(KRing *ring, KEvent *out);
uint64_t kring_dropped(KRing *ring);

/// A lock-free flag shared between threads (tick coalescing).
typedef struct KFlag KFlag;
KFlag *kflag_create(void);
/// Sets the flag; returns its previous value.
int kflag_set(KFlag *flag);
void kflag_clear(KFlag *flag);

#endif
