#include <moonbit.h>
#include <stdint.h>
#include <stdlib.h>

#if defined(_WIN32)
#include <windows.h>
typedef BOOLEAN(WINAPI *ciallo_redis_rtl_gen_random_fn)(PVOID, ULONG);
static int ciallo_redis_fill_os_random(uint8_t *dst, int32_t len) {
  HMODULE h = LoadLibraryA("advapi32.dll");
  if (!h) return 0;
  ciallo_redis_rtl_gen_random_fn fn =
      (ciallo_redis_rtl_gen_random_fn)(void *)GetProcAddress(
          h, "SystemFunction036");
  int ok = (fn != NULL && fn((PVOID)dst, (ULONG)len) != 0) ? 1 : 0;
  FreeLibrary(h);
  return ok;
}
#elif defined(__APPLE__) || defined(__FreeBSD__) || defined(__OpenBSD__) || defined(__NetBSD__)
static int ciallo_redis_fill_os_random(uint8_t *dst, int32_t len) {
  arc4random_buf(dst, (size_t)len);
  return 1;
}
#else
#include <stdio.h>
#if defined(__linux__)
#include <sys/random.h>
#endif
static int ciallo_redis_fill_os_random(uint8_t *dst, int32_t len) {
#if defined(__linux__)
  int32_t off = 0;
  while (off < len) {
    ssize_t n = getrandom(dst + off, (size_t)(len - off), 0);
    if (n <= 0) break;
    off += (int32_t)n;
  }
  if (off == len) return 1;
#endif
  FILE *f = fopen("/dev/urandom", "rb");
  if (!f) return 0;
  size_t got = fread(dst, 1, (size_t)len, f);
  fclose(f);
  return got == (size_t)len ? 1 : 0;
}
#endif

MOONBIT_FFI_EXPORT
moonbit_bytes_t ciallo_redis_lock_random_bytes(int32_t len) {
  if (len <= 0) return moonbit_make_bytes(0, 0);
  moonbit_bytes_t out = moonbit_make_bytes(len, 0);
  if (!ciallo_redis_fill_os_random((uint8_t *)out, len)) {
    moonbit_decref(out);
    return moonbit_make_bytes(0, 0);
  }
  return out;
}
