///|
test "bench webstd/crypto SHA-256, HMAC, PBKDF2 midstate, and BLAKE2b" (
  b : @bench.T,
) {
  let payload_4k = Bytes::make(4096, b'\x61')
  let key = @utf8.encode("ciallo-hmac-secret-key-2026")
  let salt = @utf8.encode("ciallo-pbkdf2-salt")

  b.bench(name="crypto::sha256/4KiB", () => b.keep(sha256(payload_4k[:])))
  b.bench(name="crypto::hmac_sha256/4KiB", () => {
    b.keep(hmac_sha256(key=key[:], data=payload_4k[:]))
  })
  b.bench(name="crypto::pbkdf2_hmac_sha256/1000_iters", () => {
    let dk = pbkdf2_hmac_sha256(
      password=key[:],
      salt=salt[:],
      iterations=1000,
      dk_len=32,
    ) catch {
      _ => abort("pbkdf2 bench failed")
    }
    b.keep(dk)
  })
  b.bench(name="crypto::blake2b/4KiB", () => {
    let out = blake2b(payload_4k[:], out_len=32) catch {
      _ => abort("blake2b bench failed")
    }
    b.keep(out)
  })
}
