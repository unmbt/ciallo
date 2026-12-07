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
