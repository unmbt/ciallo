///|
fn sec_hex_to_bytes(hex : String) -> Bytes {
  let out : Array[Byte] = []
  let len = hex.length()
  let mut i = 0
  while i + 1 < len {
    let hi = hex.code_unit_at(i).to_int()
    let lo = hex.code_unit_at(i + 1).to_int()
    let hv = if hi >= 48 && hi <= 57 {
      hi - 48
    } else if hi >= 97 && hi <= 102 {
      hi - 87
    } else {
      hi - 55
    }
    let lv = if lo >= 48 && lo <= 57 {
      lo - 48
    } else if lo >= 97 && lo <= 102 {
      lo - 87
    } else {
      lo - 55
    }
    out.push(((hv << 4) | lv).to_byte())
    i = i + 2
  }
  Bytes::from_array(out)
}

///|
test "RFC 8032 Ed25519 official test vectors and JWT EdDSA / ES256 / RS256 + aud array" {
  // 1. RFC 8032 Section 7.1 TEST 1 (empty message)
  let seed1 = sec_hex_to_bytes(
    "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
  )
  let expected_pub1 = "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a"
  let expected_sig1 = "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b"
  let pub1 = @ciallo_security.ed25519_public_key_from_seed(seed1[:])
  assert_eq(@crypto.bytes_to_hex(pub1[:]), expected_pub1)
  let sig1 = @ciallo_security.ed25519_sign(seed=seed1[:], message=b""[:])
  assert_eq(@crypto.bytes_to_hex(sig1[:]), expected_sig1)
  assert_true(
    @ciallo_security.ed25519_verify(
      public_key=pub1[:],
      message=b""[:],
      signature=sig1[:],
    ),
  )
  assert_false(
    @ciallo_security.ed25519_verify(
      public_key=pub1[:],
      message=b"x"[:],
      signature=sig1[:],
    ),
  )

  // 2. EdDSA JWT with array `aud`
  let claims = @ciallo_security.JwtClaims::JwtClaims(
    sub="oidc-user-1",
    iss="https://auth.ciallo.dev",
    audiences=["api", "dashboard"],
    exp=5000L,
    roles=["admin"],
  )
  let ed_tok = @ciallo_security.sign_jwt_eddsa(
    claims,
    seed=seed1[:],
    kid="ed-key-1",
  )
  let ed_jwk = @ciallo_security.Jwk::ed25519(kid="ed-key-1", x=pub1)
  let ed_verified = @ciallo_security.verify_jwt_with_jwk(
    ed_tok[:],
    jwk=ed_jwk,
    now_secs=2000L,
    issuer="https://auth.ciallo.dev",
    audience="dashboard",
  )
  assert_eq(ed_verified.sub, Some("oidc-user-1"))
  assert_true(ed_verified.has_audience("api"))
  assert_true(ed_verified.has_audience("dashboard"))

  // 3. ES256 (ECDSA P-256) JWT sign + verify
  let priv_d = sec_hex_to_bytes(
    "c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721",
  )
  let nonce_k = sec_hex_to_bytes(
    "a6e3c57dd01abe90086538398355dd4c3b17aa873382b0f24d6129493d8aad60",
  )
  let (ec_x, ec_y) = @ciallo_security.es256_public_key_from_private(priv_d[:])
  let es_tok = @ciallo_security.sign_jwt_es256(
    claims,
    priv_d=priv_d[:],
    nonce_k=nonce_k[:],
    kid="ec-key-1",
  )
  let es_jwk = @ciallo_security.Jwk::es256(kid="ec-key-1", x=ec_x, y=ec_y)
  let es_verified = @ciallo_security.verify_jwt_with_jwk(
    es_tok[:],
    jwk=es_jwk,
    now_secs=2000L,
    audience="api",
  )
  assert_eq(es_verified.sub, Some("oidc-user-1"))

  // 4. RS256 (real 2048-bit RSA JWK test key) sign + verify + weak-key rejection
  let n_bytes = @crypto.base64url_decode(
    "vDjAxH_M64vhid8ffrPmUGwnWt065ZqLmtc2JPdsftD_9G99OG_yw2zRqj3VmvkjpyUB3YZUwHLny8xnj6SHn23ccfrVi3Jwxz4GnGCuV38hmT58FpH9_nPw5vlWQIyEXEDeINV2kRw7yLZLGTCfJ2fSdqA22wR2cYX_ERHdtMIdu1zSAcXMaIrE6dTW147rKbXWShWQ6qiSBiDhe3cGcaZIOYgnPNDUmeo9lwpj1uLt98n-sdBnLAaTUvozcTaCuY4QRFapOeUvRumhVQJ4MvFG2CRkvXZdTARIUAbxCjHaiJfXDLSKXTe6ofeWjLF__KHgPEboeeoRZj8zW5E-sQ"[:],
  )
  let e_bytes = @crypto.base64url_decode("AQAB"[:])
  let d_bytes = @crypto.base64url_decode(
    "HmbGUBbaaQNXgxbsdeEl5sCJXMZWAIcFXJW9U5w5RISKixdE8Qw3-HPHq8lACr-KEDHMitTrNIh6wzK5WXy4QTqT_D8JJfRunef5VmHRVyWcLi3nChg7n9FnTE9irJtlt6bsmf4QoCCg0WsMVz3AvzMoTevT4G1omi6MA9xQZKUczOTdRmM465xAbgZX5E9PkB_z1P67HnZsAw0yx6KBafrCCUaRgW7FZCWe-HOXJbvFogy7CGR2ZIvwgVy8XZJ5sJH4GGvkE7VXbfuBv2evjqUUq6D1KpTe7fhNSMc9lkPc51bNy3Omc6F5YZtTimaoz-t5De_8ANoWR1AojQXJdw"[:],
  )
  let rs_tok = @ciallo_security.sign_jwt_rs256(
    claims,
    modulus_n=n_bytes[:],
    private_d=d_bytes[:],
    kid="rsa-key-1",
  )
  let rs_jwk = @ciallo_security.Jwk::rs256(
    kid="rsa-key-1",
    n=n_bytes,
    e=e_bytes,
  )
  let rs_verified = @ciallo_security.verify_jwt_with_jwk(
    rs_tok[:],
    jwk=rs_jwk,
    now_secs=2000L,
    audience="api",
  )
  assert_eq(rs_verified.sub, Some("oidc-user-1"))

  // Ed25519 small-order public key (identity point 0x01, 0x00...) must be rejected
  let small_order_pk : FixedArray[Byte] = FixedArray::make(32, b'\x00')
  small_order_pk[0] = b'\x01'
  let small_order_sig : FixedArray[Byte] = FixedArray::make(64, b'\x00')
  small_order_sig[0] = b'\x01'
  assert_false(
    @ciallo_security.ed25519_verify(
      public_key=Bytes::from_array(small_order_pk)[:],
      message=b"forge"[:],
      signature=Bytes::from_array(small_order_sig)[:],
    ),
  )

  // RFC 7519 §4.1.4 strict expiration: now == exp MUST be rejected
  let mut exact_exp_rejected = false
  ignore(
    @ciallo_security.verify_jwt_with_jwk(
      ed_tok[:],
      jwk=ed_jwk,
      now_secs=5000L,
      audience="api",
    ),
  ) catch {
    @ciallo_security.SecurityError::TokenExpired(..) =>
      exact_exp_rejected = true
    _ => ()
  }
  assert_true(exact_exp_rejected)

  // JWK with use="enc" must be rejected for signature verification
  let enc_jwk : @ciallo_security.Jwk = { ..ed_jwk, use_: Some("enc"), }
  let mut enc_jwk_rejected = false
  ignore(
    @ciallo_security.verify_jwt_with_jwk(ed_tok[:], jwk=enc_jwk, now_secs=2000L),
  ) catch {
    @ciallo_security.SecurityError::MalformedToken(_) => enc_jwk_rejected = true
    _ => ()
  }
  assert_true(enc_jwk_rejected)

  // Alg confusion: HS256 token verified against Ed25519 JWK must fail
  let hs_tok = @ciallo_security.sign_jwt_hs256(claims, secret=pub1[:])
  let mut confused_rejected = false
  ignore(
    @ciallo_security.verify_jwt_with_jwk(hs_tok[:], jwk=ed_jwk, now_secs=2000L),
  ) catch {
    @ciallo_security.SecurityError::MalformedToken(_) =>
      confused_rejected = true
    _ => ()
  }
  assert_true(confused_rejected)

  // Fractional exp claim must be rejected
  let mut bad_exp = false
  ignore(
    @ciallo_security.JwtClaims::from_json_value(
      @json.parse("{\"sub\":\"x\",\"exp\":123.5}"),
    ),
  ) catch {
    @ciallo_security.SecurityError::MalformedToken(_) => bad_exp = true
    _ => ()
  }
  assert_true(bad_exp)
}

///|
async test "JwksVerifier deduplicates concurrent fetches with SingleFlight and rotates keys with cooldown" {
  let seed_v1 = sec_hex_to_bytes(
    "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
  )
  let seed_v2 = sec_hex_to_bytes(
    "4ccd089b28ff96da9db6c346ec114e0f5b8a319f35aba624da8cf6ed4fb8a6fb",
  )
  let pub_v1 = @ciallo_security.ed25519_public_key_from_seed(seed_v1[:])
  let pub_v2 = @ciallo_security.ed25519_public_key_from_seed(seed_v2[:])

  let fetch_count : Ref[Int32] = { val: 0, }
  let rotated : Ref[Bool] = { val: false, }
  let clock = @runtime.FixedClock::FixedClock(start_micros=1_000_000_000L) // 1000s
  let mock_http = @runtime.MockHttpClient::MockHttpClient(_req => {
    fetch_count.val = fetch_count.val + 1
    @async.pause()
    let keys = if rotated.val {
      [
        @ciallo_security.Jwk::ed25519(kid="k1", x=pub_v1),
        @ciallo_security.Jwk::ed25519(kid="k2", x=pub_v2),
      ]
    } else {
      [@ciallo_security.Jwk::ed25519(kid="k1", x=pub_v1)]
    }
    let jwks = @ciallo_security.JwkSet::JwkSet(keys~)
    @http.Response::json(jwks.to_json())
  })

  let verifier = @ciallo_security.JwksVerifier::JwksVerifier(
    jwks_url="https://idp.example/.well-known/jwks.json",
    http_client=mock_http,
    clock~,
    cache_ttl_ms=300_000L,
    min_refresh_interval_ms=30_000L,
  )

  let tok1 = @ciallo_security.sign_jwt_eddsa(
    @ciallo_security.JwtClaims::JwtClaims(
      sub="user-1",
      audiences=["web", "api"],
      exp=5000L,
      roles=["member"],
    ),
    seed=seed_v1[:],
    kid="k1",
  )

  // Concurrent verifications coalesce into a single JWKS fetch via SingleFlight
  @async.with_task_group(group => {
    let t1 = group.spawn(() => verifier.verify(tok1[:], audience="api"))
    let t2 = group.spawn(() => verifier.verify(tok1[:], audience="web"))
    assert_eq(t1.wait().sub, Some("user-1"))
    assert_eq(t2.wait().sub, Some("user-1"))
  })
  assert_eq(fetch_count.val, 1)

  // Rotate provider to add k2; within 30s cooldown, refresh is throttled (anti-stampede)
  rotated.val = true
  let tok2 = @ciallo_security.sign_jwt_eddsa(
    @ciallo_security.JwtClaims::JwtClaims(sub="user-2", exp=5000L),
    seed=seed_v2[:],
    kid="k2",
  )
  let mut throttled_unknown = false
  ignore(verifier.verify(tok2[:])) catch {
    @ciallo_security.SecurityError::UnknownKeyId("k2") =>
      throttled_unknown = true
    _ => ()
  }
  assert_true(throttled_unknown)
  assert_eq(fetch_count.val, 1)

  // Advance clock past 30s cooldown -> unknown kid triggers automatic refresh and succeeds!
  clock.advance(31_000_000L)
  let verified2 = verifier.verify(tok2[:])
  assert_eq(verified2.sub, Some("user-2"))
  assert_eq(fetch_count.val, 2)

  // Mount jwks_auth_guard on an App
  let app = @core.App::App().guard_group(
    prefix="/oidc",
    before_handle=[@ciallo_security.jwks_auth_guard(verifier~)],
    sub => {
      ignore(
        sub.get("/me", ctx => {
          let p = ctx.require(@ciallo_security.principal_key)
          ctx.text_response(p.subject)
        }),
      )
    },
  )
  let r_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/oidc/me",
      headers=@http.Headers::Headers(entries=[
        ("authorization", "Bearer \{tok2}"),
      ]),
    ),
  )
  assert_eq(r_ok.status, 200)
  assert_eq(r_ok.body.read_all_text(), "user-2")
}

///|
async test "CsrfBundle enforces Fetch Metadata Sec-Fetch-Site, signed __Host-csrf, form _csrf, and missing Origin" {
  let csrf_secret = b"csrf-hmac-signing-secret-key-32b"
  let app = @core.App::App()
    .use_bundle(
      @ciallo_security.CsrfBundle::CsrfBundle(
        options=@ciallo_security.CsrfOptions::CsrfOptions(
          cookie_name="__Host-csrf",
          allowed_origins=["https://app.ciallo.dev"],
          secret=csrf_secret,
          session_cookie_name="__Host-session",
        ),
      ),
    )
    .post("/submit", ctx => {
      let body_txt = ctx.text()
      ctx.text_response("ok:\{body_txt}")
    })

  // 1. Layer 1: Sec-Fetch-Site: cross-site -> immediate 403 + Vary: Sec-Fetch-Site
  let r_cross = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/submit",
      headers=@http.Headers::Headers(entries=[
        ("sec-fetch-site", "cross-site"),
        ("origin", "https://evil.example"),
      ]),
    ),
  )
  assert_eq(r_cross.status, 403)
  assert_eq(r_cross.headers.get("vary"), Some("Sec-Fetch-Site"))

  // 2. Layer 1: Sec-Fetch-Site: same-origin + matching Origin -> allowed without X-CSRF-Token
  let r_same = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/submit",
      headers=@http.Headers::Headers(entries=[
        ("sec-fetch-site", "same-origin"),
        ("origin", "https://app.ciallo.dev"),
      ]),
      body=@http.Body::Text("action=save"),
    ),
  )
  assert_eq(r_same.status, 200)
  assert_eq(r_same.body.read_all_text(), "ok:action=save")

  // 2b. Sec-Fetch-Site: none or same-origin WITHOUT Origin MUST NOT bypass CSRF check
  let r_none_no_org = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/submit",
      headers=@http.Headers::Headers(entries=[("sec-fetch-site", "none")]),
    ),
  )
  assert_eq(r_none_no_org.status, 403)

  let r_same_no_org = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/submit",
      headers=@http.Headers::Headers(entries=[("sec-fetch-site", "same-origin")]),
    ),
  )
  assert_eq(r_same_no_org.status, 403)

  // 3. Missing Origin header when allowed_origins configured -> 403 (no bypass!)
  let tok = @ciallo_security.issue_csrf_token(
    secret=csrf_secret[:],
    nonce="n123",
    session_id="sess-abc",
  )
  let r_no_origin = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/submit",
      headers=@http.Headers::Headers(entries=[
        ("cookie", "__Host-session=sess-abc; __Host-csrf=\{tok}"),
        ("x-csrf-token", tok),
      ]),
    ),
  )
  assert_eq(r_no_origin.status, 403)

  // 4. Layer 2: Form-encoded `_csrf` field + signed `__Host-csrf` cookie bound to session
  let form = @http.FormData::FormData()
  form.append_text("_csrf", tok)
  form.append_text("title", "hello")
  let encoded_form = form.encode_urlencoded()
  let r_form = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/submit",
      headers=@http.Headers::Headers(entries=[
        ("origin", "https://app.ciallo.dev"),
        ("content-type", "application/x-www-form-urlencoded"),
        ("cookie", "__Host-session=sess-abc; __Host-csrf=\{tok}"),
      ]),
      body=@http.Body::Text(encoded_form),
    ),
  )
  assert_eq(r_form.status, 200)
  assert_true(r_form.body.read_all_text().contains("title=hello"))

  // 5. Subdomain cookie tossing: token signed for sess-abc fails when session is sess-other
  let r_tossed = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/submit",
      headers=@http.Headers::Headers(entries=[
        ("origin", "https://app.ciallo.dev"),
        ("cookie", "__Host-session=sess-other; __Host-csrf=\{tok}"),
        ("x-csrf-token", tok),
      ]),
    ),
  )
  assert_eq(r_tossed.status, 403)
}

///|
async test "SessionBundle encrypts __Host-session with ChaCha20-Poly1305 and rotates keys cleanly" {
  let old_key = @config.Secret::Secret(Bytes::make(32, b'\x11'))
  let new_key = @config.Secret::Secret(Bytes::make(32, b'\x22'))
  let clock = @runtime.FixedClock::FixedClock(start_micros=1_000_000_000L) // 1000s
  let nonce_seq : Ref[Int32] = { val: 1, }
  let next_nonce = () => {
    let n = nonce_seq.val
    nonce_seq.val = n + 1
    Bytes::make(12, n.to_byte())
  }

  let app_v1 = @core.App::App()
    .use_bundle(
      @ciallo_security.SessionBundle::SessionBundle(
        options=@ciallo_security.SessionOptions::SessionOptions(
          keys=[old_key],
          clock~,
          nonce_generator=next_nonce,
        ),
      ),
    )
    .post("/login", ctx => {
      let sess = ctx.require(@ciallo_security.session_key)
      sess.set_string("uid", "u-42")
      ctx.text_response("logged-in")
    })

  let login_resp = app_v1.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/login",
    ),
  )
  assert_eq(login_resp.status, 200)
  assert_eq(login_resp.cookies.length(), 1)
  let sess_cookie = login_resp.cookies[0]
  assert_eq(sess_cookie.name, "__Host-session")
  assert_true(sess_cookie.secure)
  assert_true(sess_cookie.http_only)
  assert_eq(sess_cookie.path, Some("/"))
  assert_true(sess_cookie.value.has_prefix("v1."))

  // Rotate to [new_key, old_key]: decrypts old_key cookie and re-encrypts on write
  let app_v2 = @core.App::App()
    .use_bundle(
      @ciallo_security.SessionBundle::SessionBundle(
        options=@ciallo_security.SessionOptions::SessionOptions(
          keys=[new_key, old_key],
          clock~,
          nonce_generator=next_nonce,
        ),
      ),
    )
    .get("/me", ctx => {
      let sess = ctx.require(@ciallo_security.session_key)
      ctx.text_response(sess.get_string("uid").unwrap_or("anon"))
    })
    .post("/logout", ctx => {
      let sess = ctx.require(@ciallo_security.session_key)
      sess.destroy()
      ctx.text_response("bye")
    })

  let me_resp = app_v2.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://app.ciallo.dev/me",
      headers=@http.Headers::Headers(entries=[
        ("cookie", "__Host-session=\{sess_cookie.value}"),
      ]),
    ),
  )
  assert_eq(me_resp.status, 200)
  assert_eq(me_resp.body.read_all_text(), "u-42")
  assert_eq(me_resp.cookies.length(), 0) // untouched session does not rewrite Set-Cookie

  // Destroy clears cookie
  let logout_resp = app_v2.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/logout",
      headers=@http.Headers::Headers(entries=[
        ("cookie", "__Host-session=\{sess_cookie.value}"),
      ]),
    ),
  )
  assert_eq(logout_resp.cookies.length(), 1)
  assert_eq(logout_resp.cookies[0].max_age, Some(0L))

  // Tampered cookie safely yields anonymous session
  let tampered = app_v2.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="https://app.ciallo.dev/me",
      headers=@http.Headers::Headers(entries=[
        ("cookie", "__Host-session=v1.tampered_garbage_value"),
      ]),
    ),
  )
  assert_eq(tampered.body.read_all_text(), "anon")
}

///|
test "JWT exp/nbf leeway checks resist Int64 signed subtraction wraparound" {
  let secret = b"overflow-test-secret-key-0123456789"
  let expired_tok = @ciallo_security.sign_jwt_hs256(
    @ciallo_security.JwtClaims::JwtClaims(sub="u1", exp=-1L),
    secret=secret[:],
  )
  let res_exp = Some(
    @ciallo_security.verify_jwt_hs256(
      expired_tok,
      secret=secret[:],
      now_secs=9223372036854775807L,
      leeway_secs=0L,
    ),
  ) catch {
    _ => None
  }
  assert_true(res_exp is None)

  let future_tok = @ciallo_security.sign_jwt_hs256(
    @ciallo_security.JwtClaims::JwtClaims(sub="u1", nbf=1L),
    secret=secret[:],
  )
  let res_nbf = Some(
    @ciallo_security.verify_jwt_hs256(
      future_tok,
      secret=secret[:],
      now_secs=-9223372036854775808L,
      leeway_secs=0L,
    ),
  ) catch {
    _ => None
  }
  assert_true(res_nbf is None)
}

///|
fn make_counting_multipart_stream(
  chunks : Array[Bytes],
  reads : Ref[Int32],
) -> @http.Body {
  let idx = Ref(0)
  @http.Body::Stream(
    @http.ByteStream::ByteStream(next_chunk=() => {
      if idx.val >= chunks.length() {
        None
      } else {
        let c = chunks[idx.val]
        idx.val = idx.val + 1
        reads.val = reads.val + 1
        Some(c)
      }
    }),
  )
}

///|
async test "PERF-05: CsrfBundle preserves streaming multipart uploads without buffering ctx.bytes()" {
  let csrf_secret = b"csrf-multipart-stream-secret-32b"
  let tok = @ciallo_security.issue_csrf_token(
    secret=csrf_secret[:],
    nonce="mp1",
  )
  let chunks_before_handler = Ref(-1)
  let app = @core.App::App()
    .use_bundle(
      @ciallo_security.CsrfBundle::CsrfBundle(
        options=@ciallo_security.CsrfOptions::CsrfOptions(
          cookie_name="__Host-csrf",
          secret=csrf_secret,
        ),
      ),
    )
    .post("/upload", ctx => {
      let reader = ctx.multipart_reader()
      let names : Array[String] = []
      while true {
        match reader.next_part() {
          None => break
          Some(part) => {
            let text = part.read_all_text()
            names.push("\{part.name}=\{text}")
          }
        }
      }
      ctx.text_response(names.join(","))
    })

  let mp_chunks : Array[Bytes] = [
    b"--b1\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.txt\"\r\nContent-Type: text/plain\r\n\r\n",
    b"hello-stream-world", b"\r\n--b1--\r\n",
  ]

  // 1. Default mode with X-CSRF-Token header: Stage 4 MUST NOT touch the stream; handler streams via multipart_reader
  let reads1 = Ref(0)
  let app1 = @core.App::App()
    .use_bundle(
      @ciallo_security.CsrfBundle::CsrfBundle(
        options=@ciallo_security.CsrfOptions::CsrfOptions(
          cookie_name="__Host-csrf",
          secret=csrf_secret,
        ),
      ),
    )
    .post("/upload", ctx => {
      chunks_before_handler.val = reads1.val
      let reader = ctx.multipart_reader()
      let parts : Array[String] = []
      while true {
        match reader.next_part() {
          None => break
          Some(part) => parts.push("\{part.name}=\{part.read_all_text()}")
        }
      }
      ctx.text_response(parts.join(","))
    })
  let r1 = app1.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/upload",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "multipart/form-data; boundary=b1"),
        ("cookie", "__Host-csrf=\{tok}"),
        ("x-csrf-token", tok),
      ]),
      body=make_counting_multipart_stream(mp_chunks, reads1),
    ),
  )
  assert_eq(r1.status, 200)
  assert_eq(chunks_before_handler.val, 0)
  assert_eq(reads1.val, 3)
  assert_eq(r1.body.read_all_text(), "file=hello-stream-world")

  // 2. Default mode WITHOUT X-CSRF-Token / Sec-Fetch-Site: rejects 403 WITHOUT reading a single byte of stream!
  let reads2 = Ref(0)
  let mp_with_csrf : Array[Bytes] = [
    @utf8.encode(
      "--b1\r\nContent-Disposition: form-data; name=\"_csrf\"\r\n\r\n\{tok}\r\n--b1--\r\n",
    ),
  ]
  let r2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/upload",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "multipart/form-data; boundary=b1"),
        ("cookie", "__Host-csrf=\{tok}"),
      ]),
      body=make_counting_multipart_stream(mp_with_csrf, reads2),
    ),
  )
  assert_eq(r2.status, 403)
  assert_eq(reads2.val, 0)

  // 3. Explicit allow_multipart_form_field=true with max_multipart_csrf_bytes cap
  let app_compat = @core.App::App()
    .use_bundle(
      @ciallo_security.CsrfBundle::CsrfBundle(
        options=@ciallo_security.CsrfOptions::CsrfOptions(
          cookie_name="__Host-csrf",
          secret=csrf_secret,
          allow_multipart_form_field=true,
          max_multipart_csrf_bytes=512L,
        ),
      ),
    )
    .post("/upload", ctx => {
      let reader = ctx.multipart_reader()
      let mut count = 0
      while true {
        match reader.next_part() {
          None => break
          Some(p) => {
            ignore(p.read_all_bytes())
            count += 1
          }
        }
      }
      ctx.text_response("parts=\{count}")
    })
  let r_small = app_compat.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/upload",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "multipart/form-data; boundary=b1"),
        ("cookie", "__Host-csrf=\{tok}"),
      ]),
      body=@http.Body::Bytes(mp_with_csrf[0]),
    ),
  )
  assert_eq(r_small.status, 200)
  assert_eq(r_small.body.read_all_text(), "parts=1")

  // Oversized multipart with Content-Length > max_multipart_csrf_bytes must NOT consume stream!
  let reads_big = Ref(0)
  let r_big = app_compat.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="https://app.ciallo.dev/upload",
      headers=@http.Headers::Headers(entries=[
        ("content-type", "multipart/form-data; boundary=b1"),
        ("content-length", "10485760"),
        ("cookie", "__Host-csrf=\{tok}"),
      ]),
      body=make_counting_multipart_stream(mp_chunks, reads_big),
    ),
  )
  assert_eq(r_big.status, 403)
  assert_eq(reads_big.val, 0)
}
