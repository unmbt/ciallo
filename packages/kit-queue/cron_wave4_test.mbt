///|
priv suberror CronWave4Boom {
  Boom
}

///|
fn is_invalid_auto_cron(expr : StringView) -> Bool {
  try @ciallo_queue.CronExpr::parse_auto(expr) catch {
    @ciallo_queue.QueueError::InvalidCron(_) => true
    _ => false
  } noraise {
    _ => false
  }
}

///|
test "TASK-14: CronExpr::parse_auto dispatches 5-field and 6-field and rejects others" {
  let c5 = @ciallo_queue.CronExpr::parse_auto("  */5 12 * * MON-FRI  ")
  assert_eq(c5.has_seconds(), false)
  assert_eq(c5.second, "0")
  assert_eq(c5.minute, "*/5")

  let c6 = @ciallo_queue.CronExpr::parse_auto("15\t*/5 12 * * ?")
  assert_eq(c6.has_seconds(), true)
  assert_eq(c6.second, "15")
  assert_eq(c6.minute, "*/5")

  assert_true(is_invalid_auto_cron(""))
  assert_true(is_invalid_auto_cron("   "))
  assert_true(is_invalid_auto_cron("* * * *"))
  assert_true(is_invalid_auto_cron("* * * * * * *"))
  assert_true(is_invalid_auto_cron("60 * * * * *"))
}

///|
async test "TASK-14: CronRunner renews lock periodically and stops on finish, error, and cancel" {
  // 1. Normal completion: multiple renewals, stops after handler returns, lock released
  let renews : Ref[Int32] = { val: 0, }
  let renew_cond = @async.Cond::Cond()
  let released : Ref[Bool] = { val: false, }
  let runner = @ciallo_queue.CronRunner::CronRunner(lock_renew_interval_ms=10, on_acquire_lock=_ => {
    Some(
      @ciallo_queue.CronLockGuard::CronLockGuard(() => released.val = true, extend_fn=() => {
        renews.val += 1
        renew_cond.broadcast()
        true
      }),
    )
  })
  ignore(
    runner.schedule(id="long", cron="0 * * * *", _ => {
      while renews.val < 2 {
        renew_cond.wait()
      }
    }),
  )
  let status = runner.trigger_now("long")
  assert_eq(status, @ciallo_queue.CronJobStatus::Succeeded)
  assert_true(released.val)
  let count_after_finish = renews.val
  assert_true(count_after_finish >= 2)
  @async.sleep(50)
  assert_eq(renews.val, count_after_finish)

  // 2. Handler error: stops renewing and releases lock
  let err_renews : Ref[Int32] = { val: 0, }
  let err_cond = @async.Cond::Cond()
  let err_released : Ref[Bool] = { val: false, }
  let err_runner = @ciallo_queue.CronRunner::CronRunner(
    lock_renew_interval_ms=10,
    on_acquire_lock=_ => {
      Some(
        @ciallo_queue.CronLockGuard::CronLockGuard(
          () => err_released.val = true,
          extend_fn=() => {
            err_renews.val += 1
            err_cond.broadcast()
            true
          },
        ),
      )
    },
  )
  ignore(
    err_runner.schedule(id="fail", cron="0 * * * *", _ => {
      while err_renews.val < 1 {
        err_cond.wait()
      }
      raise CronWave4Boom::Boom
    }),
  )
  let err_status = err_runner.trigger_now("fail")
  assert_true(err_status is @ciallo_queue.CronJobStatus::Failed(_))
  assert_true(err_released.val)
  let err_count = err_renews.val
  assert_true(err_count >= 1)
  @async.sleep(50)
  assert_eq(err_renews.val, err_count)

  // 3. Cancellation via on_stop: stops renewing and releases lock via protect_from_cancel
  let cancel_renews : Ref[Int32] = { val: 0, }
  let cancel_cond = @async.Cond::Cond()
  let cancel_released : Ref[Bool] = { val: false, }
  let cancel_runner = @ciallo_queue.CronRunner::CronRunner(
    shutdown_drain_ms=10,
    lock_renew_interval_ms=10,
    on_acquire_lock=_ => {
      Some(
        @ciallo_queue.CronLockGuard::CronLockGuard(
          () => cancel_released.val = true,
          extend_fn=() => {
            cancel_renews.val += 1
            cancel_cond.broadcast()
            true
          },
        ),
      )
    },
  )
  ignore(
    cancel_runner.schedule(id="hang", cron="0 * * * *", _ => {
      @async.sleep(10_000)
    }),
  )
  @async.with_task_group(tg => {
    tg.spawn_bg(allow_failure=true, () => {
      ignore(cancel_runner.trigger_now("hang"))
    })
    while cancel_renews.val < 1 {
      cancel_cond.wait()
    }
    cancel_runner.on_stop()
  })
  assert_true(cancel_released.val)
  let cancel_count = cancel_renews.val
  assert_true(cancel_count >= 1)
  @async.sleep(50)
  assert_eq(cancel_renews.val, cancel_count)
}

///|
async test "TASK-14: CronLockGuard::from_lease integrates with KvDistributedLock and stops renewing on false" {
  let kv = @runtime.MemoryKv::MemoryKv()
  let lock = @runtime.KvDistributedLock::KvDistributedLock(
    kv as &@runtime.KvStore,
    seed=99UL,
  )
  let runner = @ciallo_queue.CronRunner::CronRunner(lock_renew_interval_ms=15, on_acquire_lock=ctx => {
    match lock.try_acquire(key=ctx.job_id, ttl_ms=2_000L) {
      Some(lease) =>
        Some(@ciallo_queue.CronLockGuard::from_lease(lease, ttl_ms=2_000L))
      None => None
    }
  })
  ignore(
    runner.schedule(id="leased", cron="0 * * * *", _ => {
      assert_true(lock.try_acquire(key="leased", ttl_ms=1_000L) is None)
      @async.sleep(40)
    }),
  )
  assert_eq(
    runner.trigger_now("leased"),
    @ciallo_queue.CronJobStatus::Succeeded,
  )
  assert_true(lock.try_acquire(key="leased", ttl_ms=1_000L).unwrap().release())

  // When extend_fn returns false, renewal loop stops cleanly without failing the job
  let calls : Ref[Int32] = { val: 0, }
  let call_cond = @async.Cond::Cond()
  let stop_runner = @ciallo_queue.CronRunner::CronRunner(
    lock_renew_interval_ms=10,
    on_acquire_lock=_ => {
      Some(
        @ciallo_queue.CronLockGuard::CronLockGuard(() => (), extend_fn=() => {
          calls.val += 1
          call_cond.broadcast()
          false
        }),
      )
    },
  )
  ignore(
    stop_runner.schedule(id="lost", cron="0 * * * *", _ => {
      while calls.val < 1 {
        call_cond.wait()
      }
      @async.sleep(40)
    }),
  )
  assert_eq(
    stop_runner.trigger_now("lost"),
    @ciallo_queue.CronJobStatus::Succeeded,
  )
  assert_eq(calls.val, 1)
}
