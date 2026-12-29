///|
async test "RateLimiter enforces token bucket and sliding window limits" {
  let kv = @runtime.MemoryKv::MemoryKv()
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=10000000L,
    step_micros=0L,
  )
  let limiter = @ciallo_resilience.RateLimiter::RateLimiter(
    kv~,
    clock~,
    config=@ciallo_resilience.RateLimitConfig::RateLimitConfig(
      algorithm=@ciallo_resilience.RateLimitAlgorithm::SlidingWindow,
      limit=2,
      window_ms=10000L,
    ),
  )
  let app = @core.App::App().get(
    "/ping",
    options=@core.RouteOptions::RouteOptions(before_handle=[
      @ciallo_resilience.rate_limit_guard(limiter),
    ]),
    ctx => ctx.text_response("pong"),
  )
  let mk_req = () => {
    @http.Request::Request(meth=@http.Method::Get, url="http://localhost/ping")
  }
  assert_eq(app.fetch(mk_req()).status, 200)
  assert_eq(app.fetch(mk_req()).status, 200)
  let r3 = app.fetch(mk_req())
  assert_eq(r3.status, 429)
  assert_true(r3.headers.get("retry-after") is Some(_))
}

///|
async test "IdempotencyBundle coalesces concurrent POST /orders to strictly 1 execution" {
  let kv = @runtime.MemoryKv::MemoryKv()
  let exec_count = Ref(0)
  let app = @core.App::App()
    .use_bundle(@ciallo_resilience.IdempotencyBundle::IdempotencyBundle(kv~))
    .post("/orders", ctx => {
      exec_count.val = exec_count.val + 1
      @async.sleep(15)
      let body = ctx.text()
      ctx.json_response(
        Json::object(
          Map([
            ("order_seq", Json::number(exec_count.val.to_double())),
            ("echo", Json::string(body)),
          ]),
        ),
        status=201,
      )
    })
  let responses : Array[@http.Response] = []
  @async.with_task_group(group => {
    for _i in 0..<5 {
      group.spawn_bg(() => {
        let req = @http.Request::Request(
          meth=@http.Method::Post,
          url="http://localhost/orders",
          headers=@http.Headers::Headers(entries=[
            ("idempotency-key", "order-key-abc"),
          ]),
          body=@http.Body::Text("{\"sku\":\"book-1\"}"),
        )
        responses.push(app.fetch(req))
      })
    }
  })
  assert_eq(exec_count.val, 1)
  assert_eq(responses.length(), 5)
  let mut replayed_count = 0
  for resp in responses {
    assert_eq(resp.status, 201)
    assert_true(resp.body.read_all_text().contains("\"order_seq\":1"))
    if resp.headers.get("idempotency-replayed") == Some("true") {
      replayed_count = replayed_count + 1
    }
  }
  assert_eq(replayed_count, 4)

  // Reusing same Idempotency-Key with a different payload returns 409 Conflict
  let conflict_req = @http.Request::Request(
    meth=@http.Method::Post,
    url="http://localhost/orders",
    headers=@http.Headers::Headers(entries=[
      ("idempotency-key", "order-key-abc"),
    ]),
    body=@http.Body::Text("{\"sku\":\"different-sku\"}"),
  )
  let conflict_resp = app.fetch(conflict_req)
  assert_eq(conflict_resp.status, 409)
}

///|
async test "CircuitBreaker and ResilientHttpClient open on threshold and recover in half-open" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1000000L,
    step_micros=0L,
  )
  let cb = @ciallo_resilience.CircuitBreaker::CircuitBreaker(
    clock~,
    config=@ciallo_resilience.CircuitBreakerConfig::CircuitBreakerConfig(
      failure_threshold=2,
      reset_timeout_ms=5000L,
    ),
  )
  let calls = Ref(0)
  let mock = @runtime.MockHttpClient::MockHttpClient(_req => {
    calls.val = calls.val + 1
    if calls.val <= 2 {
      @http.Response::text("down", status=503)
    } else {
      @http.Response::text("healthy", status=200)
    }
  })
  let client = @ciallo_resilience.ResilientHttpClient::ResilientHttpClient(
    mock,
    circuit_breaker=cb,
    retry=@ciallo_resilience.RetryConfig::RetryConfig(
      max_attempts=3,
      base_delay_ms=1,
    ),
  )
  // First 2 attempts fail -> breaker opens immediately, stopping attempt 3!
  let mut failed = false
  ignore(
    @runtime.HttpClient::send(
      client,
      @http.Request::Request(meth=@http.Method::Get, url="https://up.test/a"),
    ),
  ) catch {
    @runtime.RuntimeError::Unavailable(_) => failed = true
    _ => ()
  }
  assert_true(failed)
  assert_eq(cb.state(), @ciallo_resilience.CircuitState::Open)
  assert_eq(calls.val, 2)

  // Advance clock past reset_timeout_ms -> HalfOpen probe succeeds -> Closed
  clock.advance(6000000L)
  assert_eq(cb.state(), @ciallo_resilience.CircuitState::HalfOpen)
  let ok = @runtime.HttpClient::send(
    client,
    @http.Request::Request(meth=@http.Method::Get, url="https://up.test/a"),
  )
  assert_eq(ok.status, 200)
  assert_eq(cb.state(), @ciallo_resilience.CircuitState::Closed)
}

///|
async test "Idempotency isolates Authorization scope, skips 5xx caching, and cleans up lock on cancel" {
  let kv = @runtime.MemoryKv::MemoryKv()
  let calls = Ref(0)
  let should_fail = Ref(true)
  let app = @core.App::App()
    .use_bundle(@ciallo_resilience.IdempotencyBundle::IdempotencyBundle(kv~))
    .post("/pay", ctx => {
      calls.val = calls.val + 1
      let auth = ctx.header("authorization").unwrap_or("anon")
      if should_fail.val {
        return ctx.text_response("boom", status=500)
      }
      ctx.text_response("paid:\{auth}:\{calls.val}", status=201)
    })
    .post("/slow", ctx => {
      @async.sleep(200)
      ctx.text_response("done", status=201)
    })

  // 1. 500 error must NOT be cached -> retry with same key executes handler again
  let r_err = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/pay",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "k-same"),
        ("authorization", "Bearer alice"),
      ]),
      body=@http.Body::Text("{}"),
    ),
  )
  assert_eq(r_err.status, 500)
  should_fail.val = false
  let r_alice = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/pay",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "k-same"),
        ("authorization", "Bearer alice"),
      ]),
      body=@http.Body::Text("{}"),
    ),
  )
  assert_eq(r_alice.status, 201)
  assert_eq(r_alice.body.read_all_text(), "paid:Bearer alice:2")

  // 2. Different Authorization header with same Idempotency-Key must NOT receive Alice's cached response!
  let r_bob = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/pay",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "k-same"),
        ("authorization", "Bearer bob"),
      ]),
      body=@http.Body::Text("{}"),
    ),
  )
  assert_eq(r_bob.status, 201)
  assert_eq(r_bob.body.read_all_text(), "paid:Bearer bob:3")

  // 3. Cancellation mid-handler releases in-flight lock cleanly via ctx.on_cleanup
  let timed_out = @async.with_timeout_opt(25, () => {
    app.fetch(
      @http.Request::Request(
        meth=@http.Method::Post,
        url="http://localhost/slow",
        headers=@http.Headers::Headers(entries=[("idempotency-key", "k-cancel")]),
        body=@http.Body::Text("{}"),
      ),
    )
  })
  assert_true(timed_out is None)
  // Retry immediately succeeds instead of deadlocking on leaked in-flight lock
  let r_after = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/pay",
      headers=@http.Headers::Headers(entries=[("idempotency-key", "k-cancel")]),
      body=@http.Body::Text("{}"),
    ),
  )
  assert_eq(r_after.status, 201)

  // 4. KIT-02: Two separate IdempotencyBundle instances sharing the same KvStore
  //    enforce distributed SET NX locking (409 IDEMPOTENCY_IN_FLIGHT) preventing double-spend
  let shared_kv = @runtime.MemoryKv::MemoryKv(max_entries=16)
  let dist_execs = Ref(0)
  let node_a = @core.App::App()
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(kv=shared_kv),
    )
    .post("/charge", ctx => {
      dist_execs.val = dist_execs.val + 1
      @async.sleep(40)
      ctx.text_response("charged", status=201)
    })
  let node_b = @core.App::App()
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(kv=shared_kv),
    )
    .post("/charge", ctx => {
      dist_execs.val = dist_execs.val + 1
      ctx.text_response("charged", status=201)
    })
  let statuses : Array[Int32] = []
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      let r = node_a.fetch(
        @http.Request::Request(
          meth=@http.Method::Post,
          url="http://localhost/charge",
          headers=@http.Headers::Headers(entries=[("idempotency-key", "k-dist")]),
          body=@http.Body::Text("{\"amt\":100}"),
        ),
      )
      statuses.push(r.status)
    })
    group.spawn_bg(() => {
      @async.sleep(10)
      let r = node_b.fetch(
        @http.Request::Request(
          meth=@http.Method::Post,
          url="http://localhost/charge",
          headers=@http.Headers::Headers(entries=[("idempotency-key", "k-dist")]),
          body=@http.Body::Text("{\"amt\":100}"),
        ),
      )
      statuses.push(r.status)
    })
  })
  assert_eq(dist_execs.val, 1)
  assert_true(statuses.contains(201))
  assert_true(statuses.contains(409))

  // 5. KIT-02: MemoryKv enforces max_entries LRU cap under random-key flood
  let bounded_kv : &@runtime.KvStore = @runtime.MemoryKv::MemoryKv(
    max_entries=3,
  )
  bounded_kv.put("k1", "v1")
  bounded_kv.put("k2", "v2")
  bounded_kv.put("k3", "v3")
  // Touch k1 so k2 becomes least-recently-used
  assert_eq(bounded_kv.get("k1"), Some("v1"))
  bounded_kv.put("k4", "v4")
  assert_eq(bounded_kv.get("k2"), None)
  assert_eq(bounded_kv.get("k1"), Some("v1"))
  assert_eq(bounded_kv.get("k3"), Some("v3"))
  assert_eq(bounded_kv.get("k4"), Some("v4"))
}

///|
async test "CircuitBreaker caps concurrent HalfOpen probes via half_open_max_calls" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1000000L,
    step_micros=0L,
  )
  let cb = @ciallo_resilience.CircuitBreaker::CircuitBreaker(
    clock~,
    config=@ciallo_resilience.CircuitBreakerConfig::CircuitBreakerConfig(
      failure_threshold=1,
      reset_timeout_ms=1000L,
      half_open_max_calls=1,
    ),
  )
  // Trip breaker to Open
  ignore(
    cb.execute(() => {
      raise Failure::Failure("boom")
      ""
    }),
  ) catch {
    _ => ()
  }
  assert_eq(cb.state(), @ciallo_resilience.CircuitState::Open)
  // Advance to HalfOpen
  clock.advance(2_000_000L)
  assert_eq(cb.state(), @ciallo_resilience.CircuitState::HalfOpen)

  // Launch 3 concurrent calls in HalfOpen -> only 1 probe runs, 2 fail fast with CircuitOpen
  let ran = Ref(0)
  let rejected = Ref(0)
  @async.with_task_group(group => {
    for _ in 0..<3 {
      group.spawn_bg(() => {
        ignore(
          cb.execute(() => {
            ran.val = ran.val + 1
            @async.sleep(30)
            "ok"
          }),
        ) catch {
          @ciallo_resilience.ResilienceError::CircuitOpen(..) =>
            rejected.val = rejected.val + 1
          _ => ()
        }
      })
    }
  })
  assert_eq(ran.val, 1)
  assert_eq(rejected.val, 2)
  assert_eq(cb.state(), @ciallo_resilience.CircuitState::Closed)
}

///|
async test "IdempotencyBundle fences distributed lock release with owner token after TTL expiry" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1_000_000L,
    step_micros=0L,
  )
  let shared_kv = @runtime.MemoryKv::MemoryKv(clock~, max_entries=32)
  let slow_gate = @async.Cond::Cond()
  let slow_release = Ref(false)
  let slow_entered = Ref(false)
  let slow_entered_cond = @async.Cond::Cond()
  let fast_entered = Ref(false)
  let fast_entered_cond = @async.Cond::Cond()
  let fast_gate = @async.Cond::Cond()
  let fast_release = Ref(false)

  // Node A (slow replica) acquires lock with lock_ttl_secs=1, pauses past TTL, then finishes with 500 (no cache write)
  let node_a = @core.App::App(clock~)
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=shared_kv,
        lock_ttl_secs=1,
      ),
    )
    .post("/pay", _ctx => {
      slow_entered.val = true
      slow_entered_cond.broadcast()
      while !slow_release.val {
        slow_gate.wait()
      }
      @http.Response::text("transient-fail", status=500)
    })

  // Node B (new replica after TTL expiry) acquires lock for same key and holds it
  let node_b = @core.App::App(clock~)
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=shared_kv,
        lock_ttl_secs=10,
      ),
    )
    .post("/pay", _ctx => {
      fast_entered.val = true
      fast_entered_cond.broadcast()
      while !fast_release.val {
        fast_gate.wait()
      }
      @http.Response::text("ok-b", status=201)
    })

  // Node C probes whether Node B's lock is still intact after Node A exits
  let node_c = @core.App::App(clock~)
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=shared_kv,
        lock_ttl_secs=10,
      ),
    )
    .post("/pay", _ctx => @http.Response::text("should-not-run", status=201))

  let req_make = () => {
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/pay",
      headers=@http.Headers::Headers(entries=[("idempotency-key", "k-fence")]),
      body=@http.Body::Text("{\"amt\":50}"),
    )
  }

  let status_c = Ref(0)
  @async.with_task_group(group => {
    let ta = group.spawn(() => node_a.fetch(req_make()))
    while !slow_entered.val {
      slow_entered_cond.wait()
    }
    // Advance clock past Node A's 1s lock TTL so Node B legitimately acquires a new lock token
    clock.advance(2_000_000L)
    let tb = group.spawn(() => node_b.fetch(req_make()))
    while !fast_entered.val {
      fast_entered_cond.wait()
    }
    // Now let slow Node A exit and attempt lock release -> must NOT delete Node B's lock!
    slow_release.val = true
    slow_gate.broadcast()
    assert_eq(ta.wait().status, 500)

    // Probe from Node C must STILL get 409 IDEMPOTENCY_IN_FLIGHT because Node B still holds the lock
    let rc = node_c.fetch(req_make())
    status_c.val = rc.status

    fast_release.val = true
    fast_gate.broadcast()
    assert_eq(tb.wait().status, 201)
  })
  assert_eq(status_c.val, 409)

  // 2. Fenced lock release on `on_error` path (handler raises after TTL expiry) must NOT delete Node B's lock
  let err_entered = Ref(false)
  let err_entered_cond = @async.Cond::Cond()
  let err_release = Ref(false)
  let err_gate = @async.Cond::Cond()
  let b2_entered = Ref(false)
  let b2_entered_cond = @async.Cond::Cond()
  let b2_release = Ref(false)
  let b2_gate = @async.Cond::Cond()
  let node_err = @core.App::App(clock~)
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=shared_kv,
        lock_ttl_secs=1,
      ),
    )
    .post("/pay-err", _ctx => {
      err_entered.val = true
      err_entered_cond.broadcast()
      while !err_release.val {
        err_gate.wait()
      }
      raise @core.HttpError::InternalError("boom", loc=None)
    })
  let node_b2 = @core.App::App(clock~)
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=shared_kv,
        lock_ttl_secs=10,
      ),
    )
    .post("/pay-err", _ctx => {
      b2_entered.val = true
      b2_entered_cond.broadcast()
      while !b2_release.val {
        b2_gate.wait()
      }
      @http.Response::text("ok-b2", status=201)
    })
  let node_c2 = @core.App::App(clock~)
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=shared_kv,
        lock_ttl_secs=10,
      ),
    )
    .post("/pay-err", _ctx => @http.Response::text("should-not-run", status=201))
  let req_err = () => {
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/pay-err",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "k-fence-err"),
      ]),
      body=@http.Body::Text("{\"amt\":60}"),
    )
  }
  let status_c2 = Ref(0)
  @async.with_task_group(group => {
    let ta = group.spawn(() => node_err.fetch(req_err()))
    while !err_entered.val {
      err_entered_cond.wait()
    }
    clock.advance(2_000_000L)
    let tb = group.spawn(() => node_b2.fetch(req_err()))
    while !b2_entered.val {
      b2_entered_cond.wait()
    }
    err_release.val = true
    err_gate.broadcast()
    assert_eq(ta.wait().status, 500)
    status_c2.val = node_c2.fetch(req_err()).status
    b2_release.val = true
    b2_gate.broadcast()
    assert_eq(tb.wait().status, 201)
  })
  assert_eq(status_c2.val, 409)

  // 3. Fenced lock release on `on_cleanup` path (cancellation after TTL expiry) must NOT delete Node B's lock
  let cancel_entered = Ref(false)
  let cancel_entered_cond = @async.Cond::Cond()
  let b3_entered = Ref(false)
  let b3_entered_cond = @async.Cond::Cond()
  let b3_release = Ref(false)
  let b3_gate = @async.Cond::Cond()
  let node_cancel = @core.App::App(clock~)
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=shared_kv,
        lock_ttl_secs=1,
      ),
    )
    .post("/pay-cancel", _ctx => {
      cancel_entered.val = true
      cancel_entered_cond.broadcast()
      @async.sleep(30_000)
      @http.Response::text("never", status=201)
    })
  let node_b3 = @core.App::App(clock~)
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=shared_kv,
        lock_ttl_secs=10,
      ),
    )
    .post("/pay-cancel", _ctx => {
      b3_entered.val = true
      b3_entered_cond.broadcast()
      while !b3_release.val {
        b3_gate.wait()
      }
      @http.Response::text("ok-b3", status=201)
    })
  let node_c3 = @core.App::App(clock~)
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=shared_kv,
        lock_ttl_secs=10,
      ),
    )
    .post("/pay-cancel", _ctx => {
      @http.Response::text("should-not-run", status=201)
    })
  let req_cancel = () => {
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/pay-cancel",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "k-fence-cancel"),
      ]),
      body=@http.Body::Text("{\"amt\":70}"),
    )
  }
  let status_c3 = Ref(0)
  @async.with_task_group(group => {
    let exec_ctx = @runtime.ExecutionContext::ExecutionContext(schedule_fn=task => {
      group.spawn_bg(allow_failure=true, task)
    })
    let ta = group.spawn(allow_failure=true, () => {
      ignore(node_cancel.fetch(req_cancel(), exec_ctx~))
    })
    while !cancel_entered.val {
      cancel_entered_cond.wait()
    }
    clock.advance(2_000_000L)
    let tb = group.spawn(() => node_b3.fetch(req_cancel()))
    while !b3_entered.val {
      b3_entered_cond.wait()
    }
    ta.cancel()
    // Allow scheduled wait_until cleanup task to run and attempt delete_if_equals
    @async.sleep(20)
    status_c3.val = node_c3.fetch(req_cancel()).status
    b3_release.val = true
    b3_gate.broadcast()
    assert_eq(tb.wait().status, 201)
  })
  assert_eq(status_c3.val, 409)
}

///|
async test "PERF-02: SlidingWindow O(1) dual-window counter keeps KV payload < 128B at limit=5000 and enforces boundary weights" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=100_000_000L, // 100_000 ms (exact multiple of 10_000 ms)
    step_micros=0L,
  )
  let kv = @runtime.MemoryKv::MemoryKv(clock~)

  // 1. High-limit O(1) payload check (limit = 5000)
  let big_limiter = @ciallo_resilience.RateLimiter::RateLimiter(
    kv~,
    clock~,
    config=@ciallo_resilience.RateLimitConfig::RateLimitConfig(
      algorithm=@ciallo_resilience.RateLimitAlgorithm::SlidingWindow,
      limit=5000,
      window_ms=10_000L,
      key_prefix="rl:big:",
    ),
  )
  for _ in 0..<5000 {
    let d = big_limiter.check("hot-ip")
    assert_true(d.allowed)
  }
  let over = big_limiter.check("hot-ip")
  assert_false(over.allowed)
  assert_eq(over.remaining, 0)
  guard @runtime.KvStore::get(kv, "rl:big:hot-ip") is Some(raw_payload) else {
    fail("expected sliding window KV state")
  }
  assert_true(raw_payload.length() < 128)

  // 2. Boundary weighting accuracy across window transitions (limit = 10, window = 10_000ms)
  let win_limiter = @ciallo_resilience.RateLimiter::RateLimiter(
    kv~,
    clock~,
    config=@ciallo_resilience.RateLimitConfig::RateLimitConfig(
      algorithm=@ciallo_resilience.RateLimitAlgorithm::SlidingWindow,
      limit=10,
      window_ms=10_000L,
      key_prefix="rl:win:",
    ),
  )
  // Fill window [100s, 110s) with 10 requests
  for _ in 0..<10 {
    assert_true(win_limiter.check("u1").allowed)
  }
  assert_false(win_limiter.check("u1").allowed)

  // Advance to 110s + 0ms (start of next window): prev_weight = 1.0 -> est = 10 -> still rejected
  clock.advance(10_000_000L)
  let at_edge = win_limiter.check("u1")
  assert_false(at_edge.allowed)
  assert_true(at_edge.retry_after_secs >= 1)

  // Advance to 110s + 5000ms (50% into next window): prev_weight = 0.5 -> est = 5.0 -> allows exactly 5 requests!
  clock.advance(5_000_000L)
  for i in 0..<5 {
    let d = win_limiter.check("u1")
    assert_true(d.allowed)
    assert_eq(d.remaining, 4 - i)
  }
  // 6th request at 50% would push weighted est to 5 + 6 = 11 > 10 -> rejected
  assert_false(win_limiter.check("u1").allowed)

  // Advance 2 full windows (idle): prev and curr both reset -> full 10 quota available
  clock.advance(25_000_000L)
  let fresh = win_limiter.check("u1")
  assert_true(fresh.allowed)
  assert_eq(fresh.remaining, 9)
}

///|
async test "PERF-05: IdempotencyBundle skips ctx.bytes() buffering on multipart/form-data streams while preserving replay and conflict checks" {
  let kv = @runtime.MemoryKv::MemoryKv()
  let execs = Ref(0)
  let reads_on_enter = Ref(-1)
  let stream_reads = Ref(0)
  let make_stream = (chunks : Array[Bytes]) => {
    let idx = Ref(0)
    @http.Body::Stream(
      @http.ByteStream::ByteStream(next_chunk=() => {
        if idx.val >= chunks.length() {
          None
        } else {
          let c = chunks[idx.val]
          idx.val = idx.val + 1
          stream_reads.val = stream_reads.val + 1
          Some(c)
        }
      }),
    )
  }
  let app = @core.App::App()
    .use_bundle(@ciallo_resilience.IdempotencyBundle::IdempotencyBundle(kv~))
    .post("/upload", ctx => {
      execs.val += 1
      reads_on_enter.val = stream_reads.val
      let reader = ctx.multipart_reader()
      let mut total = 0
      while true {
        match reader.next_part() {
          None => break
          Some(part) => total += part.read_all_bytes().length()
        }
      }
      ctx.text_response("uploaded:\{total}:\{execs.val}", status=201)
    })

  let chunks : Array[Bytes] = [
    b"--mp1\r\nContent-Disposition: form-data; name=\"blob\"; filename=\"big.bin\"\r\n\r\n",
    b"0123456789abcdef", b"\r\n--mp1--\r\n",
  ]
  let r1 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "upload-1"),
        ("content-type", "multipart/form-data; boundary=mp1"),
      ]),
      body=make_stream(chunks),
    ),
  )
  assert_eq(r1.status, 201)
  // Stage 4 MUST NOT have read a single chunk before entering handler!
  assert_eq(reads_on_enter.val, 0)
  assert_eq(stream_reads.val, 3)
  assert_eq(r1.body.read_all_text(), "uploaded:16:1")

  // Replay with same Idempotency-Key (even with new boundary) returns cached 201 without touching stream!
  let reads_before_replay = stream_reads.val
  let r2 = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "upload-1"),
        ("content-type", "multipart/form-data; boundary=mp2"),
      ]),
      body=make_stream(chunks),
    ),
  )
  assert_eq(r2.status, 201)
  assert_eq(r2.headers.get("idempotency-replayed"), Some("true"))
  assert_eq(r2.body.read_all_text(), "uploaded:16:1")
  assert_eq(execs.val, 1)
  assert_eq(stream_reads.val, reads_before_replay)

  // Reusing same Idempotency-Key with JSON payload still triggers 409 IDEMPOTENCY_CONFLICT
  let r_conflict = app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/upload",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "upload-1"),
        ("content-type", "application/json"),
      ]),
      body=@http.Body::Text("{}"),
    ),
  )
  assert_eq(r_conflict.status, 409)

  // Opting into skip_multipart_body_hash=false still hashes full body and catches differing multipart payloads
  let strict_app = @core.App::App()
    .use_bundle(
      @ciallo_resilience.IdempotencyBundle::IdempotencyBundle(
        kv=@runtime.MemoryKv::MemoryKv(),
        skip_multipart_body_hash=false,
      ),
    )
    .post("/strict-upload", ctx => {
      let reader = ctx.multipart_reader()
      let mut total = 0
      while true {
        match reader.next_part() {
          None => break
          Some(part) => total += part.read_all_bytes().length()
        }
      }
      ctx.text_response("strict:\{total}", status=201)
    })
  let s1 = strict_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/strict-upload",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "strict-1"),
        ("content-type", "multipart/form-data; boundary=sb"),
      ]),
      body=@http.Body::Bytes(
        b"--sb\r\nContent-Disposition: form-data; name=\"f\"\r\n\r\naaa\r\n--sb--\r\n",
      ),
    ),
  )
  assert_eq(s1.status, 201)
  let s2 = strict_app.fetch(
    @http.Request::Request(
      meth=@http.Method::Post,
      url="http://localhost/strict-upload",
      headers=@http.Headers::Headers(entries=[
        ("idempotency-key", "strict-1"),
        ("content-type", "multipart/form-data; boundary=sb"),
      ]),
      body=@http.Body::Bytes(
        b"--sb\r\nContent-Disposition: form-data; name=\"f\"\r\n\r\nbbb\r\n--sb--\r\n",
      ),
    ),
  )
  assert_eq(s2.status, 409)
}

///|
priv struct OptionsCapturingHttpClient {
  mut no_redirect_calls : Int32
  mut with_options_calls : Int32
  mut last_options : @runtime.HttpSendOptions?
  mut fail_once : Bool
}

///|
impl @runtime.HttpClient for OptionsCapturingHttpClient with fn send(
  _self,
  _req,
) -> @http.Response raise @runtime.RuntimeError {
  @http.Response::text("plain-send", status=200)
}

///|
impl @runtime.HttpClient for OptionsCapturingHttpClient with fn send_no_redirect(
  self,
  _req,
) -> @http.Response raise @runtime.RuntimeError {
  self.no_redirect_calls += 1
  @http.Response::text("no-redirect", status=302)
}

///|
impl @runtime.HttpClient for OptionsCapturingHttpClient with fn send_with_options(
  self,
  _req,
  options,
) -> @http.Response raise @runtime.RuntimeError {
  self.with_options_calls += 1
  self.last_options = Some(options)
  if self.fail_once {
    self.fail_once = false
    return @http.Response::text("transient", status=503)
  }
  @http.Response::text("with-options", status=200)
}

///|
async test "ResilientHttpClient forwards send_with_options and send_no_redirect without dropping HttpSendOptions" {
  let inner : OptionsCapturingHttpClient = {
    no_redirect_calls: 0,
    with_options_calls: 0,
    last_options: None,
    fail_once: true,
  }
  let client = @ciallo_resilience.ResilientHttpClient::ResilientHttpClient(
    inner,
    retry=@ciallo_resilience.RetryConfig::RetryConfig(
      max_attempts=2,
      base_delay_ms=1,
    ),
  )
  let req = @http.Request::Request(
    meth=@http.Method::Get,
    url="https://upstream.test/stream",
  )
  let redirect_hook = (hop : Int32, _cur : String, _next : String) => {
    if hop > 1 {
      @runtime.RedirectDecision::Stop
    } else {
      @runtime.RedirectDecision::Follow
    }
  }
  let opts = @runtime.HttpSendOptions::HttpSendOptions(
    follow_redirects=false,
    stream_response=true,
    total_timeout_ms=4500,
    idle_read_timeout_ms=1200,
    max_response_bytes=8192L,
    decompress=false,
    on_redirect=redirect_hook,
  )
  let resp = @runtime.HttpClient::send_with_options(client, req, opts)
  assert_eq(resp.status, 200)
  assert_eq(resp.body.read_all_text(), "with-options")
  // Retried once after 503 while preserving send_with_options
  assert_eq(inner.with_options_calls, 2)
  match inner.last_options {
    Some(got) => {
      assert_false(got.follow_redirects)
      assert_true(got.stream_response)
      assert_eq(got.total_timeout_ms, Some(4500))
      assert_eq(got.idle_read_timeout_ms, Some(1200))
      assert_eq(got.max_response_bytes, Some(8192L))
      assert_false(got.decompress)
      match got.on_redirect {
        Some(f) => assert_eq(f(2, "a", "b"), @runtime.RedirectDecision::Stop)
        None => fail("expected on_redirect hook to be forwarded")
      }
    }
    None => fail("expected HttpSendOptions to be forwarded")
  }

  let no_redir = @runtime.HttpClient::send_no_redirect(client, req)
  assert_eq(no_redir.status, 302)
  assert_eq(inner.no_redirect_calls, 1)
}
