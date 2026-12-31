// Shifts the wall clock of one test process, so its pictures show a chosen day. CLOCK_SHIFT is in seconds.
#include <stdlib.h>
#include <sys/time.h>
#include <time.h>
#include <CoreFoundation/CoreFoundation.h>
static long shift(void) { static long s; static int done; if (!done) { const char *v = getenv("CLOCK_SHIFT"); s = v ? atol(v) : 0; done = 1; } return s; }
static int my_gettimeofday(struct timeval *t, void *z) { int r = gettimeofday(t, z); if (t) t->tv_sec += shift(); return r; }
static int my_clock_gettime(clockid_t c, struct timespec *t) { int r = clock_gettime(c, t); if (c == CLOCK_REALTIME) t->tv_sec += shift(); return r; }
static CFAbsoluteTime my_now(void) { return CFAbsoluteTimeGetCurrent() + shift(); }
static time_t my_time(time_t *p) { time_t t = time(0) + shift(); if (p) *p = t; return t; }
#define SWAP(a, b) __attribute__((used)) static struct { const void *n, *o; } _s_##b __attribute__((section("__DATA,__interpose"))) = { (const void *)a, (const void *)b };
SWAP(my_gettimeofday, gettimeofday) SWAP(my_clock_gettime, clock_gettime) SWAP(my_now, CFAbsoluteTimeGetCurrent) SWAP(my_time, time)
