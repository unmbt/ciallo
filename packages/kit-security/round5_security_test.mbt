///|
test "R5 TASK-08: validate_secret_strength, derive_session_key_checked, and password hasher presets" {
  // Strong 32-byte secret passes
  let strong = b"0123456789abcdef-strong-secret!!"
  @ciallo_security.validate_secret_strength(strong[:])
  let derived = @ciallo_security.derive_session_key_checked(strong[:])
  assert_eq(derived.expose().length(), 32)

  // Empty, too short, all-zero, and low-entropy secrets are rejected
  for
    bad in [
      b"",
      b"short-secret",
      Bytes::make(32, b'\x00'),
      Bytes::make(32, b'a'),
      b"abababababababababababababababab",
    ] {
    let rejected = try {
      @ciallo_security.validate_secret_strength(bad[:])
      false
    } catch {
      @ciallo_security.SecurityError::CryptoFailure(_) => true
      _ => false
    }
    assert_true(rejected)
  }

  // Presets have expected parameters and roundtrip with hash_password_auto
  let pbkdf2_default = @ciallo_security.Pbkdf2Hasher::Pbkdf2Hasher()
  assert_eq(pbkdf2_default.iterations, 100_000)
  assert_eq(@ciallo_security.Pbkdf2Hasher::owasp().iterations, 600_000)
  assert_eq(@ciallo_security.Pbkdf2Hasher::edge_worker().iterations, 100_000)

  let pbkdf2_test = @ciallo_security.Pbkdf2Hasher::testing()
  let h_pb = pbkdf2_test.hash_password_auto("pw123")
  assert_true(pbkdf2_test.verify_password("pw123", h_pb))
  // Legacy 10000-iteration hashes still verify cleanly under default Pbkdf2Hasher
  let legacy_pb = @ciallo_security.Pbkdf2Hasher::Pbkdf2Hasher(iterations=100)
  let h_legacy = legacy_pb.hash_password_auto("pw-legacy")
  assert_true(pbkdf2_default.verify_password("pw-legacy", h_legacy))

  let argon_default = @ciallo_security.Argon2idHasher::Argon2idHasher()
  assert_eq(argon_default.memory_kib, 4096)
  assert_eq(argon_default.iterations, 3)
  assert_eq(@ciallo_security.Argon2idHasher::owasp().memory_kib, 19_456)
  let argon_test = @ciallo_security.Argon2idHasher::testing()
  let h_ar = argon_test.hash_password_auto("pw123")
  assert_true(argon_test.verify_password("pw123", h_ar))
}

///|
test "R5 TASK-08: CsrfBundle rejects weak or short secret at build time" {
  let weak_app_failed = try {
    ignore(
      @core.App::App().use_bundle(
        @ciallo_security.CsrfBundle::CsrfBundle(
          options=@ciallo_security.CsrfOptions::CsrfOptions(secret=b"too-short"),
        ),
      ),
    )
    false
  } catch {
    @core.AppBuildError::InvalidGuardConfig(..) => true
    _ => false
  }
  assert_true(weak_app_failed)

  let zero_app_failed = try {
    ignore(
      @core.App::App().use_bundle(
        @ciallo_security.CsrfBundle::CsrfBundle(
          options=@ciallo_security.CsrfOptions::CsrfOptions(
            secret=Bytes::make(32, b'\x00'),
          ),
        ),
      ),
    )
    false
  } catch {
    @core.AppBuildError::InvalidGuardConfig(..) => true
    _ => false
  }
  assert_true(zero_app_failed)
}
