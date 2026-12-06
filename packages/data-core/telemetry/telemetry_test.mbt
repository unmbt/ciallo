///|
test "inject_sql_commenter formats and escapes W3C traceparent and loc" {
  let sql = @telemetry.inject_sql_commenter(
    "SELECT * FROM users WHERE id = $1",
    traceparent="00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    source_loc="src/users.mbt:42:5",
    route="/users/:id",
  )
  assert_true(
    sql.contains(
      "traceparent='00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01'",
    ),
  )
  assert_true(sql.contains("loc='src%2Fusers.mbt:42:5'"))
  assert_true(sql.contains("route='%2Fusers%2F:id'"))
  assert_true(sql.has_suffix(" */"))

  let unchanged = @telemetry.inject_sql_commenter("SELECT 1")
  assert_eq(unchanged, "SELECT 1")
}

///|
async test "SingleFlight coalesces 100 concurrent callers into 1 loader call" {
  let sf : @telemetry.SingleFlight[Int32] = @telemetry.SingleFlight::SingleFlight()
  let calls : Ref[Int32] = { val: 0, }
  let results : Array[Int32] = []
  @async.with_task_group(group => {
    for _ in 0..<100 {
      group.spawn_bg(() => {
        let v = sf.do_once("user:42", () => {
          calls.val = calls.val + 1
          @async.sleep(10)
          42
        })
        results.push(v)
      })
    }
  })
  assert_eq(calls.val, 1)
  assert_eq(results.length(), 100)
  for r in results {
    assert_eq(r, 42)
  }
  assert_eq(sf.in_flight_count(), 0)
}

///|
async test "SingleFlight propagates error and cleans up for retry" {
  let sf : @telemetry.SingleFlight[String] = @telemetry.SingleFlight::SingleFlight()
  let err_count : Ref[Int32] = { val: 0, }
  @async.with_task_group(group => {
    for _ in 0..<5 {
      group.spawn_bg(() => {
        let ok = try {
          ignore(
            sf.do_once("k1", () => {
              @async.sleep(5)
              raise @codec.DataError::ConnectionFailed("boom")
            }),
          )
          true
        } catch {
          _ => {
            err_count.val = err_count.val + 1
            false
          }
        }
        assert_false(ok)
      })
    }
  })
  assert_eq(err_count.val, 5)
  assert_eq(sf.in_flight_count(), 0)
  let recovered = sf.do_once("k1", () => "ok")
  assert_eq(recovered, "ok")
}

///|
test "strip_sql_commenter_traceparent preserves static tags and user comments while stripping dynamic traceparent" {
  let plain = "SELECT * FROM users WHERE id = $1"
  assert_true(
    physical_equal(@telemetry.strip_sql_commenter_traceparent(plain), plain),
  )

  let with_all = @telemetry.inject_sql_commenter(
    plain,
    traceparent="00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    source_loc="src/users.mbt:42:5",
    route="/users/:id",
  )
  assert_eq(
    @telemetry.strip_sql_commenter_traceparent(with_all),
    "SELECT * FROM users WHERE id = $1 /* route='%2Fusers%2F:id',loc='src%2Fusers.mbt:42:5' */",
  )

  let trace_only = @telemetry.inject_sql_commenter(
    plain,
    traceparent="00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
  )
  assert_eq(@telemetry.strip_sql_commenter_traceparent(trace_only), plain)

  // Arbitrary user SQL comment must remain untouched
  let user_comment = "SELECT 1 /* custom user hint */"
  assert_eq(
    @telemetry.strip_sql_commenter_traceparent(user_comment),
    user_comment,
  )

  // Adversarial edge cases: delimiter inside value, nested comment, or inside single-quoted SQL string
  let sneaky_delim = "SELECT 1 /* traceparent='a*/' */"
  assert_eq(
    @telemetry.strip_sql_commenter_traceparent(sneaky_delim),
    sneaky_delim,
  )
  let nested_comment = "SELECT 1 /* outer /* traceparent='1' */"
  assert_eq(
    @telemetry.strip_sql_commenter_traceparent(nested_comment),
    nested_comment,
  )
  let in_literal = "SELECT 'hello /* traceparent=''1'' */"
  assert_eq(@telemetry.strip_sql_commenter_traceparent(in_literal), in_literal)
}

///|
async test "SingleFlight promotes surviving follower when leader task is cancelled" {
  let sf : @telemetry.SingleFlight[String] = @telemetry.SingleFlight::SingleFlight()
  let loader_calls : Ref[Int32] = { val: 0, }
  let leader_started = @async.Cond::Cond()
  let follower_results : Array[String] = []

  @async.with_task_group(group => {
    let leader = group.spawn(allow_failure=true, () => {
      sf.do_once("hot-key", () => {
        loader_calls.val += 1
        leader_started.broadcast()
        @async.sleep(500)
        "from-cancelled-leader"
      })
    })
    while loader_calls.val == 0 {
      leader_started.wait()
    }
    let f1 = group.spawn(() => {
      let v = sf.do_once("hot-key", () => {
        loader_calls.val += 1
        @async.sleep(15)
        "from-promoted-follower"
      })
      follower_results.push(v)
    })
    let f2 = group.spawn(() => {
      let v = sf.do_once("hot-key", () => {
        loader_calls.val += 1
        @async.sleep(15)
        "from-promoted-follower"
      })
      follower_results.push(v)
    })
    @async.sleep(5)
    // Cancel the original leader; followers must NOT fail — one promotes and both succeed!
    leader.cancel()
    ignore(leader.wait()) catch {
      _ => ()
    }
    f1.wait()
    f2.wait()
  })

  assert_eq(loader_calls.val, 2)
  assert_eq(follower_results, [
    "from-promoted-follower", "from-promoted-follower",
  ])
  assert_eq(sf.in_flight_count(), 0)
}
