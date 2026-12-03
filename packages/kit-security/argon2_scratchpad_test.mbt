///|
test "Argon2id scratchpad reuse produces deterministic multi-lane multi-pass PHC hashes" {
  let hasher = @ciallo_security.Argon2idHasher::Argon2idHasher(
    memory_kib=64,
    iterations=3,
    parallelism=2,
    tag_len=32,
  )
  let salt = b"0123456789abcdef"
  let encoded1 = hasher.hash_password("correct-horse-battery", salt=salt[:])
  let encoded2 = hasher.hash_password("correct-horse-battery", salt=salt[:])
  assert_eq(encoded1, encoded2)
  assert_true(encoded1.has_prefix("$argon2id$v=19$m=64,t=3,p=2$"))
  assert_true(hasher.verify_password("correct-horse-battery", encoded1))
  assert_false(hasher.verify_password("wrong-password", encoded1))
}
