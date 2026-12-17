#include "kring.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct KRing {
    _Atomic uint64_t head;   // written by producer
    char pad1[56];
    _Atomic uint64_t tail;   // written by consumer
    char pad2[56];
    _Atomic uint64_t dropped;
    uint32_t mask;
    KEvent *slots;
};

KRing *kring_create(uint32_t capacity) {
    uint32_t cap = 1;
    while (cap < capacity) cap <<= 1;
    KRing *r = calloc(1, sizeof(KRing));
    if (!r) return NULL;
    r->slots = calloc(cap, sizeof(KEvent));
    if (!r->slots) { free(r); return NULL; }
    r->mask = cap - 1;
    return r;
}

void kring_destroy(KRing *r) {
    if (!r) return;
    free(r->slots);
    free(r);
}

int kring_push(KRing *r, const KEvent *e) {
    uint64_t head = atomic_load_explicit(&r->head, memory_order_relaxed);
    uint64_t tail = atomic_load_explicit(&r->tail, memory_order_acquire);
    if (head - tail > r->mask) {
        atomic_fetch_add_explicit(&r->dropped, 1, memory_order_relaxed);
        return 0;
    }
    memcpy(&r->slots[head & r->mask], e, sizeof(KEvent));
    atomic_store_explicit(&r->head, head + 1, memory_order_release);
    return 1;
}

int kring_pop(KRing *r, KEvent *out) {
    uint64_t tail = atomic_load_explicit(&r->tail, memory_order_relaxed);
    uint64_t head = atomic_load_explicit(&r->head, memory_order_acquire);
    if (tail == head) return 0;
    memcpy(out, &r->slots[tail & r->mask], sizeof(KEvent));
    atomic_store_explicit(&r->tail, tail + 1, memory_order_release);
    return 1;
}

uint64_t kring_dropped(KRing *r) {
    return atomic_load_explicit(&r->dropped, memory_order_relaxed);
}

struct KFlag { _Atomic int value; };

KFlag *kflag_create(void) { return calloc(1, sizeof(KFlag)); }
int kflag_set(KFlag *f) { return atomic_exchange_explicit(&f->value, 1, memory_order_acq_rel); }
void kflag_clear(KFlag *f) { atomic_store_explicit(&f->value, 0, memory_order_release); }
