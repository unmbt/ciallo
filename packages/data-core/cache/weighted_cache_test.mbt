///|
test "WeightedCache enforces LRU eviction order and max_weight_bytes budget" {
  let clock : Ref[Int64] = { val: 1000L, }
  let c : @cache.WeightedCache[String, String] = @cache.WeightedCache::WeightedCache(
    max_weight_bytes=100L,
    max_entry_bytes=80L,
    ttl_ms=0L,
    weight_of=v => v.length().to_int64(),
    now_ms=() => clock.val,
  )
  let s40 = "0123456789012345678901234567890123456789"
  let s20 = "01234567890123456789"
  let s60 = s40 + s20

  assert_true(c.put("a", s40))
  assert_true(c.put("b", s40))
  assert_true(c.put("c", s20))
  assert_eq(c.len(), 3)
  assert_eq(c.weight_bytes(), 100L)

  // Touch "a" so order becomes MRU [a, c, b] LRU
  assert_eq(c.get("a"), Some(s40))

  // Adding "d" (40B) evicts LRU "b" (40B), preserving "a" and "c"
  assert_true(c.put("d", s40))
  assert_eq(c.get("b"), None)
  assert_eq(c.get("a"), Some(s40))
  assert_eq(c.get("c"), Some(s20))
  assert_eq(c.get("d"), Some(s40))
  assert_eq(c.len(), 3)
  assert_eq(c.weight_bytes(), 100L)

  // Order is now MRU [d, c, a] LRU; growing "c" from 20B -> 60B promotes "c" and evicts "a" (40B)
  assert_true(c.put("c", s60))
  assert_eq(c.get("a"), None)
  assert_eq(c.get("c"), Some(s60))
  assert_eq(c.get("d"), Some(s40))
  assert_eq(c.len(), 2)
  assert_eq(c.weight_bytes(), 100L)

  let st = c.stats()
  assert_eq(st.entries, 2)
  assert_eq(st.weight_bytes, 100L)
  assert_eq(st.max_weight_bytes, 100L)
  assert_eq(st.evictions, 2L)
  assert_eq(st.hits, 6L)
  assert_eq(st.misses, 2L)
}

///|
test "WeightedCache enforces max_entry_bytes, prevents stale overwrite, and handles zero/negative weights" {
  let c : @cache.WeightedCache[String, Int64] = @cache.WeightedCache::from_config(
    @cache.WeightedCacheConfig::WeightedCacheConfig(
      max_weight_bytes=100L,
      max_entry_bytes=50L,
      ttl_ms=0L,
    ),
    weight_of=v => v,
  )

  assert_true(c.put("small", 30L))
  assert_eq(c.weight_bytes(), 30L)

  // Entry exceeding max_entry_bytes is rejected and leaves existing entries intact
  assert_false(c.put("too_big", 51L))
  assert_eq(c.get("too_big"), None)
  assert_eq(c.get("small"), Some(30L))
  assert_eq(c.weight_bytes(), 30L)
  assert_eq(c.stats().rejected_oversized, 1L)

  // Overwriting an existing key with an oversized value removes the stale prior entry
  assert_false(c.put("small", 60L))
  assert_eq(c.get("small"), None)
  assert_eq(c.len(), 0)
  assert_eq(c.weight_bytes(), 0L)
  assert_eq(c.stats().rejected_oversized, 2L)

  // Negative weight from estimator is safely clamped to 0L
  assert_true(c.put("neg", -10L))
  assert_eq(c.get("neg"), Some(-10L))
  assert_eq(c.weight_bytes(), 0L)

  // Entry exceeding max_weight_bytes (even if max_entry_bytes is larger) is rejected without wiping cache
  let tight : @cache.WeightedCache[String, Int64] = @cache.WeightedCache::WeightedCache(
    max_weight_bytes=40L,
    max_entry_bytes=100L,
    ttl_ms=0L,
    weight_of=v => v,
  )
  assert_true(tight.put("keep", 25L))
  assert_false(tight.put("wider_than_budget", 41L))
  assert_eq(tight.get("keep"), Some(25L))
  assert_eq(tight.weight_bytes(), 25L)
}

///|
test "WeightedCache TTL expiration, per-entry ttl_ms override, and sweep_expired" {
  let clock : Ref[Int64] = { val: 10_000L, }
  let c : @cache.WeightedCache[String, String] = @cache.WeightedCache::WeightedCache(
    max_weight_bytes=200L,
    max_entry_bytes=100L,
    ttl_ms=500L,
    weight_of=v => v.length().to_int64(),
    now_ms=() => clock.val,
  )

  assert_true(c.put("default_ttl", "hello")) // expires at 10_500
  assert_true(c.put("short_ttl", "fast", ttl_ms=200L)) // expires at 10_200
  assert_true(c.put("long_ttl", "slow", ttl_ms=1000L)) // expires at 11_000
  assert_eq(c.weight_bytes(), 13L)

  // At t=10_199 all entries are still alive
  clock.val = 10_199L
  assert_eq(c.get("short_ttl"), Some("fast"))
  assert_eq(c.get("default_ttl"), Some("hello"))
  assert_eq(c.get("long_ttl"), Some("slow"))

  // At t=10_200 short_ttl lazily expires on get and releases its weight
  clock.val = 10_200L
  assert_eq(c.get("short_ttl"), None)
  assert_eq(c.len(), 2)
  assert_eq(c.weight_bytes(), 9L)
  assert_eq(c.stats().expirations, 1L)

  // Explicit non-positive ttl_ms removes existing key and returns false
  assert_false(c.put("default_ttl", "gone", ttl_ms=0L))
  assert_eq(c.get("default_ttl"), None)
  assert_eq(c.len(), 1)
  assert_eq(c.weight_bytes(), 4L)

  // Add two more entries and test proactive sweep_expired
  assert_true(c.put("e1", "aaaa", ttl_ms=100L)) // expires at 10_300
  assert_true(c.put("e2", "bbbb", ttl_ms=300L)) // expires at 10_500
  clock.val = 10_600L
  assert_eq(c.sweep_expired(), 2)
  assert_eq(c.len(), 1)
  assert_eq(c.weight_bytes(), 4L)
  assert_eq(c.get("long_ttl"), Some("slow"))

  // At t=11_000 long_ttl expires too
  clock.val = 11_000L
  assert_eq(c.sweep_expired(), 1)
  assert_true(c.is_empty())
  assert_eq(c.weight_bytes(), 0L)
}

///|
test "WeightedCache invalidate, remove, clear, and slot reuse maintain pointer invariants" {
  let c : @cache.WeightedCache[Int32, Int64] = @cache.WeightedCache::WeightedCache(
    max_weight_bytes=50L,
    max_entry_bytes=50L,
    ttl_ms=0L,
    weight_of=v => v,
  )

  for i in 0..<20 {
    assert_true(c.put(i, 10L))
  }
  assert_eq(c.len(), 5)
  assert_eq(c.weight_bytes(), 50L)

  // Invalidate middle, head, tail
  assert_true(c.invalidate(17))
  assert_false(c.invalidate(17))
  assert_eq(c.remove(19), Some(10L))
  assert_eq(c.remove(19), None)
  assert_eq(c.remove(15), Some(10L))
  assert_eq(c.len(), 2)
  assert_eq(c.weight_bytes(), 20L)
  assert_eq(c.get(16), Some(10L))
  assert_eq(c.get(18), Some(10L))

  // Re-insert reusing freed slots
  assert_true(c.put(100, 15L))
  assert_true(c.put(101, 15L))
  assert_eq(c.len(), 4)
  assert_eq(c.weight_bytes(), 50L)

  c.clear()
  assert_true(c.is_empty())
  assert_eq(c.len(), 0)
  assert_eq(c.weight_bytes(), 0L)
  assert_eq(c.get(100), None)
}

///|
async test "WeightedCache get_or_load coalesces concurrent misses, never caches errors, and bypasses oversized values" {
  let c : @cache.WeightedCache[String, String] = @cache.WeightedCache::WeightedCache(
    max_weight_bytes=64L,
    max_entry_bytes=32L,
    ttl_ms=60_000L,
    weight_of=v => v.length().to_int64(),
  )

  // 1. 50 concurrent callers on the same missing key trigger loader exactly once
  let loader_calls : Ref[Int32] = { val: 0, }
  let results : Array[String] = []
  @async.with_task_group(group => {
    for _ in 0..<50 {
      group.spawn_bg(() => {
        let v = c.get_or_load("hot", () => {
          loader_calls.val = loader_calls.val + 1
          @async.sleep(15)
          "payload-ok"
        })
        results.push(v)
      })
    }
  })
  assert_eq(loader_calls.val, 1)
  assert_eq(results.length(), 50)
  for r in results {
    assert_eq(r, "payload-ok")
  }
  assert_eq(c.in_flight_count(), 0)
  assert_eq(c.len(), 1)
  assert_eq(c.weight_bytes(), 10L)

  // Subsequent get_or_load hits cache without calling loader
  let cached = c.get_or_load("hot", () => {
    loader_calls.val = loader_calls.val + 1
    "should-not-run"
  })
  assert_eq(cached, "payload-ok")
  assert_eq(loader_calls.val, 1)

  // 2. Concurrent failed load propagates to all waiters and NEVER caches the failure
  let err_calls : Ref[Int32] = { val: 0, }
  let err_count : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for _ in 0..<10 {
      group.spawn_bg(() => {
        ignore(
          c.get_or_load("flaky", () => {
            err_calls.val = err_calls.val + 1
            @async.sleep(10)
            raise @codec.DataError::ConnectionFailed("upstream down")
          }),
        ) catch {
          @codec.DataError::ConnectionFailed(_) =>
            err_count.val = err_count.val + 1
          _ => ()
        }
      })
    }
  })
  assert_eq(err_calls.val, 1)
  assert_eq(err_count.val, 10)
  assert_eq(c.in_flight_count(), 0)
  assert_eq(c.get("flaky"), None)
  assert_eq(c.stats().failed_loads, 1L)

  // Next attempt recovers cleanly
  let recovered = c.get_or_load("flaky", () => "recovered")
  assert_eq(recovered, "recovered")
  assert_eq(c.get("flaky"), Some("recovered"))

  // 3. Oversized loaded value is returned to callers but NOT stored in cache
  let huge = "0123456789012345678901234567890123456789" // 40B > 32B max_entry_bytes
  let got_huge = c.get_or_load("big", () => huge)
  assert_eq(got_huge, huge)
  assert_eq(c.get("big"), None)
  assert_eq(c.stats().rejected_oversized, 1L)
}

///|
async test "WeightedCache get_or_load promotes followers on leader cancel and drops stale populate on invalidate/clear" {
  let c : @cache.WeightedCache[String, String] = @cache.WeightedCache::WeightedCache(
    max_weight_bytes=256L,
    max_entry_bytes=128L,
    ttl_ms=60_000L,
    weight_of=v => v.length().to_int64(),
  )

  // 1. Leader cancellation promotes surviving follower without failing peers
  let calls : Ref[Int32] = { val: 0, }
  let started = @async.Cond::Cond()
  let follower_vals : Array[String] = []
  @async.with_task_group(group => {
    let leader = group.spawn(allow_failure=true, () => {
      c.get_or_load("cancel-me", () => {
        calls.val = calls.val + 1
        started.broadcast()
        @async.sleep(500)
        "cancelled-val"
      })
    })
    while calls.val == 0 {
      started.wait()
    }
    let f1 = group.spawn(() => {
      let v = c.get_or_load("cancel-me", () => {
        calls.val = calls.val + 1
        @async.sleep(15)
        "promoted-val"
      })
      follower_vals.push(v)
    })
    let f2 = group.spawn(() => {
      let v = c.get_or_load("cancel-me", () => {
        calls.val = calls.val + 1
        @async.sleep(15)
        "promoted-val"
      })
      follower_vals.push(v)
    })
    @async.sleep(5)
    leader.cancel()
    ignore(leader.wait()) catch {
      _ => ()
    }
    f1.wait()
    f2.wait()
  })
  assert_eq(calls.val, 2)
  assert_eq(follower_vals, ["promoted-val", "promoted-val"])
  assert_eq(c.get("cancel-me"), Some("promoted-val"))
  assert_eq(c.in_flight_count(), 0)

  // 2. invalidate(key) while loader is in-flight prevents stale populate
  let inv_started = @async.Cond::Cond()
  let inv_flag = Ref(false)
  let inv_res = Ref("")
  @async.with_task_group(group => {
    let load_task = group.spawn(() => {
      let v = c.get_or_load("cfg:v1", () => {
        inv_flag.val = true
        inv_started.broadcast()
        @async.sleep(25)
        "stale-v1"
      })
      inv_res.val = v
    })
    while !inv_flag.val {
      inv_started.wait()
    }
    ignore(c.invalidate("cfg:v1"))
    load_task.wait()
  })
  assert_eq(inv_res.val, "stale-v1")
  assert_eq(c.get("cfg:v1"), None)

  // 3. clear() while loader is in-flight also prevents stale populate
  let clr_started = @async.Cond::Cond()
  let clr_flag = Ref(false)
  let clr_res = Ref("")
  @async.with_task_group(group => {
    let load_task = group.spawn(() => {
      let v = c.get_or_load("cfg:v2", () => {
        clr_flag.val = true
        clr_started.broadcast()
        @async.sleep(25)
        "stale-v2"
      })
      clr_res.val = v
    })
    while !clr_flag.val {
      clr_started.wait()
    }
    c.clear()
    load_task.wait()
  })
  assert_eq(clr_res.val, "stale-v2")
  assert_eq(c.get("cfg:v2"), None)
  assert_eq(c.in_flight_count(), 0)
}
