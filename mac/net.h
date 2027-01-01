// ../net/src/ffi.rs
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

/// Microseconds, bytes per microsecond.
typedef struct { double rtt, best_rtt, rate, budget, loss, queue, waiting, unsent, silent; bool up, sure; } TuxlightState;
typedef void (*TuxlightHeard)(void *context, uint8_t kind, uint32_t sid, const uint8_t *bytes, size_t count);

const void *tuxlight_call(const char *known, const char *keys, const char *relay, TuxlightHeard heard, void *context);
void tuxlight_say(const void *wire, uint8_t how, uint8_t kind, uint32_t sid, const uint8_t *bytes, size_t count);
void tuxlight_after_all(const void *wire);
TuxlightState tuxlight_state(const void *wire);
void tuxlight_trouble(const void *wire, uint8_t *text, size_t room);
void *tuxlight_slow(void); // slow.rs
size_t tuxlight_next(void *slow, bool near, int64_t away, double late, double way, uint64_t at, bool moves, size_t wish);
void tuxlight_slow_free(void *slow);
void tuxlight_close(const void *wire);
void tuxlight_free(const void *wire);
void tuxlight_forget(const void *wire);
bool tuxlight_relay(const char *path);
bool tuxlight_files(const char *path, const char *to);
