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
