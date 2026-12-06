///|
async test "MemoryJobQueue supports delayed delivery, retries, idempotency, and DLQ" {
  let clock = @runtime.FixedClock::FixedClock(
    start_micros=1000000L,
    step_micros=0L,
  )
  let q = @ciallo_queue.MemoryJobQueue::MemoryJobQueue(clock~)
  let id1 = q.enqueue(
    queue="emails",
    payload=Json::string("welcome"),
    options=@ciallo_queue.EnqueueOptions::EnqueueOptions(
      delay_ms=500L,
      max_attempts=2,
      idempotency_key="u-1",
    ),
  )
  // Duplicate idempotency_key returns same job id
  let id_dup = q.enqueue(
    queue="emails",
    payload=Json::string("welcome"),
    options=@ciallo_queue.EnqueueOptions::EnqueueOptions(idempotency_key="u-1"),
  )
  assert_eq(id1, id_dup)
  // Not ready yet before delay_ms
  assert_eq(q.poll(queue="emails"), None)
  clock.advance(600000L)
  match q.poll(queue="emails") {
    Some(j1) => {
      assert_eq(j1.attempts, 1)
      q.nack(job_id=j1.id)
    }
    None => fail("expected job on first poll")
  }
  // Second attempt fails -> moves to DLQ
  match q.poll(queue="emails") {
    Some(j2) => {
      assert_eq(j2.attempts, 2)
      q.nack(job_id=j2.id)
    }
    None => fail("expected job on retry")
  }
  assert_eq(q.poll(queue="emails"), None)
  assert_eq(q.dead_letters().length(), 1)
}

///|
async test "Scheduler, CronExpr, and Cloudflare Queue/Cron bridges" {
  let runs : Array[String] = []
  let sched = @ciallo_queue.Scheduler::Scheduler()
    .schedule(name="cleanup", cron="*/15 * * * *", () => runs.push("cleanup"))
    .schedule(name="daily", cron="0 3 * * *", () => runs.push("daily"))
  let matched = sched.tick({
    minute: 30,
    hour: 12,
    day_of_month: 1,
    month: 1,
    day_of_week: 3,
  })
  assert_eq(matched, ["cleanup"])

  // Cloudflare Cron Trigger bridge
  let cf_ran = @ciallo_queue.dispatch_cf_cron(sched, {
    cron: "0 3 * * *",
    scheduled_time_ms: 1700000000000L,
  })
  assert_eq(cf_ran, ["daily"])

  // Cloudflare Queue Batch bridge
  let outcome = @ciallo_queue.dispatch_cf_queue_batch(
    {
      queue: "events",
      messages: [
        { id: "m1", timestamp_ms: 1L, body: Json::string("ok"), attempts: 1, },
        { id: "m2", timestamp_ms: 2L, body: Json::string("bad"), attempts: 1, },
      ],
    },
    msg => {
      if msg.body == Json::string("bad") {
        raise @ciallo_queue.QueueError::BackendFailure("transient")
      }
    },
  )
  assert_eq(outcome.acked, ["m1"])
  assert_eq(outcome.retried, ["m2"])
}
