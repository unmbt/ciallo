///|
priv struct FailingKv {}

///|
impl @runtime.KvStore for FailingKv with fn get(_self, _key) -> String? raise @runtime.RuntimeError {
  raise @runtime.RuntimeError::Unavailable("kv down")
}

///|
impl @runtime.KvStore for FailingKv with fn put(_self, _key, _val, ttl_sec?) -> Unit raise @runtime.RuntimeError {
  ignore(ttl_sec)
  raise @runtime.RuntimeError::Unavailable("kv down")
}

///|
impl @runtime.KvStore for FailingKv with fn delete(_self, _key) -> Unit raise @runtime.RuntimeError {
  raise @runtime.RuntimeError::Unavailable("kv down")
}

///|
impl @runtime.KvStore for FailingKv with fn put_if_absent(
  _self,
  _key,
  _val,
  ttl_sec?,
) -> Bool raise @runtime.RuntimeError {
  ignore(ttl_sec)
  raise @runtime.RuntimeError::Unavailable("kv down")
}

///|
async test "concurrency_limit_guard rejects overload with 503 ProblemDetails preserving X-Trace-Id and CORS headers and bypasses probes" {
  let limiter = @ciallo_resilience.ConcurrencyLimiter::ConcurrencyLimiter(
    max_concurrent=1,
  )
  let entered = Ref(false)
  let entered_cond = @async.Cond::Cond()
  let release = Ref(false)
  let release_cond = @async.Cond::Cond()
  let app = @core.App::App()
    .on_map_response(scope=@core.Scope::Global, (ctx, resp) => {
      match ctx.header("origin") {
        Some(origin) => {
          let headers = resp.headers.clone()
          headers.set("access-control-allow-origin", origin)
          headers.append_vary("Origin")
          @http.Response::Response(
            status=resp.status,
            headers~,
            cookies=resp.cookies.copy(),
            body=resp.body,
            normalized=resp.normalized,
          )
        }
        None => resp
      }
    })
    .on_around(
      scope=@core.Scope::Global,
      @ciallo_resilience.concurrency_limit_guard(limiter),
    )
    .get("/work", _ctx => {
      entered.val = true
      entered_cond.broadcast()
      while !release.val {
        release_cond.wait()
      }
      @http.Response::text("ok")
    })
    .get("/healthz", _ctx => @http.Response::text("healthy"))
    .get("/readyz", _ctx => @http.Response::text("ready"))
    .route(@http.Method::Options, "/work", _ctx => {
      @http.Response::empty(status=204)
    })

  let traceparent = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
  @async.with_task_group(group => {
    let t1 = group.spawn(() => {
      app.fetch(
        @http.Request::Request(
          meth=@http.Method::Get,
          url="http://localhost/work",
        ),
      )
    })
    while !entered.val {
      entered_cond.wait()
    }
    assert_eq(limiter.in_flight(), 1)

    // 1. Concurrent request while full is immediately rejected with 503 ProblemDetails,
    //    preserving X-Trace-Id and CORS headers.
    let overloaded = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/work",
        headers=@http.Headers::Headers(entries=[
          ("origin", "https://admin.example.com"),
          ("traceparent", traceparent),
        ]),
      ),
    )
    assert_eq(overloaded.status, 503)
    assert_eq(
      overloaded.headers.get("content-type"),
      Some("application/problem+json; charset=utf-8"),
    )
    assert_eq(
      overloaded.headers.get("x-trace-id"),
      Some("4bf92f3577b34da6a3ce929d0e0e4736"),
    )
    assert_eq(
      overloaded.headers.get("access-control-allow-origin"),
      Some("https://admin.example.com"),
    )
    let prob : @core.ProblemDetails = @json.from_json(
      @json.parse(overloaded.body.read_all_text()),
    )
    assert_eq(prob.status, 503)
    assert_eq(prob.title, "Service Unavailable")
    assert_eq(prob.code, "CONCURRENCY_LIMIT_EXCEEDED")
    assert_eq(prob.trace_id, Some("4bf92f3577b34da6a3ce929d0e0e4736"))
    assert_eq(prob.instance, Some("/work"))
    assert_eq(limiter.in_flight(), 1)

    // 2. Default bypass allows /healthz, /readyz, and OPTIONS preflight even while saturated
    let hz = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/healthz",
      ),
    )
    assert_eq(hz.status, 200)
    let rz = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/readyz",
      ),
    )
    assert_eq(rz.status, 200)
    let opt = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Options,
        url="http://localhost/work",
      ),
    )
    assert_eq(opt.status, 204)
    assert_eq(limiter.in_flight(), 1)

    // 3. Complete first request -> defer releases permit back to 0
    release.val = true
    release_cond.broadcast()
    assert_eq(t1.wait().status, 200)
  })
  assert_eq(limiter.in_flight(), 0)

  // Subsequent request succeeds once slot is released
  let after = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/work"),
  )
  assert_eq(after.status, 200)
  assert_eq(limiter.in_flight(), 0)
}

///|
async test "concurrency_limit_guard releases permit on handler error and mid-flight cancellation and supports custom bypass" {
  let limiter = @ciallo_resilience.ConcurrencyLimiter::ConcurrencyLimiter(
    max_concurrent=1,
  )
  let cancel_entered = Ref(false)
  let cancel_entered_cond = @async.Cond::Cond()
  let app = @core.App::App()
    .on_around(
      scope=@core.Scope::Global,
      @ciallo_resilience.concurrency_limit_guard(limiter, bypass=ctx => {
        @ciallo_resilience.default_concurrency_bypass(ctx) ||
        ctx.request().url.path == "/metrics"
      }),
    )
    .get("/fail", _ctx => {
      raise @core.HttpError::bad_request("boom")
      @http.Response::text("never")
    })
    .get("/slow", _ctx => {
      cancel_entered.val = true
      cancel_entered_cond.broadcast()
      @async.sleep(30_000)
      @http.Response::text("never")
    })
    .get("/metrics", _ctx => @http.Response::text("metrics"))
    .get("/ok", _ctx => @http.Response::text("ok"))

  // 1. Handler error must release permit via defer
  let err_resp = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/fail"),
  )
  assert_eq(err_resp.status, 400)
  assert_eq(limiter.in_flight(), 0)

  // 2. Mid-flight task cancellation must release permit via defer
  @async.with_task_group(group => {
    let t = group.spawn(allow_failure=true, () => {
      ignore(
        app.fetch(
          @http.Request::Request(
            meth=@http.Method::Get,
            url="http://localhost/slow",
          ),
        ),
      )
    })
    while !cancel_entered.val {
      cancel_entered_cond.wait()
    }
    assert_eq(limiter.in_flight(), 1)
    // Custom bypass path still succeeds while full
    let m = app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/metrics",
      ),
    )
    assert_eq(m.status, 200)
    t.cancel()
  })
  assert_eq(limiter.in_flight(), 0)

  // Permit is fully usable after cancellation
  let ok = app.fetch(
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/ok"),
  )
  assert_eq(ok.status, 200)
  assert_eq(limiter.in_flight(), 0)
}

///|
async test "repeat_submit_guard atomically claims key, rejects duplicates with 409/429 ProblemDetails, and resets after TTL" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=10_000_000L,
    step_micros=0L,
  )
  let kv = @runtime.MemoryKv::MemoryKv(clock~)
  let execs = Ref(0)
  let app = @core.App::App(clock~).post(
    "/submit",
    options=@core.RouteOptions::RouteOptions(before_handle=[
      @ciallo_resilience.repeat_submit_guard(kv~, interval_ms=3000, key_builder=ctx => {
        let user = ctx.header("x-user-id").unwrap_or("anon")
        let body = ctx.text()
        "\{user}:\{ctx.request().url.path}:\{body}"
      }),
    ]),
    ctx => {
      execs.val += 1
      let body = ctx.text()
      ctx.text_response("accepted:\{execs.val}:\{body}", status=201)
    },
  )

  let mk_req = (user : String, payload : String) => {
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/submit",
      headers=@http.Headers::Headers(entries=[("x-user-id", user)]),
      body=@http.Body::Text(payload),
    )
  }

  // 1. Concurrent burst of 5 identical submissions -> strictly 1 executes, 4 get 409 ProblemDetails
  let statuses : Array[Int32] = []
  let problem_bodies : Array[String] = []
  let ok_bodies : Array[String] = []
  @async.with_task_group(group => {
    for _i in 0..<5 {
      group.spawn_bg(() => {
        let resp = app.fetch(mk_req("u1", "{\"order\":42}"))
        statuses.push(resp.status)
        if resp.status == 201 {
          ok_bodies.push(resp.body.read_all_text())
        } else {
          assert_eq(
            resp.headers.get("content-type"),
            Some("application/problem+json; charset=utf-8"),
          )
          assert_true(resp.headers.get("x-trace-id") is Some(_))
          problem_bodies.push(resp.body.read_all_text())
        }
      })
    }
  })
  assert_eq(execs.val, 1)
  assert_eq(ok_bodies.length(), 1)
  assert_eq(ok_bodies[0], "accepted:1:{\"order\":42}")
  assert_eq(problem_bodies.length(), 4)
  for raw in problem_bodies {
    let prob : @core.ProblemDetails = @json.from_json(@json.parse(raw))
    assert_eq(prob.status, 409)
    assert_eq(prob.title, "Conflict")
    assert_eq(prob.code, "REPEAT_SUBMIT")
    assert_eq(prob.instance, Some("/submit"))
  }

  // 2. Different user or payload succeeds immediately
  let other_user = app.fetch(mk_req("u2", "{\"order\":42}"))
  assert_eq(other_user.status, 201)
  assert_eq(execs.val, 2)

  // 3. Before 3000ms elapses, u1 is still rejected; after 3000ms expires, u1 succeeds again
  clock.advance(2_000_000L)
  assert_eq(app.fetch(mk_req("u1", "{\"order\":42}")).status, 409)
  clock.advance(1_500_000L)
  let after_ttl = app.fetch(mk_req("u1", "{\"order\":42}"))
  assert_eq(after_ttl.status, 201)
  assert_eq(execs.val, 3)

  // 4. Configurable 429 Too Many Requests mode + Retry-After header + empty-key skip
  let app429 = @core.App::App(clock~).post(
    "/fast",
    options=@core.RouteOptions::RouteOptions(before_handle=[
      @ciallo_resilience.repeat_submit_guard(
        kv~,
        interval_ms=1500,
        status=429,
        key_builder=ctx => ctx.header("x-dedup").unwrap_or(""),
      ),
    ]),
    ctx => ctx.text_response("ok"),
  )
  let skip_resp = app429.fetch(
    @http.Request::Request(meth=@http.Method::Post, url="http://localhost/fast"),
  )
  assert_eq(skip_resp.status, 200)
  let first = app429.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/fast",
      headers=@http.Headers::Headers(entries=[("x-dedup", "op-1")]),
    ),
  )
  assert_eq(first.status, 200)
  let dup = app429.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/fast",
      headers=@http.Headers::Headers(entries=[("x-dedup", "op-1")]),
    ),
  )
  assert_eq(dup.status, 429)
  assert_eq(dup.headers.get("retry-after"), Some("2"))
  let prob429 : @core.ProblemDetails = @json.from_json(
    @json.parse(dup.body.read_all_text()),
  )
  assert_eq(prob429.status, 429)
  assert_eq(prob429.title, "Too Many Requests")
  assert_eq(prob429.code, "REPEAT_SUBMIT")

  // 5. KV error fails closed (503) by default, and fails open when fail_open=true
  let failing_kv : &@runtime.KvStore = FailingKv::{ }
  let closed_app = @core.App::App().post(
    "/closed",
    options=@core.RouteOptions::RouteOptions(before_handle=[
      @ciallo_resilience.repeat_submit_guard(kv=failing_kv, key_builder=_ctx => {
        "k"
      }),
    ]),
    ctx => ctx.text_response("ok"),
  )
  assert_eq(
    closed_app.fetch(
      @http.Request::Request(
        meth=@http.Method::Post,
        url="http://localhost/closed",
      ),
    ).status,
    503,
  )
  let open_app = @core.App::App().post(
    "/open",
    options=@core.RouteOptions::RouteOptions(before_handle=[
      @ciallo_resilience.repeat_submit_guard(kv=failing_kv, fail_open=true, key_builder=_ctx => {
        "k"
      }),
    ]),
    ctx => ctx.text_response("ok"),
  )
  assert_eq(
    open_app.fetch(
      @http.Request::Request(
        meth=@http.Method::Post,
        url="http://localhost/open",
      ),
    ).status,
    200,
  )
}

///|
async test "repeat_submit_guard default key_builder skips safe methods and isolates callers and payloads" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=5_000_000L,
    step_micros=0L,
  )
  let kv = @runtime.MemoryKv::MemoryKv(clock~)
  let app = @core.App::App(clock~)
    .on_before_handle(
      scope=@core.Scope::Global,
      @ciallo_resilience.repeat_submit_guard(kv~, interval_ms=2000),
    )
    .get("/items", ctx => ctx.text_response("list"))
    .post("/items", ctx => {
      ctx.text_response("created:\{ctx.text()}", status=201)
    })

  // GET requests are exempt from default key_builder
  assert_eq(
    app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/items",
      ),
    ).status,
    200,
  )
  assert_eq(
    app.fetch(
      @http.Request::Request(
        meth=@http.Method::Get,
        url="http://localhost/items",
      ),
    ).status,
    200,
  )

  // Same caller + same POST payload -> second rejected with 409
  let post_alice = (body : String) => {
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/items",
      headers=@http.Headers::Headers(entries=[("authorization", "Bearer alice")]),
      body=@http.Body::Text(body),
    )
  }
  assert_eq(app.fetch(post_alice("{\"name\":\"a\"}")).status, 201)
  assert_eq(app.fetch(post_alice("{\"name\":\"a\"}")).status, 409)
  // Different payload -> allowed
  assert_eq(app.fetch(post_alice("{\"name\":\"b\"}")).status, 201)
  // Different caller with same payload -> allowed
  let post_bob = @http.Request::Request(
    meth=@http.Method::Post,
    url="http://localhost/items",
    headers=@http.Headers::Headers(entries=[("authorization", "Bearer bob")]),
    body=@http.Body::Text("{\"name\":\"a\"}"),
  )
  assert_eq(app.fetch(post_bob).status, 201)
}
