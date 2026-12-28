// skipcore-check: run a job wide enough to land on every core (SM), have each
// block report where it ran, and fail unless exactly the masked pair is missing.
#include <dlfcn.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static const char PTX[] =
    ".version 7.0\n.target sm_80\n.address_size 64\n"
    ".visible .entry work(.param .u64 out, .param .u32 rounds) {\n"
    ".reg .u32 %r<10>; .reg .u64 %d<5>; .reg .pred %p<3>;\n"
    "mov.u32 %r1, %smid; mov.u32 %r2, %tid.x; ld.param.u32 %r3, [rounds]; mov.u32 %r4, 0; mov.u32 %r5, %r2;\n"
    "L: mul.lo.u32 %r5, %r5, 1664525; add.u32 %r5, %r5, 1013904223; shr.u32 %r7, %r5, 13; xor.b32 %r5, %r5, %r7;\n"
    "add.u32 %r4, %r4, 1; setp.lt.u32 %p1, %r4, %r3; @%p1 bra L;\n"
    "setp.ne.u32 %p2, %r2, 0; @%p2 ret;\n"
    "ld.param.u64 %d1, [out]; cvta.to.global.u64 %d2, %d1; mov.u32 %r6, %ctaid.x; mul.wide.u32 %d3, %r6, 8; add.u64 %d4, %d2, %d3;\n"
    "st.global.u32 [%d4], %r1; st.global.u32 [%d4+4], %r5; ret; }\n";

#define NEED(expr) do { int r_ = (expr); if (r_) { fprintf(stderr, "%s: error %d\n", #expr, r_); return 2; } } while (0)
#define FN(name, sym) int (*name)() = (int (*)())dlsym(l, sym); if (!name) { fprintf(stderr, "no %s\n", sym); return 2; }

int main(void) {
  void *l = dlopen("libcuda.so.1", RTLD_NOW);
  if (!l) l = dlopen("/run/opengl-driver/lib/libcuda.so.1", RTLD_NOW);
  if (!l) { fprintf(stderr, "%s\n", dlerror()); return 2; }
  FN(init, "cuInit") FN(devget, "cuDeviceGet") FN(attr, "cuDeviceGetAttribute") FN(name, "cuDeviceGetName")
  FN(retain, "cuDevicePrimaryCtxRetain") FN(current, "cuCtxSetCurrent") FN(load, "cuModuleLoadData")
  FN(getfn, "cuModuleGetFunction") FN(alloc, "cuMemAlloc_v2") FN(sync, "cuCtxSynchronize") FN(copy, "cuMemcpyDtoH_v2")
  int (*launch)(void *, unsigned, unsigned, unsigned, unsigned, unsigned, unsigned, unsigned, void *, void **, void **) = dlsym(l, "cuLaunchKernel");
  int dev, cores, bad = 0; char card[96]; void *ctx, *mod, *fn; uint64_t out;
  NEED(init(0)); NEED(devget(&dev, 0)); NEED(attr(&cores, 16, dev)); NEED(name(card, (int)sizeof card, dev));
  NEED(retain(&ctx, dev)); NEED(current(ctx)); NEED(load(&mod, PTX)); NEED(getfn(&fn, mod, "work"));
  if (cores > 256) return 2;
  unsigned blocks = cores * 24, rounds = 200000, seen[256] = {0}, *host = malloc(blocks * 8);
  NEED(alloc(&out, (size_t)blocks * 8));
  void *args[] = {&out, &rounds};
  for (int pass = 0; pass < 20; pass++) {
    NEED(launch(fn, blocks, 1, 1, 256, 1, 1, 0, 0, args, 0)); NEED(sync()); NEED(copy(host, out, (size_t)blocks * 8));
    for (unsigned b = 0; b < blocks; b++) { if (host[2 * b] < 256) seen[host[2 * b]]++; if (host[2 * b + 1] != host[1]) bad++; }
  }
  int used = 0, wrong = 0;
  printf("%s: %d cores, unused:", card, cores);
  for (int c = 0; c < cores; c++) {
    int want = !(((uint64_t)(SKIPCORE_MASK) >> (c / 2)) & 1);
    if (seen[c]) used++; else printf(" %d", c);
    wrong += want != !!seen[c];
  }
  printf("; used %d, wrong answers %d\n", used, bad);
  puts(wrong || bad ? "FAIL" : "OK: every core ran except the masked pair");
  return wrong || bad ? 1 : 0;
}
