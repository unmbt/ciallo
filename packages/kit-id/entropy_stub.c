#define _CRT_RAND_S
#include <stdint.h>
#include <stdlib.h>

#ifdef _WIN32
int32_t ciallo_id_random_fill(uint8_t* buf, int32_t len) {
  if (!buf || len < 0) return 0;
  int32_t off = 0;
  while (off < len) {
    unsigned int r = 0;
    if (rand_s(&r) != 0) return 0;
    for (int i = 0; i < 4 && off < len; i++) {
      buf[off++] = (uint8_t)((r >> (i * 8)) & 0xFF);
    }
  }
  return 1;
}
#else
#include <fcntl.h>
#include <unistd.h>
#include <errno.h>

int32_t ciallo_id_random_fill(uint8_t* buf, int32_t len) {
  if (!buf || len < 0) return 0;
  int fd = open("/dev/urandom", O_RDONLY);
  if (fd < 0) return 0;
  int32_t off = 0;
  while (off < len) {
    ssize_t n = read(fd, buf + off, (size_t)(len - off));
    if (n < 0) {
      if (errno == EINTR) continue;
      close(fd);
      return 0;
    }
    if (n == 0) {
      close(fd);
      return 0;
    }
    off += (int32_t)n;
  }
  close(fd);
  return 1;
}
#endif
