// The frame path's atomics: one counter each side of a one-writer, one-reader ring.
#ifndef CBUGKITTRACING_H
#define CBUGKITTRACING_H
#include <stdatomic.h>
#include <stdint.h>

typedef struct {
  _Atomic(uint64_t) value;
} bk_atomic_u64;

static inline void bk_atomic_init(bk_atomic_u64 *_Nonnull a) { atomic_init(&a->value, 0); }
static inline uint64_t bk_atomic_load(const bk_atomic_u64 *_Nonnull a) {
  return atomic_load_explicit(&((bk_atomic_u64 *)a)->value, memory_order_acquire);
}
static inline void bk_atomic_store(bk_atomic_u64 *_Nonnull a, uint64_t v) {
  atomic_store_explicit(&a->value, v, memory_order_release);
}
static inline void bk_atomic_add(bk_atomic_u64 *_Nonnull a, uint64_t v) {
  atomic_fetch_add_explicit(&a->value, v, memory_order_relaxed);
}
static inline uint64_t bk_atomic_take(bk_atomic_u64 *_Nonnull a) {
  return atomic_exchange_explicit(&a->value, 0, memory_order_acq_rel);
}
#endif
