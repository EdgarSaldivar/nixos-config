// Keep every CUDA launch off chosen core pairs (TPCs) of an NVIDIA card.
//
// This library is a dependency of the driver's own libcuda.so (./default.nix),
// so each process that loads CUDA loads it too. Loading does one thing: it
// names this file as CUDA's injection library. cuInit then calls
// InitializeInjection() below, which hooks the driver's launch callback and
// sets the "never use" bits in every job description on its way to the card.
//
// It fails closed: a process that cannot be masked ends instead of running.
//
// Method and constants: libsmctrl by Joshua Bakita (UNC Chapel Hill).
// Only symbols from old glibc may be used: containers load this file with
// their own libc (default.nix checks it).
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#ifndef SKIPCORE_MASK
#error "SKIPCORE_MASK: one bit per TPC, 1 = never use it"
#endif
#ifndef SKIPCORE_SELF
#error "SKIPCORE_SELF: the installed path of this library"
#endif

// Resolved from the libcuda.so this library was loaded for. Weak, because the
// environment variable is inherited: an OpenCL child process loads this file
// too, has no libcuda, and cannot be masked.
extern int cuGetExportTable(const void **table, const void *id) __attribute__((weak));

static const unsigned char CALLBACKS[16] = {0x2c, 0x8e, 0x0a, 0xd8, 0x07, 0x10, 0xab, 0x4e,
                                            0x90, 0xdd, 0x54, 0x71, 0x9f, 0xe5, 0xf7, 0x4b};
static unsigned long masked;

static void refuse(const char *why, long n) {
  fprintf(stderr, "skipcore: %s (%ld); not running on a card with a bad core\n", why, n);
  _exit(3);
}

static void on_launch(void *user, int domain, int id, const void *in) {
  (void)user; (void)domain; (void)id;
  if (*(const uint32_t *)in < 0x28) refuse("unknown launch record", *(const uint32_t *)in);
  char *job = ((char *const *)in)[4];
  if (!job) refuse("launch without a job description", 0);
  unsigned version = (unsigned char)job[72]; // Ampere: 0x30
  if (version < 0x16 || version >= 0x40) refuse("unknown job description version", version);
  *(uint32_t *)(job + 84) |= (uint32_t)(SKIPCORE_MASK);
  *(uint32_t *)(job + 88) |= (uint32_t)((uint64_t)(SKIPCORE_MASK) >> 32);
  __atomic_add_fetch(&masked, 1, __ATOMIC_RELAXED);
}

static void report(void) {
  fprintf(stderr, "skipcore: %lu launches masked with %#llx\n", masked, (unsigned long long)(SKIPCORE_MASK));
}

int InitializeInjection(void) {
  static int done;
  if (__atomic_exchange_n(&done, 1, __ATOMIC_SEQ_CST)) return 1;
  if (!cuGetExportTable) refuse("loaded without CUDA (OpenCL?), which cannot be masked", 0);
  const uintptr_t *t = 0;
  int r = cuGetExportTable((const void **)&t, CALLBACKS);
  if (r || !t) refuse("no callback table in this driver", r);
  int (*subscribe)(uint32_t *, void (*)(void *, int, int, const void *), void *) = (void *)t[3];
  int (*enable)(uint32_t, uint32_t, int, int) = (void *)t[6];
  uint32_t handle;
  if ((r = subscribe(&handle, on_launch, 0))) refuse("could not subscribe to launches", r);
  if ((r = enable(1, handle, 0xb, 1))) refuse("could not enable the launch callback", r);
  if (getenv("SKIPCORE_REPORT")) atexit(report);
  return 1;
}

__attribute__((constructor)) static void name_injection(void) {
  const char *other = getenv("CUDA_INJECTION64_PATH");
  if (other && strcmp(other, SKIPCORE_SELF))
    fprintf(stderr, "skipcore: replacing CUDA_INJECTION64_PATH=%s; the core mask comes first\n", other);
  if (setenv("CUDA_INJECTION64_PATH", SKIPCORE_SELF, 1)) refuse("could not name the injection library", 0);
}
