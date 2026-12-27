#define _CRT_RAND_S
#include <errno.h>
#include <stdint.h>
#include <stdlib.h>

#ifdef _WIN32
int32_t ciallo_wintertc_random_fill(uint8_t *buf, int32_t len) {
  if (!buf || len < 0) {
    return 0;
  }
  int32_t offset = 0;
  while (offset < len) {
    unsigned int r = 0;
    if (rand_s(&r) != 0) {
      return 0;
    }
    for (int i = 0; i < 4 && offset < len; i++) {
      buf[offset++] = (uint8_t)((r >> (i * 8)) & 0xFFU);
    }
  }
  return 1;
}
#else
#include <fcntl.h>
#include <unistd.h>

int32_t ciallo_wintertc_random_fill(uint8_t *buf, int32_t len) {
  if (!buf || len < 0) {
    return 0;
  }
  int flags = O_RDONLY;
#ifdef O_CLOEXEC
  flags |= O_CLOEXEC;
#endif
  int fd = open("/dev/urandom", flags);
  if (fd < 0) {
    return 0;
  }
  int32_t offset = 0;
  while (offset < len) {
    ssize_t n = read(fd, buf + offset, (size_t)(len - offset));
    if (n < 0) {
      if (errno == EINTR) {
        continue;
      }
      close(fd);
      return 0;
    }
    if (n == 0) {
      close(fd);
      return 0;
    }
    offset += (int32_t)n;
  }
  close(fd);
  return 1;
}
#endif
