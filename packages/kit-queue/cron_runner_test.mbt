///|
fn test_days_from_civil(y0 : Int32, m : Int32, d : Int32) -> Int64 {
  let y = (if m <= 2 { y0 - 1 } else { y0 }).to_int64()
  let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
  let yoe = y - era * 400L
  let mp = (if m > 2 { m - 3 } else { m + 9 }).to_int64()
  let doy = (153L * mp + 2L) / 5L + d.to_int64() - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
fn utc_ms(
  year : Int32,
  month : Int32,
  day : Int32,
  hour : Int32,
  minute : Int32,
  second : Int32,
) -> Int64 {
  let days = test_days_from_civil(year, month, day)
  (
    days * 86_400L +
    hour.to_int64() * 3600L +
    minute.to_int64() * 60L +
    second.to_int64()
  ) *
  1000L
}

///|
fn expect_invalid_cron_5(expr : StringView) -> Bool {
  try @ciallo_queue.CronExpr::parse(expr) catch {
    @ciallo_queue.QueueError::InvalidCron(_) => true
    _ => false
  } noraise {
    _ => false
  }
}

///|
fn expect_invalid_cron_6(expr : StringView) -> Bool {
  try @ciallo_queue.CronExpr::parse_with_seconds(expr) catch {
    @ciallo_queue.QueueError::InvalidCron(_) => true
    _ => false
  } noraise {
    _ => false
  }
}

///|
test "CronExpr 5-field and 6-field parsing and validation" {
  // Valid 5-field expressions
  let c5 = @ciallo_queue.CronExpr::parse("*/15 9-17 * JAN-DEC MON-FRI")
  assert_eq(c5.has_seconds(), false)
  assert_eq(c5.second, "0")
  assert_eq(c5.minute, "*/15")
  assert_eq(c5.hour, "9-17")
  assert_eq(
    c5.matches({
      minute: 30,
      hour: 10,
      day_of_month: 15,
      month: 6,
      day_of_week: 3,
    }),
    true,
  )
  assert_eq(
    c5.matches({
      minute: 30,
      hour: 10,
      day_of_month: 15,
      month: 6,
      day_of_week: 0,
    }),
    false,
  )

  // Sunday = 7 alias and '?' in dom/dow
  let sun7 = @ciallo_queue.CronExpr::parse("0 0 ? * 7")
  assert_eq(
    sun7.matches({
      minute: 0,
      hour: 0,
      day_of_month: 12,
      month: 4,
      day_of_week: 0,
    }),
    true,
  )
  assert_eq(
    sun7.matches({
      minute: 0,
      hour: 0,
      day_of_month: 12,
      month: 4,
      day_of_week: 7,
    }),
    true,
  )

  // Valid 6-field expressions (sec min hour dom month dow)
  let c6 = @ciallo_queue.CronExpr::parse_with_seconds("5/20 0-30/10 8 * * ?")
  assert_eq(c6.has_seconds(), true)
  assert_eq(c6.second, "5/20")
  assert_eq(c6.minute, "0-30/10")

  // Invalid 5-field and 6-field rejections
  assert_eq(expect_invalid_cron_5("* * * *"), true)
  assert_eq(expect_invalid_cron_5("0 * * * * *"), true)
  assert_eq(expect_invalid_cron_5("60 * * * *"), true)
  assert_eq(expect_invalid_cron_5("* 24 * * *"), true)
  assert_eq(expect_invalid_cron_5("* * 0 * *"), true)
  assert_eq(expect_invalid_cron_5("* * 32 * *"), true)
  assert_eq(expect_invalid_cron_5("* * * 13 *"), true)
  assert_eq(expect_invalid_cron_5("* * * * 8"), true)
  assert_eq(expect_invalid_cron_5("*/0 * * * *"), true)
  assert_eq(expect_invalid_cron_5("10-5 * * * *"), true)
  assert_eq(expect_invalid_cron_5("1,,2 * * * *"), true)
  assert_eq(expect_invalid_cron_5("? * * * *"), true)

  assert_eq(expect_invalid_cron_6("* * * * *"), true)
  assert_eq(expect_invalid_cron_6("60 * * * * *"), true)
  assert_eq(expect_invalid_cron_6("*/0 * * * * *"), true)
  assert_eq(expect_invalid_cron_6("* * * * * * *"), true)
}

///|
test "CronExpr next_run_ms and next_n_runs_ms: month-end, leap year, year rollover, UTC+8, and unreachable Feb 30" {
  // 1. Month-end 31st rollover (skips Feb/Apr/Jun/Sep)
  let dom31 = @ciallo_queue.CronExpr::parse("0 0 31 * *")
  let runs_31 = dom31.next_n_runs_ms(
    after_ms=utc_ms(2026, 1, 31, 0, 0, 0),
    count=5,
  )
  assert_eq(runs_31, [
    utc_ms(2026, 3, 31, 0, 0, 0),
    utc_ms(2026, 5, 31, 0, 0, 0),
    utc_ms(2026, 7, 31, 0, 0, 0),
    utc_ms(2026, 8, 31, 0, 0, 0),
    utc_ms(2026, 10, 31, 0, 0, 0),
  ])

  // 2. Leap year Feb 29 (including skipping non-leap century year 2100)
  let leap = @ciallo_queue.CronExpr::parse("0 0 29 2 *")
  let leap_runs = leap.next_n_runs_ms(
    after_ms=utc_ms(2023, 1, 1, 0, 0, 0),
    count=5,
  )
  assert_eq(leap_runs, [
    utc_ms(2024, 2, 29, 0, 0, 0),
    utc_ms(2028, 2, 29, 0, 0, 0),
    utc_ms(2032, 2, 29, 0, 0, 0),
    utc_ms(2036, 2, 29, 0, 0, 0),
    utc_ms(2040, 2, 29, 0, 0, 0),
  ])
  assert_eq(
    leap.next_run_ms(after_ms=utc_ms(2096, 2, 29, 0, 0, 0)),
    Some(utc_ms(2104, 2, 29, 0, 0, 0)),
  )

  // 3. Year rollover with 6-field seconds
  let sec_rollover = @ciallo_queue.CronExpr::parse_with_seconds(
    "*/30 59 23 31 12 *",
  )
  let yr_runs = sec_rollover.next_n_runs_ms(
    after_ms=utc_ms(2026, 12, 31, 23, 59, 0) - 1L,
    count=5,
  )
  assert_eq(yr_runs, [
    utc_ms(2026, 12, 31, 23, 59, 0),
    utc_ms(2026, 12, 31, 23, 59, 30),
    utc_ms(2027, 12, 31, 23, 59, 0),
    utc_ms(2027, 12, 31, 23, 59, 30),
    utc_ms(2028, 12, 31, 23, 59, 0),
  ])

  // 4. UTC+8 (tz_offset_mins=480) across leap-year month boundary and year boundary
  // "0 0 * * *" in UTC+8 = 16:00:00Z of the previous UTC date
  let daily_cn = @ciallo_queue.CronExpr::parse("0 0 * * *")
  let cn_leap_runs = daily_cn.next_n_runs_ms(
    after_ms=utc_ms(2024, 2, 27, 16, 0, 0), // 2024-02-28 00:00:00 +08:00
    count=5,
    tz_offset_mins=480,
  )
  assert_eq(cn_leap_runs, [
    utc_ms(2024, 2, 28, 16, 0, 0), // 2024-02-29 00:00:00 +08:00
    utc_ms(2024, 2, 29, 16, 0, 0), // 2024-03-01 00:00:00 +08:00
    utc_ms(2024, 3, 1, 16, 0, 0), // 2024-03-02 00:00:00 +08:00
    utc_ms(2024, 3, 2, 16, 0, 0), // 2024-03-03 00:00:00 +08:00
    utc_ms(2024, 3, 3, 16, 0, 0), // 2024-03-04 00:00:00 +08:00
  ])
  let cn_year_runs = daily_cn.next_n_runs_ms(
    after_ms=utc_ms(2026, 12, 30, 15, 59, 59), // 2026-12-30 23:59:59 +08:00
    count=5,
    tz_offset_mins=480,
  )
  assert_eq(cn_year_runs, [
    utc_ms(2026, 12, 30, 16, 0, 0), // 2026-12-31 00:00:00 +08:00
    utc_ms(2026, 12, 31, 16, 0, 0), // 2027-01-01 00:00:00 +08:00
    utc_ms(2027, 1, 1, 16, 0, 0), // 2027-01-02 00:00:00 +08:00
    utc_ms(2027, 1, 2, 16, 0, 0), // 2027-01-03 00:00:00 +08:00
    utc_ms(2027, 1, 3, 16, 0, 0), // 2027-01-04 00:00:00 +08:00
  ])

  // 5. Weekdays 09:00 UTC+8 (= 01:00Z): 2026-01-01 is Thursday
  let weekday_cn = @ciallo_queue.CronExpr::parse("0 9 * * MON-FRI")
  let wd_runs = weekday_cn.next_n_runs_ms(
    after_ms=utc_ms(2026, 1, 1, 0, 30, 0),
    count=5,
    tz_offset_mins=480,
  )
  assert_eq(wd_runs, [
    utc_ms(2026, 1, 1, 1, 0, 0), // Thu
    utc_ms(2026, 1, 2, 1, 0, 0), // Fri
    utc_ms(2026, 1, 5, 1, 0, 0), // Mon
    utc_ms(2026, 1, 6, 1, 0, 0), // Tue
    utc_ms(2026, 1, 7, 1, 0, 0), // Wed
  ])

  // 6. Unreachable dates (Feb 30, Feb 31, Apr 31) return None quickly without looping
  let feb30 = @ciallo_queue.CronExpr::parse("0 0 30 2 *")
  assert_eq(feb30.next_run_ms(after_ms=utc_ms(2026, 1, 1, 0, 0, 0)), None)
  assert_eq(
    feb30.next_n_runs_ms(after_ms=utc_ms(2026, 1, 1, 0, 0, 0), count=5),
    [],
  )
  let apr31 = @ciallo_queue.CronExpr::parse("0 0 31 4 *")
  assert_eq(apr31.next_run_ms(after_ms=utc_ms(2026, 1, 1, 0, 0, 0)), None)
  assert_eq(
    daily_cn.next_n_runs_ms(after_ms=utc_ms(2026, 1, 1, 0, 0, 0), count=0),
    [],
  )
}

///|
async test "CronRunner enforces max_concurrent_jobs cap and disallow_concurrent re-entrancy guard" {
  let active = Ref(0)
  let peak = Ref(0)
  let started_cond = @async.Cond::Cond()
  let release_flag = Ref(false)
  let release_cond = @async.Cond::Cond()
  let finish_statuses : Array[(String, @ciallo_queue.CronJobStatus)] = []

  let runner = @ciallo_queue.CronRunner::CronRunner(max_concurrent_jobs=2, on_job_finish=ev => {
    finish_statuses.push((ev.job_id, ev.status))
  })
  let expr = @ciallo_queue.CronExpr::parse_with_seconds("0 0 0 1 1 *")
  for i in 1..<=4 {
    let jid = "cap-\{i}"
    ignore(
      runner.register(
        @ciallo_queue.CronJobSpec::CronJobSpec(
          id=jid,
          expr~,
          disallow_concurrent=false,
          _ctx => {
            active.val = active.val + 1
            if active.val > peak.val {
              peak.val = active.val
            }
            started_cond.broadcast()
            while !release_flag.val {
              release_cond.wait()
            }
            active.val = active.val - 1
          },
        ),
      ),
    )
  }

  // Trigger 4 jobs concurrently -> at most 2 execute simultaneously
  @async.with_task_group(group => {
    for i in 1..<=4 {
      let jid = "cap-\{i}"
      group.spawn_bg(() => {
        let status = runner.trigger_now(jid)
        assert_eq(status, @ciallo_queue.CronJobStatus::Succeeded)
      })
    }
    while active.val < 2 {
      started_cond.wait()
    }
    @async.sleep(20)
    assert_eq(peak.val, 2)
    assert_eq(active.val, 2)
    release_flag.val = true
    release_cond.broadcast()
  })
  assert_eq(peak.val, 2)
  assert_eq(runner.in_flight_count(), 0)

  // Now verify per-job disallow_concurrent=true
  let guard_entered = Ref(false)
  let guard_entered_cond = @async.Cond::Cond()
  let guard_release = Ref(false)
  let guard_release_cond = @async.Cond::Cond()
  let run_count = Ref(0)

  runner.upsert_job(
    @ciallo_queue.CronJobSpec::CronJobSpec(
      id="exclusive",
      expr~,
      disallow_concurrent=true,
      _ctx => {
        run_count.val = run_count.val + 1
        guard_entered.val = true
        guard_entered_cond.broadcast()
        while !guard_release.val {
          guard_release_cond.wait()
        }
      },
    ),
  )

  @async.with_task_group(group => {
    let first = group.spawn(() => runner.trigger_now("exclusive"))
    while !guard_entered.val {
      guard_entered_cond.wait()
    }
    // Overlapping manual trigger must immediately skip
    let second = runner.trigger_now("exclusive")
    assert_eq(second, @ciallo_queue.CronJobStatus::SkippedConcurrent)
    guard_release.val = true
    guard_release_cond.broadcast()
    assert_eq(first.wait(), @ciallo_queue.CronJobStatus::Succeeded)
  })
  assert_eq(run_count.val, 1)
  // Once finished, a subsequent trigger succeeds
  let third = runner.trigger_now("exclusive")
  assert_eq(third, @ciallo_queue.CronJobStatus::Succeeded)
  assert_eq(run_count.val, 2)
}

///|
async test "CronRunner lock hook, observability hooks, and error isolation" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1_700_000_000_000_000L,
    step_micros=0L,
  )
  let allow_lock = Ref(true)
  let lock_acquired = Ref(0)
  let lock_released = Ref(0)
  let started_traces : Array[String] = []
  let finished_events : Array[@ciallo_queue.CronJobFinishEvent] = []

  let runner = @ciallo_queue.CronRunner::CronRunner(
      clock~,
      on_acquire_lock=_ctx => {
        if allow_lock.val {
          lock_acquired.val = lock_acquired.val + 1
          Some(
            @ciallo_queue.CronLockGuard::CronLockGuard(() => {
              lock_released.val = lock_released.val + 1
            }),
          )
        } else {
          None
        }
      },
      on_job_start=ctx => started_traces.push(ctx.trace_id),
      on_job_finish=ev => finished_events.push(ev),
    )
    .schedule(id="ok-job", cron="*/5 * * * *", _ctx => clock.advance(15_000L))
    .schedule(id="fail-job", cron="*/5 * * * *", _ctx => {
      clock.advance(5_000L)
      raise @ciallo_queue.QueueError::BackendFailure("boom")
    })

  // 1. Successful execution acquires and releases lock, records trace_id and elapsed_ms
  assert_eq(
    runner.trigger_now("ok-job"),
    @ciallo_queue.CronJobStatus::Succeeded,
  )
  assert_eq(lock_acquired.val, 1)
  assert_eq(lock_released.val, 1)
  assert_eq(started_traces.length(), 1)
  assert_eq(started_traces[0].length(), 32)
  assert_eq(finished_events.length(), 1)
  assert_eq(finished_events[0].trace_id, started_traces[0])
  assert_eq(finished_events[0].elapsed_ms, 15L)
  assert_eq(finished_events[0].trigger, @ciallo_queue.CronTriggerKind::Manual)

  // 2. Failing execution still releases lock and records Failed status with distinct trace_id
  let fail_status = runner.trigger_now("fail-job")
  match fail_status {
    @ciallo_queue.CronJobStatus::Failed(_) => ()
    _ => fail("expected Failed status")
  }
  assert_eq(lock_acquired.val, 2)
  assert_eq(lock_released.val, 2)
  assert_eq(started_traces.length(), 2)
  assert_not_eq(started_traces[0], started_traces[1])
  assert_eq(finished_events[1].elapsed_ms, 5L)

  // 3. Denied lock skips execution and emits SkippedLock without invoking on_job_start
  allow_lock.val = false
  assert_eq(
    runner.trigger_now("ok-job"),
    @ciallo_queue.CronJobStatus::SkippedLock,
  )
  assert_eq(lock_acquired.val, 2)
  assert_eq(lock_released.val, 2)
  assert_eq(started_traces.length(), 2)
  assert_eq(finished_events.length(), 3)
  assert_eq(finished_events[2].status, @ciallo_queue.CronJobStatus::SkippedLock)
}

///|
async test "CronRunner dynamic upsert/pause/resume/remove and background scheduling with App::start_lifecycles" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=980_000L, // 980ms -> 20ms before 1000ms
    step_micros=0L,
  )
  let ran_log : Array[(String, @ciallo_queue.CronTriggerKind)] = []
  let ran_cond = @async.Cond::Cond()

  let runner = @ciallo_queue.CronRunner::CronRunner(
    name="test-cron",
    clock~,
    shutdown_drain_ms=500,
  )
  let app = @core.App::App().register_lifecycle(runner)

  @async.with_task_group(group => {
    app.start_lifecycles(group~)
    @async.sleep(10)
    assert_eq(runner.list_jobs().length(), 0)

    // Dynamically upsert a 6-field job -> wakes background loop immediately
    let every_sec = @ciallo_queue.CronExpr::parse_with_seconds("* * * * * *")
    runner.upsert_job(
      @ciallo_queue.CronJobSpec::CronJobSpec(
        id="heartbeat",
        name="Heartbeat",
        expr=every_sec,
        ctx => {
          ran_log.push((ctx.job_id, ctx.trigger))
          ran_cond.broadcast()
        },
      ),
    )
    match runner.get_job("heartbeat") {
      Some(info) => {
        assert_eq(info.name, "Heartbeat")
        assert_eq(info.paused, false)
        assert_eq(info.next_run_ms, Some(1000L))
      }
      None => fail("expected heartbeat job")
    }

    // Advance clock to 1000ms and notify -> background loop triggers scheduled run
    clock.advance(20_000L)
    runner.notify_schedule_changed()
    while ran_log.length() < 1 {
      ran_cond.wait()
    }
    assert_eq(
      ran_log[0],
      ("heartbeat", @ciallo_queue.CronTriggerKind::Scheduled),
    )

    // Pause job: scheduled tick at 2000ms must NOT fire, but manual trigger_now still works
    assert_eq(runner.pause_job("heartbeat"), true)
    assert_eq(runner.pause_job("missing"), false)
    match runner.get_job("heartbeat") {
      Some(info) => {
        assert_eq(info.paused, true)
        assert_eq(info.next_run_ms, None)
      }
      None => fail("expected paused heartbeat")
    }
    clock.advance(1_000_000L) // 2000ms
    runner.notify_schedule_changed()
    @async.sleep(20)
    assert_eq(ran_log.length(), 1)

    // Manual trigger works even while paused
    assert_eq(
      runner.trigger_now("heartbeat"),
      @ciallo_queue.CronJobStatus::Succeeded,
    )
    assert_eq(ran_log.length(), 2)
    assert_eq(ran_log[1], ("heartbeat", @ciallo_queue.CronTriggerKind::Manual))

    // Resume job: next_run_ms becomes 3000ms, advancing fires it
    assert_eq(runner.resume_job("heartbeat"), true)
    match runner.get_job("heartbeat") {
      Some(info) => {
        assert_eq(info.paused, false)
        assert_eq(info.next_run_ms, Some(3000L))
      }
      None => fail("expected resumed heartbeat")
    }
    clock.advance(1_000_000L) // 3000ms
    runner.notify_schedule_changed()
    while ran_log.length() < 3 {
      ran_cond.wait()
    }
    assert_eq(
      ran_log[2],
      ("heartbeat", @ciallo_queue.CronTriggerKind::Scheduled),
    )

    // Remove job
    assert_eq(runner.remove_job("heartbeat"), true)
    assert_eq(runner.remove_job("heartbeat"), false)
    assert_eq(runner.get_job("heartbeat"), None)
    let not_found = try runner.trigger_now("heartbeat") catch {
      @ciallo_queue.QueueError::JobNotFound(_) => true
      _ => false
    } noraise {
      _ => false
    }
    assert_eq(not_found, true)

    app.stop_lifecycles()
    assert_eq(runner.is_stopped(), true)
  })
}

///|
async test "CronRunner on_stop drains in-flight jobs and enforces shutdown_drain_ms even inside protect_from_cancel" {
  // Part A: In-flight job completing before shutdown_drain_ms finishes cleanly before on_stop returns
  let entered = Ref(false)
  let entered_cond = @async.Cond::Cond()
  let completed = Ref(false)
  let runner_drain = @ciallo_queue.CronRunner::CronRunner(shutdown_drain_ms=500).schedule(
    id="graceful",
    cron="0 0 1 1 *",
    _ctx => {
      entered.val = true
      entered_cond.broadcast()
      @async.sleep(40)
      completed.val = true
    },
  )

  @async.with_task_group(group => {
    group.spawn_bg(() => ignore(runner_drain.trigger_now("graceful")))
    while !entered.val {
      entered_cond.wait()
    }
    assert_eq(runner_drain.in_flight_count(), 1)
    runner_drain.on_stop()
    assert_eq(completed.val, true)
    assert_eq(runner_drain.in_flight_count(), 0)
  })
  // After stop, new triggers are skipped
  assert_eq(
    runner_drain.trigger_now("graceful"),
    @ciallo_queue.CronJobStatus::SkippedStopping,
  )

  // Part B: Stuck job exceeding shutdown_drain_ms is cancelled even when on_stop is called inside protect_from_cancel
  let stuck_entered = Ref(false)
  let stuck_entered_cond = @async.Cond::Cond()
  let lock_released = Ref(false)
  let runner_timeout = @ciallo_queue.CronRunner::CronRunner(
    shutdown_drain_ms=60,
    on_acquire_lock=_ctx => {
      Some(
        @ciallo_queue.CronLockGuard::CronLockGuard(() => {
          lock_released.val = true
        }),
      )
    },
  ).schedule(id="stuck", cron="0 0 1 1 *", _ctx => {
    stuck_entered.val = true
    stuck_entered_cond.broadcast()
    @async.sleep(5_000)
  })

  @async.with_task_group(group => {
    group.spawn_bg(() => ignore(runner_timeout.trigger_now("stuck")))
    while !stuck_entered.val {
      stuck_entered_cond.wait()
    }
    // Calling on_stop inside protect_from_cancel MUST still enforce shutdown_drain_ms
    // via a non-shielded child task (AGENTS.md invariant).
    @async.protect_from_cancel(() => runner_timeout.on_stop())
    assert_eq(runner_timeout.in_flight_count(), 0)
    assert_eq(lock_released.val, true)
  })
}

///|
async test "CronRunner scheduled disallow_concurrent skips overlapping tick and drains scheduled job on stop" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=980_000L, // 980ms
    step_micros=0L,
  )
  let entered = Ref(false)
  let entered_cond = @async.Cond::Cond()
  let release = Ref(false)
  let release_cond = @async.Cond::Cond()
  let ran_count = Ref(0)
  let skipped_count = Ref(0)
  let skipped_cond = @async.Cond::Cond()

  let runner = @ciallo_queue.CronRunner::CronRunner(
    clock~,
    shutdown_drain_ms=500,
    on_job_finish=ev => {
      if ev.status == @ciallo_queue.CronJobStatus::SkippedConcurrent {
        skipped_count.val = skipped_count.val + 1
        skipped_cond.broadcast()
      }
    },
  ).schedule(
    id="slow-scheduled",
    cron="* * * * * *",
    disallow_concurrent=true,
    _ctx => {
      ran_count.val = ran_count.val + 1
      entered.val = true
      entered_cond.broadcast()
      while !release.val {
        release_cond.wait()
      }
    },
  )

  let app = @core.App::App().register_lifecycle(runner)
  @async.with_task_group(group => {
    app.start_lifecycles(group~)
    // Tick 1 at 1000ms starts running and blocks on release_cond
    clock.advance(20_000L)
    runner.notify_schedule_changed()
    while !entered.val {
      entered_cond.wait()
    }
    assert_eq(runner.in_flight_count(), 1)

    // Tick 2 at 2000ms arrives while tick 1 is still running -> SkippedConcurrent
    clock.advance(1_000_000L)
    runner.notify_schedule_changed()
    while skipped_count.val < 1 {
      skipped_cond.wait()
    }
    assert_eq(ran_count.val, 1)
    assert_eq(skipped_count.val, 1)

    // Release tick 1 slightly after stop begins -> on_stop drains it cleanly
    let stop_task = group.spawn(() => app.stop_lifecycles())
    @async.sleep(20)
    release.val = true
    release_cond.broadcast()
    stop_task.wait()
    assert_eq(runner.in_flight_count(), 0)
    assert_eq(runner.is_stopped(), true)
  })
}
