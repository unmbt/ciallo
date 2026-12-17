///|
fn make_test_rng(seed_start : Int32) -> (Int32) -> Bytes {
  let ctr : Ref[Int32] = { val: seed_start, }
  len => {
    let n = ctr.val
    ctr.val = n + 1
    let buf : FixedArray[Byte] = FixedArray::make(len, b'\x00')
    for i in 0..<len {
      buf[i] = ((n * 31 + i * 17 + 7) & 0xFF).to_byte()
    }
    Bytes::from_array(buf)
  }
}

///|
async test "TokenSessionManager: issue, SHA-256 KV key, sliding TTL throttle, revoke, and revoke_subject" {
  let clock = @runtime.FixedClock::FixedClock(start_micros=1_000_000_000L)
  let kv = @runtime.MemoryKv::MemoryKv(clock~)
  let rng = make_test_rng(1)
  let mgr = @ciallo_security.TokenSessionManager::TokenSessionManager(
    kv~,
    clock~,
    ttl_secs=120,
    sliding_ttl=true,
    refresh_throttle_ms=60_000L,
    concurrent_policy=@ciallo_security.ConcurrentLoginPolicy::MultiDevice,
    token_generator=() => rng(32),
  )

  let meta : Map[String, @json.Json] = Map([
    ("device", @json.Json::string("web")),
  ])
  let (tok1, rec1) = mgr.issue(
    subject="user-1",
    roles=["admin"],
    permissions=["sys:user:read", "sys:user:write"],
    revision=3L,
    metadata=meta,
  )
  assert_false(tok1.is_empty())
  let expected_hash = @crypto.sha256_hex(@utf8.encode(tok1)[:])
  assert_eq(rec1.token_id, expected_hash)
  assert_eq(rec1.subject, "user-1")
  assert_eq(rec1.revision, 3L)
  assert_eq(rec1.issued_at_ms, 1_000_000L)
  assert_eq(rec1.expires_at_ms, 1_120_000L)
  assert_eq(rec1.last_active_ms, 1_000_000L)

  // Raw token MUST NOT be stored as a KV key; only SHA-256 hash key exists
  assert_eq(
    @runtime.KvStore::get(kv, "ciallo:token_session:tok:\{tok1}"[:]),
    None,
  )
  assert_true(
    @runtime.KvStore::get(kv, "ciallo:token_session:tok:\{expected_hash}"[:])
    is Some(_),
  )

  // JSON roundtrip of TokenSessionRecord
  let encoded = rec1.to_json()
  let decoded : @ciallo_security.TokenSessionRecord = @json.from_json(encoded)
  assert_eq(decoded, rec1)

  // Unknown or empty token returns None
  assert_eq(mgr.verify(""[:]), None)
  assert_eq(mgr.verify("nonexistent-token"[:]), None)

  // Advance 20s (< 60s refresh_throttle_ms): verify succeeds WITHOUT updating last_active_ms/expires_at_ms
  clock.advance(20_000_000L)
  let v1 = mgr.verify(tok1[:]).unwrap()
  assert_eq(v1.last_active_ms, 1_000_000L)
  assert_eq(v1.expires_at_ms, 1_120_000L)

  // Advance +50s (total +70s >= 60s throttle): verify slides TTL forward
  clock.advance(50_000_000L)
  let v2 = mgr.verify(tok1[:]).unwrap()
  assert_eq(v2.last_active_ms, 1_070_000L)
  assert_eq(v2.expires_at_ms, 1_190_000L)

  // Advance +60s (total +130s > original 120s, but < slid 190s): still valid!
  clock.advance(60_000_000L)
  assert_true(mgr.verify(tok1[:]) is Some(_))

  // Issue two more sessions for user-1 and one for user-2
  let (tok2, _rec2) = mgr.issue(subject="user-1", roles=["admin"])
  let (tok3, _rec3) = mgr.issue(subject="user-1", roles=["admin"])
  let (bob_tok, _bob_rec) = mgr.issue(subject="user-2", roles=["viewer"])

  // Single-token logout revokes only tok1
  mgr.revoke(tok1[:])
  assert_eq(mgr.verify(tok1[:]), None)
  assert_true(mgr.verify(tok2[:]) is Some(_))
  assert_true(mgr.verify(tok3[:]) is Some(_))

  // Kick all sessions for user-1 leaves user-2 untouched
  mgr.revoke_subject("user-1"[:])
  assert_eq(mgr.verify(tok2[:]), None)
  assert_eq(mgr.verify(tok3[:]), None)
  assert_true(mgr.verify(bob_tok[:]) is Some(_))

  // Non-sliding manager expires right at initial TTL
  let fixed_mgr = @ciallo_security.TokenSessionManager::TokenSessionManager(
    kv~,
    clock~,
    key_prefix="fixed:",
    ttl_secs=30,
    sliding_ttl=false,
    token_generator=() => rng(32),
  )
  let (ftok, _) = fixed_mgr.issue(subject="temp-user")
  clock.advance(25_000_000L)
  assert_true(fixed_mgr.verify(ftok[:]) is Some(_))
  clock.advance(6_000_000L)
  assert_eq(fixed_mgr.verify(ftok[:]), None)
}

///|
async test "TokenSessionManager: ConcurrentLoginPolicy SingleDevice and MaxDevices" {
  let clock = @runtime.FixedClock::FixedClock(start_micros=2_000_000_000L)
  let kv = @runtime.MemoryKv::MemoryKv(clock~)
  let rng = make_test_rng(50)

  // SingleDevice kicks previous session immediately
  let single_mgr = @ciallo_security.TokenSessionManager::TokenSessionManager(
    kv~,
    clock~,
    key_prefix="single:",
    ttl_secs=300,
    concurrent_policy=@ciallo_security.ConcurrentLoginPolicy::SingleDevice,
    token_generator=() => rng(32),
  )
  let (s1, _) = single_mgr.issue(subject="alice")
  let (b1, _) = single_mgr.issue(subject="bob")
  assert_true(single_mgr.verify(s1[:]) is Some(_))

  let (s2, _) = single_mgr.issue(subject="alice")
  assert_eq(single_mgr.verify(s1[:]), None)
  assert_true(single_mgr.verify(s2[:]) is Some(_))
  assert_true(single_mgr.verify(b1[:]) is Some(_))

  // MaxDevices(2) evicts oldest device on 3rd login
  let max2_mgr = @ciallo_security.TokenSessionManager::TokenSessionManager(
    kv~,
    clock~,
    key_prefix="max2:",
    ttl_secs=300,
    concurrent_policy=@ciallo_security.ConcurrentLoginPolicy::MaxDevices(2),
    token_generator=() => rng(32),
  )
  let (d1, _) = max2_mgr.issue(subject="carol")
  let (d2, _) = max2_mgr.issue(subject="carol")
  assert_true(max2_mgr.verify(d1[:]) is Some(_))
  assert_true(max2_mgr.verify(d2[:]) is Some(_))

  let (d3, _) = max2_mgr.issue(subject="carol")
  assert_eq(max2_mgr.verify(d1[:]), None)
  assert_true(max2_mgr.verify(d2[:]) is Some(_))
  assert_true(max2_mgr.verify(d3[:]) is Some(_))
}

///|
async test "TokenSessionManager: SafeAuth one-time consumption, scope isolation, replay & TTL" {
  let clock = @runtime.FixedClock::FixedClock(start_micros=3_000_000_000L)
  let kv = @runtime.MemoryKv::MemoryKv(clock~)
  let rng = make_test_rng(90)
  let mgr = @ciallo_security.TokenSessionManager::TokenSessionManager(
    kv~,
    clock~,
    ttl_secs=300,
    token_generator=() => rng(32),
  )
  let (_tok, rec) = mgr.issue(subject="ops-1")

  // Not granted yet
  assert_false(mgr.consume_safe_token(rec.token_id[:], scope="user:delete"))

  // Grant for specific scope
  mgr.grant_safe_token(rec.token_id[:], scope="user:delete", ttl_secs=60)
  assert_false(mgr.consume_safe_token(rec.token_id[:], scope="user:reset"))
  assert_false(mgr.consume_safe_token("other-token-id"[:], scope="user:delete"))

  // Exact match succeeds once, then replay fails
  assert_true(mgr.consume_safe_token(rec.token_id[:], scope="user:delete"))
  assert_false(mgr.consume_safe_token(rec.token_id[:], scope="user:delete"))

  // TTL expiration
  mgr.grant_safe_token(rec.token_id[:], scope="key:rotate", ttl_secs=10)
  clock.advance(11_000_000L)
  assert_false(mgr.consume_safe_token(rec.token_id[:], scope="key:rotate"))
}

///|
async test "TokenSessionBundle: multi-header extraction, permission_loader, guards, and SafeAuth 403 ProblemDetails" {
  let clock = @runtime.FixedClock::FixedClock(start_micros=4_000_000_000L)
  let kv = @runtime.MemoryKv::MemoryKv(clock~)
  let rng = make_test_rng(120)
  let mgr = @ciallo_security.TokenSessionManager::TokenSessionManager(
    kv~,
    clock~,
    ttl_secs=600,
    token_generator=() => rng(32),
  )

  // Mutable live permissions store to verify instant permission_loader refresh
  let live_perms : Map[String, Array[String]] = Map([
    ("alice", ["sys:user:read", "sys:role:*"]),
    ("super", ["*"]),
  ])

  let app = @core.App::App()
    .use_bundle(
      @ciallo_security.TokenSessionBundle::TokenSessionBundle(
        manager=mgr,
        fallback_headers=["satoken"],
        permission_loader=(subject, _rev) => live_perms.get(subject),
      ),
    )
    .get("/public", ctx => {
      let who = match ctx.get(@ciallo_security.token_session_key) {
        Some(s) => s.subject
        None => "anon"
      }
      ctx.text_response("public:\{who}")
    })
    .get(
      "/me",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @ciallo_security.require_authenticated(),
      ]),
      ctx => {
        let sess = ctx.require(@ciallo_security.token_session_key)
        ctx.text_response("me:\{sess.subject}")
      },
    )
    .get(
      "/users",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @ciallo_security.require_permission("sys:user:read"),
      ]),
      ctx => ctx.text_response("users-ok"),
    )
    .get(
      "/roles-edit",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @ciallo_security.require_permission("sys:role:update"),
      ]),
      ctx => ctx.text_response("role-wildcard-ok"),
    )
    .get(
      "/any-perm",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @ciallo_security.require_any_permission([
          "sys:audit:export", "sys:user:delete",
        ]),
      ]),
      ctx => ctx.text_response("any-ok"),
    )
    .get(
      "/all-perm",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @ciallo_security.require_all_permissions([
          "sys:user:read", "sys:user:delete",
        ]),
      ]),
      ctx => ctx.text_response("all-ok"),
    )
    .get(
      "/admin-role",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @ciallo_security.require_roles(["admin"]),
      ]),
      ctx => ctx.text_response("admin-role-ok"),
    )
    .post(
      "/danger/delete",
      options=@core.RouteOptions::RouteOptions(before_handle=[
        @ciallo_security.require_authenticated(),
        @ciallo_security.require_safe_once(scope="sys:user:delete"),
      ]),
      ctx => ctx.text_response("deleted"),
    )

  let (alice_tok, alice_rec) = mgr.issue(
    subject="alice",
    roles=["admin"],
    permissions=["sys:user:read"],
    revision=1L,
  )
  let (super_tok, _) = mgr.issue(subject="super", roles=["root"])

  // 1. Public route works with missing or invalid token without polluting context
  let pub_anon = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/public",
    ),
  )
  assert_eq(pub_anon.status, 200)
  assert_eq(pub_anon.body.read_all_text(), "public:anon")

  let pub_bad = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/public",
      headers=@http.Headers::Headers(entries=[
        ("authorization", "Bearer invalid-tok"),
      ]),
    ),
  )
  assert_eq(pub_bad.status, 200)
  assert_eq(pub_bad.body.read_all_text(), "public:anon")

  // 2. Unauthenticated / bad token on protected routes returns 401
  let me_unauth = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/me"),
  )
  assert_eq(me_unauth.status, 401)

  let me_bad = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/me",
      headers=@http.Headers::Headers(entries=[("satoken", "bogus")]),
    ),
  )
  assert_eq(me_bad.status, 401)

  // 3. Multi-header extraction: Authorization Bearer AND satoken fallback header
  let me_bearer = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/me",
      headers=@http.Headers::Headers(entries=[
        ("authorization", "Bearer \{alice_tok}"),
      ]),
    ),
  )
  assert_eq(me_bearer.status, 200)
  assert_eq(me_bearer.body.read_all_text(), "me:alice")

  let me_satoken = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/me",
      headers=@http.Headers::Headers(entries=[("satoken", alice_tok)]),
    ),
  )
  assert_eq(me_satoken.status, 200)
  assert_eq(me_satoken.body.read_all_text(), "me:alice")

  // 4. Permission guards: exact match, segment wildcard, missing permission 403, role fallback
  let users_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/users",
      headers=@http.Headers::Headers(entries=[("satoken", alice_tok)]),
    ),
  )
  assert_eq(users_ok.status, 200)

  let role_wc_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/roles-edit",
      headers=@http.Headers::Headers(entries=[("satoken", alice_tok)]),
    ),
  )
  assert_eq(role_wc_ok.status, 200)

  let admin_role_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/admin-role",
      headers=@http.Headers::Headers(entries=[("satoken", alice_tok)]),
    ),
  )
  assert_eq(admin_role_ok.status, 200)

  let any_denied = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/any-perm",
      headers=@http.Headers::Headers(entries=[("satoken", alice_tok)]),
    ),
  )
  assert_eq(any_denied.status, 403)

  let all_denied = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/all-perm",
      headers=@http.Headers::Headers(entries=[("satoken", alice_tok)]),
    ),
  )
  assert_eq(all_denied.status, 403)

  // Super wildcard "*" passes require_all_permissions
  let super_all = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/all-perm",
      headers=@http.Headers::Headers(entries=[
        ("authorization", "Bearer \{super_tok}"),
      ]),
    ),
  )
  assert_eq(super_all.status, 200)

  // 5. Live permission_loader takes effect immediately on the same token!
  live_perms["alice"] = ["sys:user:read", "sys:user:delete"]
  let any_now_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/any-perm",
      headers=@http.Headers::Headers(entries=[("satoken", alice_tok)]),
    ),
  )
  assert_eq(any_now_ok.status, 200)
  let all_now_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Get,
      url="http://localhost/all-perm",
      headers=@http.Headers::Headers(entries=[("satoken", alice_tok)]),
    ),
  )
  assert_eq(all_now_ok.status, 200)

  // 6. require_safe_once: 403 ProblemDetails with code="SAFE_AUTH_REQUIRED", then one-time pass, then replay blocked
  let safe_denied = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/danger/delete",
      headers=@http.Headers::Headers(entries=[
        ("authorization", "Bearer \{alice_tok}"),
      ]),
    ),
  )
  assert_eq(safe_denied.status, 403)
  let problem_text = safe_denied.body.read_all_text()
  let problem : @core.ProblemDetails = @json.from_json(
    @json.parse(problem_text),
  )
  assert_eq(problem.status, 403)
  assert_eq(problem.code, "SAFE_AUTH_REQUIRED")
  assert_eq(
    problem.extensions.get("scope"),
    Some(@json.Json::string("sys:user:delete")),
  )

  mgr.grant_safe_token(
    alice_rec.token_id[:],
    scope="sys:user:delete",
    ttl_secs=60,
  )
  let safe_ok = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/danger/delete",
      headers=@http.Headers::Headers(entries=[
        ("authorization", "Bearer \{alice_tok}"),
      ]),
    ),
  )
  assert_eq(safe_ok.status, 200)
  assert_eq(safe_ok.body.read_all_text(), "deleted")

  // Immediate replay MUST be rejected with 403 SAFE_AUTH_REQUIRED
  let safe_replay = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/danger/delete",
      headers=@http.Headers::Headers(entries=[
        ("authorization", "Bearer \{alice_tok}"),
      ]),
    ),
  )
  assert_eq(safe_replay.status, 403)
  let replay_problem : @core.ProblemDetails = @json.from_json(
    @json.parse(safe_replay.body.read_all_text()),
  )
  assert_eq(replay_problem.code, "SAFE_AUTH_REQUIRED")
}

///|
async test "mount_cors: allow_localhost_any_port, explicit localhost:[*] patterns, and reject_disallowed_preflight 403" {
  let app = @ciallo_security.mount_cors(
    @core.App::App().get("/ping", ctx => ctx.text_response("pong")),
    options=@ciallo_security.CorsOptions::CorsOptions(
      allowed_origins=["https://admin.example.com"],
      allow_credentials=true,
      reject_disallowed_preflight=true,
      allow_localhost_any_port=true,
    ),
  )

  // Valid localhost / 127.0.0.1 origins with any valid port pass preflight & GET
  let valid_origins = [
    "http://localhost:5173", "https://localhost:3000", "http://127.0.0.1:8080", "https://127.0.0.1:8443",
    "http://localhost", "https://127.0.0.1", "https://admin.example.com",
  ]
  for org in valid_origins {
    let pre = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Options,
        url="http://localhost/ping",
        headers=@http.Headers::Headers(entries=[("origin", org)]),
      ),
    )
    assert_eq(pre.status, 204)
    assert_eq(pre.headers.get("access-control-allow-origin"), Some(org))
    assert_eq(pre.headers.get("access-control-allow-credentials"), Some("true"))

    let get_resp = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/ping",
        headers=@http.Headers::Headers(entries=[("origin", org)]),
      ),
    )
    assert_eq(get_resp.status, 200)
    assert_eq(get_resp.headers.get("access-control-allow-origin"), Some(org))
  }

  // Malicious / malformed origins MUST get 403 on OPTIONS preflight and NO ACAO header
  let invalid_origins = [
    "https://evil.example.com", "http://localhost.evil.com:5173", "http://127.0.0.1.evil.com:8080",
    "http://localhost:0", "http://localhost:65536", "http://localhost:080", "http://localhost:abc",
    "http://localhost:", "http://localhost:5173/path", "ftp://localhost:5173", "http://[::1]:5173",
  ]
  for bad_org in invalid_origins {
    let pre = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Options,
        url="http://localhost/ping",
        headers=@http.Headers::Headers(entries=[("origin", bad_org)]),
      ),
    )
    assert_eq(pre.status, 403)
    assert_eq(pre.headers.get("access-control-allow-origin"), None)

    let get_resp = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/ping",
        headers=@http.Headers::Headers(entries=[("origin", bad_org)]),
      ),
    )
    assert_eq(get_resp.status, 200)
    assert_eq(get_resp.headers.get("access-control-allow-origin"), None)
  }

  // Explicit http://localhost:[*] pattern restricts scheme and requires port
  let pattern_app = @ciallo_security.mount_cors(
    @core.App::App().get("/ping", ctx => ctx.text_response("pong")),
    options=@ciallo_security.CorsOptions::CorsOptions(
      allowed_origins=["http://localhost:[*]", "https://127.0.0.1:[*]"],
      reject_disallowed_preflight=true,
    ),
  )
  let p_ok = pattern_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Options,
      url="http://localhost/ping",
      headers=@http.Headers::Headers(entries=[
        ("origin", "http://localhost:4173"),
      ]),
    ),
  )
  assert_eq(p_ok.status, 204)
  assert_eq(
    p_ok.headers.get("access-control-allow-origin"),
    Some("http://localhost:4173"),
  )

  let p_wrong_scheme = pattern_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Options,
      url="http://localhost/ping",
      headers=@http.Headers::Headers(entries=[
        ("origin", "https://localhost:4173"),
      ]),
    ),
  )
  assert_eq(p_wrong_scheme.status, 403)

  let p_ip_ok = pattern_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Options,
      url="http://localhost/ping",
      headers=@http.Headers::Headers(entries=[
        ("origin", "https://127.0.0.1:9443"),
      ]),
    ),
  )
  assert_eq(p_ip_ok.status, 204)
}

///|
test "AeadKeyRing: self-describing envelope, multi-key rotation, AAD binding, and tamper rejection" {
  let k1 = @config.Secret::Secret(Bytes::make(32, b'\x11'))
  let k2 = @config.Secret::Secret(Bytes::make(32, b'\x22'))
  let rng = make_test_rng(200)

  let ring_v1 = @ciallo_security.AeadKeyRing::AeadKeyRing(
    primary_key_id="k1",
    primary_key=k1,
    nonce_generator=() => rng(12),
  )
  assert_eq(ring_v1.primary_key_id(), "k1")

  let secret_text = "sk-live-secret-token-你好世界🔐"
  let aad = "proxy_config:tenant-42"
  let env_v1 = ring_v1.encrypt_text(secret_text[:], aad=aad[:])
  assert_true(env_v1.has_prefix("v1:k1:"))
  assert_eq(@ciallo_security.AeadKeyRing::envelope_key_id(env_v1[:]), "k1")
  assert_false(ring_v1.needs_reencrypt(env_v1[:]))
  assert_eq(ring_v1.decrypt_text(env_v1[:], aad=aad[:]), secret_text)

  // Rotate to k2: k2 encrypts new values while k1 remains decryptable
  let ring_v2 = ring_v1.rotate(new_key_id="k2", new_key=k2)
  assert_eq(ring_v2.primary_key_id(), "k2")
  assert_true(ring_v2.needs_reencrypt(env_v1[:]))
  assert_eq(ring_v2.decrypt_text(env_v1[:], aad=aad[:]), secret_text)

  let env_v2 = ring_v2.reencrypt(env_v1[:], aad=@utf8.encode(aad)[:])
  assert_true(env_v2.has_prefix("v1:k2:"))
  assert_false(ring_v2.needs_reencrypt(env_v2[:]))
  assert_eq(ring_v2.decrypt_text(env_v2[:], aad=aad[:]), secret_text)

  // AAD tamper MUST fail with InvalidSignature
  let wrong_aad_res : Result[String, Error] = Ok(
    ring_v2.decrypt_text(env_v2[:], aad="proxy_config:tenant-99"[:]),
  ) catch {
    err => Err(err)
  }
  match wrong_aad_res {
    Err(@ciallo_security.SecurityError::InvalidSignature) => ()
    other =>
      fail("expected InvalidSignature for tampered AAD, got \{Repr(other)}")
  }

  // Swapping key_id in envelope header MUST fail with InvalidSignature
  let swapped = "v1:k2:" + env_v1[6:].to_owned()
  let swap_res : Result[String, Error] = Ok(
    ring_v2.decrypt_text(swapped[:], aad=aad[:]),
  ) catch {
    err => Err(err)
  }
  match swap_res {
    Err(@ciallo_security.SecurityError::InvalidSignature) => ()
    other =>
      fail("expected InvalidSignature for swapped key_id, got \{Repr(other)}")
  }

  // Unknown key_id in a ring without k1 MUST fail with UnknownKeyId
  let ring_k2_only = @ciallo_security.AeadKeyRing::from_keys(
    primary_key_id="k2",
    keys=Map([("k2", k2)]),
    nonce_generator=() => rng(12),
  )
  let unknown_res : Result[String, Error] = Ok(
    ring_k2_only.decrypt_text(env_v1[:], aad=aad[:]),
  ) catch {
    err => Err(err)
  }
  match unknown_res {
    Err(@ciallo_security.SecurityError::UnknownKeyId(kid)) =>
      assert_eq(kid, "k1")
    other => fail("expected UnknownKeyId(k1), got \{Repr(other)}")
  }

  // Malformed envelope MUST fail with MalformedToken
  let bad_fmt : Result[Bytes, Error] = Ok(ring_v2.decrypt("v2:k2:aaaa:bbbb"[:])) catch {
    err => Err(err)
  }
  match bad_fmt {
    Err(@ciallo_security.SecurityError::MalformedToken(_)) => ()
    other => fail("expected MalformedToken, got \{Repr(other)}")
  }

  // Invalid key_id / key length rejected at construction
  let bad_kid : Result[@ciallo_security.AeadKeyRing, Error] = Ok(
    @ciallo_security.AeadKeyRing::AeadKeyRing(
      primary_key_id="bad:id",
      primary_key=k1,
    ),
  ) catch {
    err => Err(err)
  }
  assert_true(bad_kid is Err(_))

  let short_key : Result[@ciallo_security.AeadKeyRing, Error] = Ok(
    @ciallo_security.AeadKeyRing::AeadKeyRing(
      primary_key_id="k1",
      primary_key=@config.Secret::Secret(Bytes::make(16, b'\x01')),
    ),
  ) catch {
    err => Err(err)
  }
  assert_true(short_key is Err(_))

  // Empty plaintext roundtrip
  let empty_env = ring_v2.encrypt(b""[:])
  assert_eq(ring_v2.decrypt(empty_env[:]), b"")
}

///|
test "Unicode-safe display masking: code-point slicing for ASCII, CJK, emoji, and rare CJK Ext-B" {
  // mask_keep: ASCII, emoji surrogate pairs, and CJK Extension B (U+20000..)
  assert_eq(
    @ciallo_security.mask_keep("13812345678", head=3, tail=4),
    "138****5678",
  )
  assert_eq(
    @ciallo_security.mask_keep("😀😁😂😃😄", head=1, tail=1),
    "😀***😄",
  )
  assert_eq(
    @ciallo_security.mask_keep("𠀀𠀁𠀂𠀃𠀄", head=2, tail=1),
    "𠀀𠀁**𠀄",
  )
  assert_eq(@ciallo_security.mask_keep("abcd", head=2, tail=2), "abcd")
  assert_eq(@ciallo_security.mask_keep("abcd", head=0, tail=0), "****")
  assert_eq(
    @ciallo_security.mask_keep("abcdef", head=1, tail=2, mask_char='#'),
    "a###ef",
  )
  assert_eq(@ciallo_security.mask_keep("", head=2, tail=2), "")

  // mask_phone
  assert_eq(@ciallo_security.mask_phone("13812345678"), "138****5678")
  assert_eq(@ciallo_security.mask_phone("+8613812345678"), "+86*******5678")
  assert_eq(@ciallo_security.mask_phone("1234567"), "12***67")
  assert_eq(@ciallo_security.mask_phone("1234"), "1**4")
  assert_eq(@ciallo_security.mask_phone("12"), "1*")
  assert_eq(@ciallo_security.mask_phone("1"), "*")
  assert_eq(@ciallo_security.mask_phone(""), "")

  // mask_id_card
  assert_eq(
    @ciallo_security.mask_id_card("11010119900307123X"),
    "110101********123X",
  )
  assert_eq(@ciallo_security.mask_id_card("110101900307123"), "110101*****7123")
  assert_eq(@ciallo_security.mask_id_card("123456"), "12**56")
  assert_eq(@ciallo_security.mask_id_card(""), "")

  // mask_bank_card
  assert_eq(
    @ciallo_security.mask_bank_card("6222021234567890123"),
    "6222***********0123",
  )
  assert_eq(
    @ciallo_security.mask_bank_card("6222021234560123"),
    "6222********0123",
  )
  assert_eq(@ciallo_security.mask_bank_card("123456"), "12**56")
  assert_eq(@ciallo_security.mask_bank_card(""), "")

  // mask_email (including Unicode/emoji local part)
  assert_eq(@ciallo_security.mask_email("a@example.com"), "*@example.com")
  assert_eq(@ciallo_security.mask_email("ab@example.com"), "a*@example.com")
  assert_eq(@ciallo_security.mask_email("bob@example.com"), "b**@example.com")
  assert_eq(
    @ciallo_security.mask_email("alice@example.com"),
    "al***@example.com",
  )
  assert_eq(
    @ciallo_security.mask_email("😀😁😂😃@example.com"),
    "😀😁**@example.com",
  )
  assert_eq(@ciallo_security.mask_email("@example.com"), "@example.com")
  assert_eq(@ciallo_security.mask_email("plain"), "p***n")
  assert_eq(@ciallo_security.mask_email(""), "")

  // mask_name (including BMP Chinese & surrogate pairs)
  assert_eq(@ciallo_security.mask_name(""), "")
  assert_eq(@ciallo_security.mask_name("张"), "*")
  assert_eq(@ciallo_security.mask_name("张三"), "张*")
  assert_eq(@ciallo_security.mask_name("张小明"), "张*明")
  assert_eq(@ciallo_security.mask_name("欧阳娜娜"), "欧**娜")
  assert_eq(@ciallo_security.mask_name("𠀀明😀"), "𠀀*😀")
  assert_eq(@ciallo_security.mask_name("😀😁"), "😀*")
}

///|
async test "Default CSPRNG path for TokenSessionManager and AeadKeyRing (OS / Web Crypto / Wasm hook)" {
  // No-op on Native and JS; installs deterministic entropy provider on Wasm target
  @ciallo_security.set_wasm_entropy_source(make_test_rng(300))
  let clock = @runtime.FixedClock::FixedClock(start_micros=5_000_000_000L)
  let kv = @runtime.MemoryKv::MemoryKv(clock~)
  let mgr = @ciallo_security.TokenSessionManager::TokenSessionManager(
    kv~,
    clock~,
    ttl_secs=120,
  )
  let (t1, r1) = mgr.issue(subject="csprng-user")
  let (t2, r2) = mgr.issue(subject="csprng-user")
  assert_true(t1 != t2)
  assert_true(r1.token_id != r2.token_id)
  assert_true(mgr.verify(t1[:]) is Some(_))
  assert_true(mgr.verify(t2[:]) is Some(_))

  let ring = @ciallo_security.AeadKeyRing::AeadKeyRing(
    primary_key_id="prod-1",
    primary_key=@config.Secret::Secret(Bytes::make(32, b'\x77')),
  )
  let c1 = ring.encrypt_text("same-plaintext"[:], aad="ent:1"[:])
  let c2 = ring.encrypt_text("same-plaintext"[:], aad="ent:1"[:])
  // Distinct CSPRNG nonces produce distinct ciphertexts
  assert_true(c1 != c2)
  assert_eq(ring.decrypt_text(c1[:], aad="ent:1"[:]), "same-plaintext")
  assert_eq(ring.decrypt_text(c2[:], aad="ent:1"[:]), "same-plaintext")
}
