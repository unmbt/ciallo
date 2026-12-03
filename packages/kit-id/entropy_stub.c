#define _CRT_RAND_S
#include <stdint.h>
#include <stdlib.h>

#ifdef _WIN32
uint64_t ciallo_id_random_u64(void) {
  unsigned int lo = 0;
  unsigned int hi = 0;
  if (rand_s(&lo) == 0 && rand_s(&hi) == 0) {
    uint64_t v = ((uint64_t)hi << 32) | (uint64_t)lo;
    return v == 0 ? 0x9e3779b97f4a7c15ULL : v;
  }
  return 0x9e3779b97f4a7c15ULL;
}
#else
#include <fcntl.h>
#include <unistd.h>

uint64_t ciallo_id_random_u64(void) {
  uint64_t v = 0;
  int fd = open("/dev/urandom", O_RDONLY);
  if (fd >= 0) {
    ssize_t n = read(fd, &v, sizeof(v));
    close(fd);
    if (n == (ssize_t)sizeof(v) && v != 0) {
      return v;
    }
  }
  return 0x9e3779b97f4a7c15ULL;
}
#endif
