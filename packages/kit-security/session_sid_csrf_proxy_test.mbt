///|
async test "Session _sid stays stable across updates, rotates on regenerate(), and validates proxy HTTPS Origin CSRF" {
  let sess_key = @config.Secret::Secret(Bytes::make(32, b'\x42'))
  let csrf_secret = b"csrf-session-signing-secret-32by"
  let clock = @runtime.FixedClock::FixedClock(start_micros=1_000_000_000L)
  let nonce_seq : Ref[Int32] = { val: 1, }
  let next_nonce = () => {
    let n = nonce_seq.val
    nonce_seq.val = n + 1
    Bytes::make(12, n.to_byte())
  }
  let sid_seq : Ref[Int32] = { val: 100, }
  let next_sid = () => {
    let n = sid_seq.val
    sid_seq.val = n + 1
    Bytes::make(16, n.to_byte())
  }
  let app = @core.App::App()
    .use_bundle(
      @ciallo_security.SessionBundle::SessionBundle(
        options=@ciallo_security.SessionOptions::SessionOptions(
          keys=[sess_key],
          clock~,
          nonce_generator=next_nonce,
          id_generator=next_sid,
        ),
      ),
    )
    .use_bundle(
      @ciallo_security.CsrfBundle::CsrfBundle(
        options=@ciallo_security.CsrfOptions::CsrfOptions(
          cookie_name="__Host-csrf",
          secret=csrf_secret,
          session_cookie_name="__Host-session",
          bind_session=true,
          trust_proxy=true,
        ),
      ),
    )
    .get("/init", ctx => {
      let sess = ctx.get(@ciallo_security.session_key).unwrap()
      sess.set_string("user", "alice")
      let sid = sess.id()
      let csrf_tok = @ciallo_security.issue_csrf_token(
        secret=csrf_secret[:],
        nonce="tab1",
        session_id=sid,
      )
      ctx.text_response("\{sid}|\{csrf_tok}")
    })
    .post("/mutate", ctx => {
      let sess = ctx.get(@ciallo_security.session_key).unwrap()
      sess.set_string("theme", "dark")
      ctx.text_response("ok:\{sess.id()}")
    })
    .post("/login", ctx => {
      let sess = ctx.get(@ciallo_security.session_key).unwrap()
      let new_sid = sess.regenerate()
      ctx.text_response("regen:\{new_sid}")
    })

  // 1. Initialize session & CSRF token bound to stable `_sid`
  let r1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://internal.backend/init",
      headers=@http.Headers::Headers(entries=[
        ("x-forwarded-proto", "https"),
        ("x-forwarded-host", "app.example.com"),
      ]),
    ),
  )
  assert_eq(r1.status, 200)
  let init_body = r1.body.read_all_text()
  let pipe = init_body.find("|").unwrap()
  let sid1 = init_body[:pipe].to_owned()
  let csrf_tok = init_body[pipe + 1:].to_owned()
  assert_false(sid1.is_empty())
  let cookie1 = r1.cookies[0].value

  // 2. First mutation rotates encrypted session cookie nonce, but `_sid` stays identical;
  //    reverse-proxy TLS termination (req.url=http://internal + X-Forwarded-Proto: https + Origin: https://app.example.com) succeeds!
  let r2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://internal.backend/mutate",
      headers=@http.Headers::Headers(entries=[
        ("x-forwarded-proto", "https"),
        ("x-forwarded-host", "app.example.com"),
        ("origin", "https://app.example.com"),
        ("cookie", "__Host-session=\{cookie1}; __Host-csrf=\{csrf_tok}"),
        ("x-csrf-token", csrf_tok),
      ]),
    ),
  )
  assert_eq(r2.status, 200)
  assert_eq(r2.body.read_all_text(), "ok:\{sid1}")
  let cookie2 = r2.cookies[0].value
  assert_true(cookie2 != cookie1)

  // 3. Second tab using the SAME csrf_tok with the NEW rotated cookie2 still passes because `_sid` is stable!
  let r3 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://internal.backend/login",
      headers=@http.Headers::Headers(entries=[
        ("x-forwarded-proto", "https"),
        ("x-forwarded-host", "app.example.com"),
        ("origin", "https://app.example.com"),
        ("cookie", "__Host-session=\{cookie2}; __Host-csrf=\{csrf_tok}"),
        ("x-csrf-token", csrf_tok),
      ]),
    ),
  )
  assert_eq(r3.status, 200)
  let cookie3 = r3.cookies[0].value

  // 4. After regenerate() on /login, old csrf_tok bound to old `_sid` MUST fail with 403!
  let r4 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://internal.backend/mutate",
      headers=@http.Headers::Headers(entries=[
        ("x-forwarded-proto", "https"),
        ("x-forwarded-host", "app.example.com"),
        ("origin", "https://app.example.com"),
        ("cookie", "__Host-session=\{cookie3}; __Host-csrf=\{csrf_tok}"),
        ("x-csrf-token", csrf_tok),
      ]),
    ),
  )
  assert_eq(r4.status, 403)

  // 5. Sec-Fetch-Site: same-origin behind TLS-terminating proxy passes when Origin matches forwarded HTTPS origin
  let r5 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://internal.backend/mutate",
      headers=@http.Headers::Headers(entries=[
        ("x-forwarded-proto", "https"),
        ("x-forwarded-host", "app.example.com"),
        ("sec-fetch-site", "same-origin"),
        ("origin", "https://app.example.com"),
        ("cookie", "__Host-session=\{cookie3}"),
      ]),
    ),
  )
  assert_eq(r5.status, 200)

  // 6. Spoofed leftmost X-Forwarded-Host must NOT bypass CSRF (rightmost proxy hop is used)
  let r6 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://internal.backend/mutate",
      headers=@http.Headers::Headers(entries=[
        ("x-forwarded-proto", "http, https"),
        ("x-forwarded-host", "evil.attacker, app.example.com"),
        ("sec-fetch-site", "same-origin"),
        ("origin", "https://evil.attacker"),
      ]),
    ),
  )
  assert_eq(r6.status, 403)
  // Unauthenticated rejected 403 POST must NOT emit a spurious Set-Cookie: __Host-session
  assert_eq(r6.cookies.length(), 0)
  assert_false(r6.headers.has("set-cookie"))
}

///|
test "derive_session_key normalizes arbitrary secrets to 32 bytes and host_cookie_name is idempotent" {
  let exact = Bytes::make(32, b'\x5A')
  let k_exact = @ciallo_security.derive_session_key(exact[:])
  assert_eq(k_exact.expose(), exact)

  let short = b"dev-secret"
  let k_short = @ciallo_security.derive_session_key(short[:])
  assert_eq(k_short.expose().length(), 32)
  assert_eq(k_short.expose(), @crypto.sha256(short[:]))

  let long = Bytes::make(64, b'\x7F')
  let k_long = @ciallo_security.derive_session_key(long[:])
  assert_eq(k_long.expose().length(), 32)
  assert_eq(k_long.expose(), @crypto.sha256(long[:]))

  assert_eq(
    @ciallo_security.host_cookie_name("session", secure=true),
    "__Host-session",
  )
  assert_eq(
    @ciallo_security.host_cookie_name("__Host-session", secure=true),
    "__Host-session",
  )
  assert_eq(
    @ciallo_security.host_cookie_name("session", secure=false),
    "session",
  )
  assert_eq(
    @ciallo_security.host_cookie_name("__Host-session", secure=false),
    "__Host-session",
  )
  assert_eq(
    @ciallo_security.host_cookie_name("__host-session", secure=true),
    "__host-session",
  )
}

///|
async test "CsrfBundle works regardless of SessionBundle registration order and validates cookie name at build time" {
  let entropy_seq : Ref[Int32] = { val: 10, }
  @ciallo_security.set_wasm_entropy_source(len => {
    let n = entropy_seq.val
    entropy_seq.val = n + 1
    Bytes::make(len, (n % 251 + 1).to_byte())
  })
  // Build-time rejection of invalid cookie name
  let mut bad_cfg_rejected = false
  let _ = @core.App::App().use_bundle(
    @ciallo_security.CsrfBundle::CsrfBundle(
      options=@ciallo_security.CsrfOptions::CsrfOptions(cookie_name="bad;name"),
    ),
  ) catch {
    @core.AppBuildError::InvalidGuardConfig(..) => {
      bad_cfg_rejected = true
      @core.App::App()
    }
    err => raise err
  }
  assert_true(bad_cfg_rejected)

  // CsrfBundle installed BEFORE SessionBundle must still bind to session `_sid`
  let sess_key = @ciallo_security.derive_session_key(b"order-test-secret"[:])
  let csrf_secret = b"csrf-order-secret-32-bytes-long!"
  let clock = @runtime.FixedClock::FixedClock(start_micros=3_000_000_000L)
  let nonce_seq : Ref[Int32] = { val: 1, }
  let sid_seq : Ref[Int32] = { val: 1, }
  let app = @core.App::App()
    .use_bundle(
      @ciallo_security.CsrfBundle::CsrfBundle(
        options=@ciallo_security.CsrfOptions::CsrfOptions(
          cookie_name="__host-csrf",
          secret=csrf_secret,
          bind_session=true,
          cookie_secure=false,
        ),
      ),
    )
    .use_bundle(
      @ciallo_security.SessionBundle::SessionBundle(
        options=@ciallo_security.SessionOptions::SessionOptions(
          keys=[sess_key],
          cookie_name="sess",
          cookie_options=@http.CookieOptions::CookieOptions(
            path="/",
            http_only=true,
            secure=false,
            same_site=@http.SameSite::Lax,
          ),
          clock~,
          nonce_generator=() => {
            let n = nonce_seq.val
            nonce_seq.val = n + 1
            Bytes::make(12, n.to_byte())
          },
          id_generator=() => {
            let n = sid_seq.val
            sid_seq.val = n + 1
            Bytes::make(16, n.to_byte())
          },
        ),
      ),
    )
    .get("/init", ctx => {
      let sess = ctx.require(@ciallo_security.session_key)
      sess.set_string("uid", "u1")
      let tok = @ciallo_security.rotate_csrf(ctx)
      ctx.text_response(tok)
    })
    .post("/act", ctx => ctx.text_response("ok"))

  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/init"),
  )
  assert_eq(r1.status, 200)
  let tok = r1.body.read_all_text()
  let mut sess_cookie = ""
  let mut csrf_secure = false
  for c in r1.cookies {
    if c.name == "sess" {
      sess_cookie = c.value
    } else if c.name == "__host-csrf" {
      csrf_secure = c.secure
    }
  }
  assert_false(sess_cookie.is_empty())
  assert_true(csrf_secure)

  // Authenticated POST with matching session-bound CSRF succeeds even when CsrfBundle was registered first
  let r_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/act",
      headers=@http.Headers::Headers(entries=[
        ("cookie", "sess=\{sess_cookie}; __host-csrf=\{tok}"),
        ("x-csrf-token", tok),
      ]),
    ),
  )
  assert_eq(r_ok.status, 200)

  // Anonymous CSRF token MUST be rejected for authenticated session
  let anon_tok = @ciallo_security.issue_csrf_token(
    secret=csrf_secret[:],
    nonce="anon-nonce",
    session_id="",
  )
  let r_bad = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/act",
      headers=@http.Headers::Headers(entries=[
        ("cookie", "sess=\{sess_cookie}; __host-csrf=\{anon_tok}"),
        ("x-csrf-token", anon_tok),
      ]),
    ),
  )
  assert_eq(r_bad.status, 403)
}

///|
async test "ensure_csrf and rotate_csrf manage anonymous issuance, idempotent reuse, session rotation, and missing bundle 500" {
  let entropy_seq : Ref[Int32] = { val: 1, }
  @ciallo_security.set_wasm_entropy_source(len => {
    let n = entropy_seq.val
    entropy_seq.val = n + 1
    Bytes::make(len, (n % 251 + 1).to_byte())
  })

  // 1. Missing CsrfBundle -> clear 500 Internal Server Error
  let bare_app = @core.App::App().get("/csrf", ctx => {
    let tok = @ciallo_security.ensure_csrf(ctx)
    ctx.text_response(tok)
  })
  let bare_resp = bare_app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/csrf"),
  )
  assert_eq(bare_resp.status, 500)

  // 2. Full SessionBundle + CsrfBundle flow
  let sess_key = @ciallo_security.derive_session_key(b"my-passphrase"[:])
  let csrf_secret = b"csrf-hmac-secret-key-for-testing"
  let clock = @runtime.FixedClock::FixedClock(start_micros=2_000_000_000L)
  let nonce_seq : Ref[Int32] = { val: 1, }
  let sid_seq : Ref[Int32] = { val: 50, }
  let app = @core.App::App()
    .use_bundle(
      @ciallo_security.SessionBundle::SessionBundle(
        options=@ciallo_security.SessionOptions::SessionOptions(
          keys=[sess_key],
          cookie_name=@ciallo_security.host_cookie_name("session", secure=false),
          cookie_options=@http.CookieOptions::CookieOptions(
            path="/",
            http_only=true,
            secure=false,
            same_site=@http.SameSite::Lax,
          ),
          clock~,
          nonce_generator=() => {
            let n = nonce_seq.val
            nonce_seq.val = n + 1
            Bytes::make(12, n.to_byte())
          },
          id_generator=() => {
            let n = sid_seq.val
            sid_seq.val = n + 1
            Bytes::make(16, n.to_byte())
          },
        ),
      ),
    )
    .use_bundle(
      @ciallo_security.CsrfBundle::CsrfBundle(
        options=@ciallo_security.CsrfOptions::CsrfOptions(
          cookie_name=@ciallo_security.host_cookie_name("csrf", secure=false),
          secret=csrf_secret,
          bind_session=true,
          cookie_secure=false,
          cookie_same_site=@http.SameSite::Lax,
        ),
      ),
    )
    .get("/csrf", ctx => {
      let tok1 = @ciallo_security.ensure_csrf(ctx)
      let tok2 = @ciallo_security.ensure_csrf(ctx)
      assert_eq(tok1, tok2)
      ctx.text_response(tok1)
    })
    .post("/login", ctx => {
      let sess = ctx.require(@ciallo_security.session_key)
      sess.set_string("uid", "u1")
      ignore(sess.regenerate())
      let rotated = @ciallo_security.rotate_csrf(ctx)
      let same = @ciallo_security.ensure_csrf(ctx)
      assert_eq(rotated, same)
      ctx.text_response(rotated)
    })
    .post("/action", ctx => ctx.text_response("ok"))

  // Anonymous first call issues cookie
  let r1 = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/csrf"),
  )
  assert_eq(r1.status, 200)
  let anon_tok = r1.body.read_all_text()
  assert_false(anon_tok.is_empty())
  assert_eq(r1.cookies.length(), 1)
  assert_eq(r1.cookies[0].name, "csrf")
  assert_eq(r1.cookies[0].value, anon_tok)

  // Second anonymous call with valid cookie reuses token without re-issuing Set-Cookie
  let r2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/csrf",
      headers=@http.Headers::Headers(entries=[("cookie", "csrf=\{anon_tok}")]),
    ),
  )
  assert_eq(r2.status, 200)
  assert_eq(r2.body.read_all_text(), anon_tok)
  assert_eq(r2.cookies.length(), 0)

  // Login using anonymous CSRF token regenerates session and rotates CSRF token
  let r_login = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/login",
      headers=@http.Headers::Headers(entries=[
        ("cookie", "csrf=\{anon_tok}"),
        ("x-csrf-token", anon_tok),
      ]),
    ),
  )
  assert_eq(r_login.status, 200)
  let auth_tok = r_login.body.read_all_text()
  assert_true(auth_tok != anon_tok)
  let mut sess_val = ""
  let mut csrf_cookie_val = ""
  for c in r_login.cookies {
    if c.name == "session" {
      sess_val = c.value
    } else if c.name == "csrf" {
      csrf_cookie_val = c.value
    }
  }
  assert_false(sess_val.is_empty())
  assert_eq(csrf_cookie_val, auth_tok)

  // Old anonymous token MUST be rejected after session regeneration
  let r_stale = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/action",
      headers=@http.Headers::Headers(entries=[
        ("cookie", "session=\{sess_val}; csrf=\{anon_tok}"),
        ("x-csrf-token", anon_tok),
      ]),
    ),
  )
  assert_eq(r_stale.status, 403)

  // Rotated token bound to new session succeeds
  let r_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/action",
      headers=@http.Headers::Headers(entries=[
        ("cookie", "session=\{sess_val}; csrf=\{auth_tok}"),
        ("x-csrf-token", auth_tok),
      ]),
    ),
  )
  assert_eq(r_ok.status, 200)
  assert_eq(r_ok.body.read_all_text(), "ok")
}
