///|
test "PasswordHasher::hash_password_auto generates distinct CSPRNG salts and verifies" {
  let counter : Ref[Int32] = { val: 1, }
  @ciallo_security.set_wasm_entropy_source(len => {
    let seed = counter.val
    counter.val = seed + 1
    Bytes::makei(len, i => ((seed * 31 + i * 17) & 0xFF).to_byte())
  })

  let argon = @ciallo_security.Argon2idHasher::Argon2idHasher(
    memory_kib=16,
    iterations=1,
  )
  let a1 = argon.hash_password_auto("hunter2!")
  let a2 = argon.hash_password_auto("hunter2!")
  assert_true(a1 != a2)
  assert_true(argon.verify_password("hunter2!", a1))
  assert_true(argon.verify_password("hunter2!", a2))
  assert_false(argon.verify_password("wrong", a1))

  let pbkdf2 = @ciallo_security.Pbkdf2Hasher::Pbkdf2Hasher(iterations=10)
  let p1 = pbkdf2.hash_password_auto("s3cr3t")
  let p2 = pbkdf2.hash_password_auto("s3cr3t")
  assert_true(p1 != p2)
  assert_true(pbkdf2.verify_password("s3cr3t", p1))
  assert_true(pbkdf2.verify_password("s3cr3t", p2))
  assert_false(pbkdf2.verify_password("wrong", p1))
}

///|
test "truncate_codepoints preserves Unicode surrogate pairs" {
  assert_eq(@ciallo_security.truncate_codepoints("hello", 5), "hello")
  assert_eq(
    @ciallo_security.truncate_codepoints("hello world", 5),
    "hello...[truncated]",
  )
  assert_eq(
    @ciallo_security.truncate_codepoints("A😀B🚀C", 3, suffix="…"),
    "A😀B…",
  )
  assert_eq(
    @ciallo_security.truncate_codepoints("𠀀𠀁𠀂", 2, suffix=""),
    "𠀀𠀁",
  )
  assert_eq(@ciallo_security.truncate_codepoints("unchanged", 0), "unchanged")
}

///|
test "JsonSanitizer redacts secrets, masks PII, enforces max_depth, and handles non-JSON/query" {
  let payload = @json.parse(
    "{\"password\":\"p1\",\"user_token\":\"t1\",\"auth\":\"Bearer abc.def\",\"phone\":\"13812345678\",\"email\":\"alice@example.com\",\"real_name\":\"张小明\",\"api_key\":12345,\"salt\":\"s\",\"salted\":\"ok\",\"nested\":{\"deep\":{\"secret\":\"x\",\"leaf\":\"v\"}},\"custom_pin\":\"9999\"}",
  )
  let sanitizer = @ciallo_security.JsonSanitizer::JsonSanitizer(max_depth=3, extra_redact_keys=[
    "custom-pin",
  ])
  let clean = sanitizer.sanitize_value(payload)
  guard clean is Object(m) else { fail("expected object") }
  assert_eq(m.get("password"), Some(Json::string("***")))
  assert_eq(m.get("user_token"), Some(Json::string("***")))
  assert_eq(m.get("auth"), Some(Json::string("Bearer ***")))
  assert_eq(m.get("phone"), Some(Json::string("138****5678")))
  assert_eq(m.get("email"), Some(Json::string("al***@example.com")))
  assert_eq(m.get("real_name"), Some(Json::string("张*明")))
  assert_eq(m.get("api_key"), Some(Json::string("***")))
  assert_eq(m.get("salt"), Some(Json::string("***")))
  assert_eq(m.get("salted"), Some(Json::string("ok")))
  assert_eq(m.get("custom_pin"), Some(Json::string("***")))
  guard m.get("nested") is Some(Object(nested)) else { fail("expected nested") }
  guard nested.get("deep") is Some(Object(deep)) else { fail("expected deep") }
  assert_eq(deep.get("secret"), Some(Json::string("***")))
  assert_eq(deep.get("leaf"), Some(Json::string("[truncated]")))

  // sanitize_json_text: JSON, non-JSON sensitive, non-JSON emoji truncation, blank
  assert_eq(@ciallo_security.sanitize_json_text("   "), "")
  let txt = @ciallo_security.sanitize_json_text(
    "{\"password\":\"abc\",\"ok\":1}",
  )
  assert_true(txt.contains("\"password\":\"***\""))
  assert_eq(
    @ciallo_security.sanitize_json_text("raw my_secret=123"),
    "[redacted non-json payload]",
  )
  assert_eq(
    @ciallo_security.sanitize_json_text("😀😁😂😃😄", max_len=2),
    "😀😁...[truncated]",
  )

  // sanitize_query_string
  assert_eq(@ciallo_security.sanitize_query_string(""), None)
  let q = @ciallo_security.sanitize_query_string(
    "?page=1&access_token=xyz&mobile=13900001234&flag",
  )
  guard q is Some(Object(qm)) else { fail("expected query object") }
  assert_eq(qm.get("page"), Some(Json::string("1")))
  assert_eq(qm.get("access_token"), Some(Json::string("***")))
  assert_eq(qm.get("mobile"), Some(Json::string("139****1234")))
  assert_eq(qm.get("flag"), Some(Json::string("")))
}
