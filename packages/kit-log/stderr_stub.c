#include <stdio.h>
#include <stdint.h>
#include <moonbit.h>

MOONBIT_FFI_EXPORT void ciallo_log_write_stderr(moonbit_bytes_t data, int32_t len) {
  if (data != NULL && len > 0) {
    fwrite((const void *)data, 1, (size_t)len, stderr);
  }
  fputc('\n', stderr);
  fflush(stderr);
}
