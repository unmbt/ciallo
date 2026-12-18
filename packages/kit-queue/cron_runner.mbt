///|
/// Indicates how a cron job execution was initiated.
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum CronTriggerKind {
  Scheduled
  Manual
}

///|
/// Terminal outcome of a single cron job execution attempt.
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum CronJobStatus {
  Succeeded
  Failed(String)
  SkippedLock
  SkippedConcurrent
  SkippedStopping
}

///|
/// Per-execution context passed to job handlers and observability/lock hooks.
#derive(Debug, Eq)
pub(all) struct CronJobContext {
  job_id : String
  job_name : String
  trace_id : String
  scheduled_at_ms : Int64
  started_at_ms : Int64
  trigger : CronTriggerKind
}

///|
/// Telemetry payload delivered to `on_job_finish` after each execution attempt.
#derive(Debug, Eq)
pub(all) struct CronJobFinishEvent {
  job_id : String
  job_name : String
  trace_id : String
  scheduled_at_ms : Int64
  started_at_ms : Int64
  finished_at_ms : Int64
  elapsed_ms : Int64
  trigger : CronTriggerKind
  status : CronJobStatus
}

///|
/// Opaque release handle returned by `on_acquire_lock` (e.g. wrapping `RedisLockLease::release`,
/// `@runtime.DistributedLockLease`, or a DB lease callback). Released inside
/// `defer @async.protect_from_cancel(...)` via a bounded non-shielded child task.
pub struct CronLockGuard {
  priv release_fn : async () -> Unit
  priv extend_fn : (async () -> Bool)?
}

///|
pub fn CronLockGuard::CronLockGuard(
  release : async () -> Unit,
  extend_fn? : async () -> Bool,
) -> CronLockGuard {
  { release_fn: release, extend_fn, }
}

///|
/// Wraps a `@runtime.DistributedLockLease` into a `CronLockGuard` wired for
/// automatic periodic renewal with `ttl_ms`.
pub fn CronLockGuard::from_lease(
  lease : &@runtime.DistributedLockLease,
  ttl_ms~ : Int64,
) -> CronLockGuard {
  {
    release_fn: () => ignore(lease.release()),
    extend_fn: Some(() => lease.extend_ttl(ttl_ms~)),
  }
}

///|
pub async fn CronLockGuard::release(self : CronLockGuard) -> Unit {
  (self.release_fn)()
}

///|
/// Invokes the optional `extend_fn` to renew the lease. Returns `true` when no `extend_fn` was provided.
pub async fn CronLockGuard::extend_ttl(self : CronLockGuard) -> Bool {
  match self.extend_fn {
    Some(f) => f()
    None => true
  }
}

///|
/// Configuration for registering or dynamically updating a job in `CronRunner`.
pub struct CronJobSpec {
  id : String
  name : String
  expr : CronExpr
  tz_offset_mins : Int32
  paused : Bool
  disallow_concurrent : Bool
  handler : async (CronJobContext) -> Unit
}

///|
pub fn CronJobSpec::CronJobSpec(
  id~ : String,
  name? : String,
  expr~ : CronExpr,
  tz_offset_mins~ : Int32 = 0,
  paused~ : Bool = false,
  disallow_concurrent~ : Bool = false,
  handler : async (CronJobContext) -> Unit,
) -> CronJobSpec {
  {
    id,
    name: match name {
      Some(n) => n
      None => id
    },
    expr,
    tz_offset_mins,
    paused,
    disallow_concurrent,
    handler,
  }
}

///|
/// Read-only runtime snapshot of a registered cron job.
#derive(Debug, Eq)
pub(all) struct CronJobInfo {
  id : String
  name : String
  cron : String
  tz_offset_mins : Int32
  paused : Bool
  disallow_concurrent : Bool
  next_run_ms : Int64?
  running_count : Int32
}

///|
priv struct CronJobEntry {
  id : String
  mut name : String
  mut expr : CronExpr
  mut tz_offset_mins : Int32
  mut paused : Bool
  mut disallow_concurrent : Bool
  mut handler : async (CronJobContext) -> Unit
  mut next_run_ms : Int64?
}

///|
/// Resident background cron scheduler implementing `@runtime.Lifecycle`.
///
/// Designed for Native, Node.js, Bun, and Wasm runtimes with zero Redis/ORM dependencies:
/// - Accurately sleeps until the earliest upcoming trigger and wakes immediately on dynamic mutations or stop.
/// - Enforces global `max_concurrent_jobs` and per-job `disallow_concurrent` re-entrancy guards.
/// - Exposes `on_acquire_lock`, `on_job_start`, and `on_job_finish` hooks with independent W3C `trace_id`.
/// - Drains in-flight executions cleanly on `on_stop()` within `shutdown_drain_ms` using a non-shielded child task.
pub struct CronRunner {
  priv name : String
  priv clock : &@runtime.Clock
  priv max_concurrent_jobs : Int32
  priv shutdown_drain_ms : Int32
  priv lock_renew_interval_ms : Int32?
  priv on_acquire_lock : (async (CronJobContext) -> CronLockGuard?)?
  priv on_job_start : (async (CronJobContext) -> Unit)?
  priv on_job_finish : (async (CronJobFinishEvent) -> Unit)?
  priv jobs : Array[CronJobEntry]
  priv job_index : Map[String, Int32]
  priv running_counts : Map[String, Int32]
  priv active_tasks : Map[Int64, (@async.Task[Unit], () -> Unit)]
  priv sem : @async.Semaphore
  priv wake_cond : @async.Cond
  priv drain_cond : @async.Cond
  priv mut next_run_id : Int64
  priv mut schedule_version : Int64
  priv mut in_flight : Int32
  priv mut stopped : Bool
}

///|
pub fn CronRunner::CronRunner(
  name~ : String = "ciallo-cron-runner",
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
  max_concurrent_jobs~ : Int32 = 16,
  shutdown_drain_ms~ : Int32 = 10_000,
  lock_renew_interval_ms? : Int32,
  on_acquire_lock? : async (CronJobContext) -> CronLockGuard?,
  on_job_start? : async (CronJobContext) -> Unit,
  on_job_finish? : async (CronJobFinishEvent) -> Unit,
) -> CronRunner {
  let effective_concurrency = if max_concurrent_jobs < 1 {
    1
  } else {
    max_concurrent_jobs
  }
  let effective_drain = if shutdown_drain_ms < 0 {
    0
  } else {
    shutdown_drain_ms
  }
  {
    name,
    clock,
    max_concurrent_jobs: effective_concurrency,
    shutdown_drain_ms: effective_drain,
    lock_renew_interval_ms,
    on_acquire_lock,
    on_job_start,
    on_job_finish,
    jobs: [],
    job_index: Map([]),
    running_counts: Map([]),
    active_tasks: Map([]),
    sem: @async.Semaphore::Semaphore(effective_concurrency),
    wake_cond: @async.Cond::Cond(),
    drain_cond: @async.Cond::Cond(),
    next_run_id: 1L,
    schedule_version: 0L,
    in_flight: 0,
    stopped: false,
  }
}

///|
fn CronRunner::bump_schedule(self : CronRunner) -> Unit {
  self.schedule_version += 1L
  self.wake_cond.broadcast()
}

///|
fn CronRunner::running_count_of(self : CronRunner, job_id : String) -> Int32 {
  match self.running_counts.get(job_id) {
    Some(n) => n
    None => 0
  }
}

///|
fn CronRunner::inc_running(self : CronRunner, job_id : String) -> Unit {
  let cur = self.running_count_of(job_id)
  self.running_counts[job_id] = cur + 1
  self.in_flight += 1
}

///|
fn CronRunner::dec_running(self : CronRunner, job_id : String) -> Unit {
  let cur = self.running_count_of(job_id)
  if cur <= 1 {
    self.running_counts.remove(job_id)
  } else {
    self.running_counts[job_id] = cur - 1
  }
  self.in_flight -= 1
  if self.in_flight <= 0 {
    self.in_flight = 0
    self.drain_cond.broadcast()
  }
}

///|
fn CronRunner::rebuild_index(self : CronRunner) -> Unit {
  self.job_index.clear()
  for i in 0..<self.jobs.length() {
    self.job_index[self.jobs[i].id] = i
  }
}

///|
/// Fluent static registration helper (equivalent to `upsert_job`, returning `self`).
pub fn CronRunner::register(self : CronRunner, job : CronJobSpec) -> CronRunner {
  self.upsert_job(job)
  self
}

///|
/// Fluent static registration helper parsing either a 5-field or 6-field cron expression.
pub fn CronRunner::schedule(
  self : CronRunner,
  id~ : String,
  name? : String,
  cron~ : StringView,
  tz_offset_mins~ : Int32 = 0,
  paused~ : Bool = false,
  disallow_concurrent~ : Bool = false,
  handler : async (CronJobContext) -> Unit,
) -> CronRunner raise QueueError {
  let expr = parse_cron_5_or_6(cron)
  self.upsert_job(
    CronJobSpec::CronJobSpec(
      id~,
      name?,
      expr~,
      tz_offset_mins~,
      paused~,
      disallow_concurrent~,
      handler,
    ),
  )
  self
}

///|
/// Dynamically inserts a new job or updates an existing job with the same `id`,
/// immediately waking the background loop to recalculate the next sleep deadline.
pub fn CronRunner::upsert_job(self : CronRunner, job : CronJobSpec) -> Unit {
  let now_ms = self.clock.now_ms()
  let next_run_ms = if job.paused {
    None
  } else {
    job.expr.next_run_ms(after_ms=now_ms, tz_offset_mins=job.tz_offset_mins)
  }
  match self.job_index.get(job.id) {
    Some(idx) => {
      let entry = self.jobs[idx]
      entry.name = job.name
      entry.expr = job.expr
      entry.tz_offset_mins = job.tz_offset_mins
      entry.paused = job.paused
      entry.disallow_concurrent = job.disallow_concurrent
      entry.handler = job.handler
      entry.next_run_ms = next_run_ms
    }
    None => {
      let idx = self.jobs.length()
      self.jobs.push({
        id: job.id,
        name: job.name,
        expr: job.expr,
        tz_offset_mins: job.tz_offset_mins,
        paused: job.paused,
        disallow_concurrent: job.disallow_concurrent,
        handler: job.handler,
        next_run_ms,
      })
      self.job_index[job.id] = idx
    }
  }
  self.bump_schedule()
}

///|
/// Dynamically removes a job by `id`. Returns `true` if a job was removed.
pub fn CronRunner::remove_job(self : CronRunner, id : StringView) -> Bool {
  let key = id.to_owned()
  match self.job_index.get(key) {
    Some(idx) => {
      ignore(self.jobs.remove(idx))
      self.rebuild_index()
      self.bump_schedule()
      true
    }
    None => false
  }
}

///|
/// Pauses scheduled execution of a job without removing it. Returns `true` if found.
pub fn CronRunner::pause_job(self : CronRunner, id : StringView) -> Bool {
  let key = id.to_owned()
  match self.job_index.get(key) {
    Some(idx) => {
      let entry = self.jobs[idx]
      entry.paused = true
      entry.next_run_ms = None
      self.bump_schedule()
      true
    }
    None => false
  }
}

///|
/// Resumes a paused job and computes its next run strictly after the current clock time.
/// Returns `true` if found.
pub fn CronRunner::resume_job(self : CronRunner, id : StringView) -> Bool {
  let key = id.to_owned()
  match self.job_index.get(key) {
    Some(idx) => {
      let entry = self.jobs[idx]
      entry.paused = false
      entry.next_run_ms = entry.expr.next_run_ms(
        after_ms=self.clock.now_ms(),
        tz_offset_mins=entry.tz_offset_mins,
      )
      self.bump_schedule()
      true
    }
    None => false
  }
}

///|
/// Wakes the background scheduler loop to re-evaluate deadlines (useful with fake/test clocks).
pub fn CronRunner::notify_schedule_changed(self : CronRunner) -> Unit {
  self.bump_schedule()
}

///|
/// Returns a read-only snapshot of all currently registered jobs.
pub fn CronRunner::list_jobs(self : CronRunner) -> Array[CronJobInfo] {
  let out : Array[CronJobInfo] = Array(capacity=self.jobs.length())
  for entry in self.jobs {
    out.push({
      id: entry.id,
      name: entry.name,
      cron: entry.expr.raw,
      tz_offset_mins: entry.tz_offset_mins,
      paused: entry.paused,
      disallow_concurrent: entry.disallow_concurrent,
      next_run_ms: entry.next_run_ms,
      running_count: self.running_count_of(entry.id),
    })
  }
  out
}

///|
/// Returns a read-only snapshot for a single job by `id`.
pub fn CronRunner::get_job(self : CronRunner, id : StringView) -> CronJobInfo? {
  let key = id.to_owned()
  match self.job_index.get(key) {
    Some(idx) => {
      let entry = self.jobs[idx]
      Some({
        id: entry.id,
        name: entry.name,
        cron: entry.expr.raw,
        tz_offset_mins: entry.tz_offset_mins,
        paused: entry.paused,
        disallow_concurrent: entry.disallow_concurrent,
        next_run_ms: entry.next_run_ms,
        running_count: self.running_count_of(entry.id),
      })
    }
    None => None
  }
}

///|
/// Returns the number of currently in-flight job executions.
pub fn CronRunner::in_flight_count(self : CronRunner) -> Int32 {
  self.in_flight
}

///|
/// Returns `true` after `on_stop()` has been called (until `on_start()` is called again).
pub fn CronRunner::is_stopped(self : CronRunner) -> Bool {
  self.stopped
}

///|
/// Returns the configured maximum concurrency cap.
pub fn CronRunner::max_concurrent_jobs(self : CronRunner) -> Int32 {
  self.max_concurrent_jobs
}

///|
async fn CronRunner::emit_finish(
  self : CronRunner,
  event : CronJobFinishEvent,
) -> Unit noraise {
  match self.on_job_finish {
    Some(cb) => cb(event) catch { _ => () }
    None => ()
  }
}

///|
async fn CronRunner::run_job_body(
  self : CronRunner,
  job_id : String,
  job_name : String,
  scheduled_at_ms : Int64,
  trigger : CronTriggerKind,
  handler : async (CronJobContext) -> Unit,
) -> CronJobStatus {
  let trace_id = @runtime.TraceContext::new_root(self.clock).trace_id
  if self.stopped {
    let now_ms = self.clock.now_ms()
    self.emit_finish({
      job_id,
      job_name,
      trace_id,
      scheduled_at_ms,
      started_at_ms: now_ms,
      finished_at_ms: now_ms,
      elapsed_ms: 0L,
      trigger,
      status: CronJobStatus::SkippedStopping,
    })
    return CronJobStatus::SkippedStopping
  }
  self.sem.acquire()
  defer self.sem.release()
  if self.stopped {
    let now_ms = self.clock.now_ms()
    self.emit_finish({
      job_id,
      job_name,
      trace_id,
      scheduled_at_ms,
      started_at_ms: now_ms,
      finished_at_ms: now_ms,
      elapsed_ms: 0L,
      trigger,
      status: CronJobStatus::SkippedStopping,
    })
    return CronJobStatus::SkippedStopping
  }
  let initial_ctx : CronJobContext = {
    job_id,
    job_name,
    trace_id,
    scheduled_at_ms,
    started_at_ms: self.clock.now_ms(),
    trigger,
  }
  let lock_guard : CronLockGuard? = match self.on_acquire_lock {
    Some(acquire_fn) => {
      let mut lock_err : String? = None
      let acquired = acquire_fn(initial_ctx) catch {
        err => {
          lock_err = Some(err.to_string())
          None
        }
      }
      match lock_err {
        Some(msg) => {
          let finished_at_ms = self.clock.now_ms()
          let status = CronJobStatus::Failed("lock acquire failed: \{msg}")
          self.emit_finish({
            job_id,
            job_name,
            trace_id,
            scheduled_at_ms,
            started_at_ms: initial_ctx.started_at_ms,
            finished_at_ms,
            elapsed_ms: if finished_at_ms >= initial_ctx.started_at_ms {
              finished_at_ms - initial_ctx.started_at_ms
            } else {
              0L
            },
            trigger,
            status,
          })
          return status
        }
        None =>
          match acquired {
            Some(g) => Some(g)
            None => {
              let finished_at_ms = self.clock.now_ms()
              self.emit_finish({
                job_id,
                job_name,
                trace_id,
                scheduled_at_ms,
                started_at_ms: initial_ctx.started_at_ms,
                finished_at_ms,
                elapsed_ms: if finished_at_ms >= initial_ctx.started_at_ms {
                  finished_at_ms - initial_ctx.started_at_ms
                } else {
                  0L
                },
                trigger,
                status: CronJobStatus::SkippedLock,
              })
              return CronJobStatus::SkippedLock
            }
          }
      }
    }
    None => None
  }
  // Always release the distributed lock safely even on job failure or sticky cancellation,
  // spawning a non-shielded child task so the release timeout remains enforceable (ADR-012 / ADR-027).
  defer @async.protect_from_cancel(() => {
    match lock_guard {
      Some(g) =>
        @async.with_task_group(cleanup_group => {
          let t = cleanup_group.spawn(allow_failure=true, () => {
            ignore(
              @async.with_timeout_opt(5_000, () => g.release() catch { _ => () }),
            ) catch {
              _ => ()
            }
          })
          ignore(t.wait())
        }) catch {
          _ => ()
        }
      None => ()
    }
  })

  let started_at_ms = self.clock.now_ms()
  let ctx : CronJobContext = {
    job_id,
    job_name,
    trace_id,
    scheduled_at_ms,
    started_at_ms,
    trigger,
  }
  match self.on_job_start {
    Some(cb) => cb(ctx) catch { _ => () }
    None => ()
  }
  let status : CronJobStatus = match (lock_guard, self.lock_renew_interval_ms) {
    (Some({ extend_fn: Some(renew_fn), .. }), Some(interval_ms)) if interval_ms >
      0 => {
      let done : Ref[Bool] = { val: false, }
      let done_cond = @async.Cond::Cond()
      let outcome : Ref[CronJobStatus] = {
        val: CronJobStatus::Failed("cancelled"),
      }
      @async.with_task_group(exec_group => {
        let renew_task = exec_group.spawn(allow_failure=true, () => {
          while !done.val {
            ignore(
              @async.with_timeout_opt(interval_ms, () => {
                while !done.val {
                  done_cond.wait()
                }
              }),
            ) catch {
              _ => ()
            }
            if done.val {
              break
            }
            let keep_going = renew_fn() catch { _ => false }
            if !keep_going {
              break
            }
          }
        })
        let stop_renew = () => {
          done.val = true
          done_cond.broadcast()
          renew_task.cancel()
        }
        defer stop_renew()
        outcome.val = try handler(ctx) catch {
          err => CronJobStatus::Failed(err.to_string())
        } noraise {
          _ => CronJobStatus::Succeeded
        }
      })
      outcome.val
    }
    _ =>
      try handler(ctx) catch {
        err => CronJobStatus::Failed(err.to_string())
      } noraise {
        _ => CronJobStatus::Succeeded
      }
  }
  let finished_at_ms = self.clock.now_ms()
  let elapsed_ms = if finished_at_ms >= started_at_ms {
    finished_at_ms - started_at_ms
  } else {
    0L
  }
  self.emit_finish({
    job_id,
    job_name,
    trace_id,
    scheduled_at_ms,
    started_at_ms,
    finished_at_ms,
    elapsed_ms,
    trigger,
    status,
  })
  status
}

///|
fn CronRunner::spawn_scheduled_run(
  self : CronRunner,
  job_group : @async.TaskGroup,
  entry : CronJobEntry,
  scheduled_at_ms : Int64,
  group_run_ids : Array[Int64],
) -> Unit {
  if self.stopped {
    return
  }
  let job_id = entry.id
  let job_name = entry.name
  let handler = entry.handler
  if entry.disallow_concurrent && self.running_count_of(job_id) > 0 {
    if self.on_job_finish is Some(_) {
      let trace_id = @runtime.TraceContext::new_root(self.clock).trace_id
      let now_ms = self.clock.now_ms()
      job_group.spawn_bg(allow_failure=true, () => {
        self.emit_finish({
          job_id,
          job_name,
          trace_id,
          scheduled_at_ms,
          started_at_ms: now_ms,
          finished_at_ms: now_ms,
          elapsed_ms: 0L,
          trigger: CronTriggerKind::Scheduled,
          status: CronJobStatus::SkippedConcurrent,
        })
      })
    }
    return
  }
  let run_id = self.next_run_id
  self.next_run_id += 1L
  self.inc_running(job_id)
  let cleaned : Ref[Bool] = { val: false, }
  let cleanup = () => {
    if !cleaned.val {
      cleaned.val = true
      self.active_tasks.remove(run_id)
      self.dec_running(job_id)
    }
  }
  let task = job_group.spawn(allow_failure=true, () => {
    defer cleanup()
    ignore(
      self.run_job_body(
        job_id,
        job_name,
        scheduled_at_ms,
        CronTriggerKind::Scheduled,
        handler,
      ),
    )
  })
  self.active_tasks[run_id] = (task, cleanup)
  group_run_ids.push(run_id)
}

///|
/// Manually triggers a registered job immediately (even if currently paused),
/// enforcing `disallow_concurrent`, `max_concurrent_jobs`, lock, and observability hooks.
pub async fn CronRunner::trigger_now(
  self : CronRunner,
  id : StringView,
) -> CronJobStatus raise QueueError {
  let key = id.to_owned()
  let entry = match self.job_index.get(key) {
    Some(idx) => self.jobs[idx]
    None => raise QueueError::JobNotFound(key)
  }
  let scheduled_at_ms = self.clock.now_ms()
  if self.stopped {
    let trace_id = @runtime.TraceContext::new_root(self.clock).trace_id
    self.emit_finish({
      job_id: entry.id,
      job_name: entry.name,
      trace_id,
      scheduled_at_ms,
      started_at_ms: scheduled_at_ms,
      finished_at_ms: scheduled_at_ms,
      elapsed_ms: 0L,
      trigger: CronTriggerKind::Manual,
      status: CronJobStatus::SkippedStopping,
    })
    return CronJobStatus::SkippedStopping
  }
  let job_id = entry.id
  let job_name = entry.name
  let handler = entry.handler
  if entry.disallow_concurrent && self.running_count_of(job_id) > 0 {
    let trace_id = @runtime.TraceContext::new_root(self.clock).trace_id
    self.emit_finish({
      job_id,
      job_name,
      trace_id,
      scheduled_at_ms,
      started_at_ms: scheduled_at_ms,
      finished_at_ms: scheduled_at_ms,
      elapsed_ms: 0L,
      trigger: CronTriggerKind::Manual,
      status: CronJobStatus::SkippedConcurrent,
    })
    return CronJobStatus::SkippedConcurrent
  }
  let run_id = self.next_run_id
  self.next_run_id += 1L
  self.inc_running(job_id)
  let cleaned : Ref[Bool] = { val: false, }
  let cleanup = () => {
    if !cleaned.val {
      cleaned.val = true
      self.active_tasks.remove(run_id)
      self.dec_running(job_id)
    }
  }
  defer cleanup()
  let outcome : Ref[CronJobStatus] = {
    val: CronJobStatus::Failed("cancelled"),
  }
  @async.with_task_group(tg => {
    let task = tg.spawn(allow_failure=true, () => {
      defer cleanup()
      outcome.val = self.run_job_body(
        job_id,
        job_name,
        scheduled_at_ms,
        CronTriggerKind::Manual,
        handler,
      )
    })
    self.active_tasks[run_id] = (task, cleanup)
    task.wait() catch {
      _ => ()
    }
  }) catch {
    _ => ()
  }
  outcome.val
}

///|
fn CronRunner::cancel_active_tasks(self : CronRunner) -> Unit {
  let tasks : Array[@async.Task[Unit]] = []
  self.active_tasks.each((_, pair) => tasks.push(pair.0))
  for task in tasks {
    task.cancel()
  }
}

///|
pub impl @runtime.Lifecycle for CronRunner with fn lifecycle_name(self) -> String {
  self.name
}

///|
pub impl @runtime.Lifecycle for CronRunner with fn on_start(self) -> Unit {
  self.stopped = false
  let now_ms = self.clock.now_ms()
  for entry in self.jobs {
    if entry.paused {
      entry.next_run_ms = None
    } else {
      entry.next_run_ms = entry.expr.next_run_ms(
        after_ms=now_ms,
        tz_offset_mins=entry.tz_offset_mins,
      )
    }
  }
  self.bump_schedule()
}

///|
pub impl @runtime.Lifecycle for CronRunner with fn run_background(self) -> Unit {
  let group_run_ids : Array[Int64] = []
  // Reclaim any runs spawned in this group that were cancelled before entering their task body.
  defer (for run_id in group_run_ids {
    match self.active_tasks.get(run_id) {
      Some((_, cleanup)) => cleanup()
      None => ()
    }
  })
  @async.with_task_group(job_group => {
    while !self.stopped {
      let now_ms = self.clock.now_ms()
      let due_runs : Array[(CronJobEntry, Int64)] = []
      let mut earliest_ms : Int64? = None
      for entry in self.jobs {
        if entry.paused {
          continue
        }
        match entry.next_run_ms {
          Some(due_ms) =>
            if due_ms <= now_ms {
              entry.next_run_ms = entry.expr.next_run_ms(
                after_ms=now_ms,
                tz_offset_mins=entry.tz_offset_mins,
              )
              due_runs.push((entry, due_ms))
              match entry.next_run_ms {
                Some(next_ms) =>
                  earliest_ms = match earliest_ms {
                    None => Some(next_ms)
                    Some(cur) => Some(if next_ms < cur { next_ms } else { cur })
                  }
                None => ()
              }
            } else {
              earliest_ms = match earliest_ms {
                None => Some(due_ms)
                Some(cur) => Some(if due_ms < cur { due_ms } else { cur })
              }
            }
          None => ()
        }
      }
      for item in due_runs {
        let (entry, scheduled_at_ms) = item
        self.spawn_scheduled_run(
          job_group, entry, scheduled_at_ms, group_run_ids,
        )
      }
      // Compact finished run IDs so long-running daemons never accumulate unbounded history.
      if group_run_ids.length() > 128 {
        let mut write = 0
        for i in 0..<group_run_ids.length() {
          let rid = group_run_ids[i]
          if self.active_tasks.contains(rid) {
            group_run_ids[write] = rid
            write += 1
          }
        }
        group_run_ids.truncate(write)
      }
      if self.stopped {
        break
      }
      let ver = self.schedule_version
      match earliest_ms {
        None =>
          while !self.stopped && self.schedule_version == ver {
            self.wake_cond.wait()
          }
        Some(target_ms) => {
          let cur_now = self.clock.now_ms()
          if target_ms > cur_now {
            let delta = target_ms - cur_now
            let wait_ms = if delta > 3_600_000L {
              3_600_000
            } else {
              delta.to_int()
            }
            ignore(
              @async.with_timeout_opt(wait_ms, () => {
                while !self.stopped && self.schedule_version == ver {
                  self.wake_cond.wait()
                }
              }),
            ) catch {
              _ => ()
            }
          }
        }
      }
    }
  }) catch {
    _ => ()
  }
}

///|
pub impl @runtime.Lifecycle for CronRunner with fn on_stop(self) -> Unit {
  self.stopped = true
  self.bump_schedule()
  if self.in_flight > 0 {
    // Spawn a NON-SHIELDED child task so `with_timeout_opt` remains strictly enforceable
    // even when `on_stop()` is invoked inside `@async.protect_from_cancel(...)`.
    if self.shutdown_drain_ms > 0 {
      @async.with_task_group(drain_group => {
        let t = drain_group.spawn(allow_failure=true, () => {
          ignore(
            @async.with_timeout_opt(self.shutdown_drain_ms, () => {
              while self.in_flight > 0 {
                self.drain_cond.wait()
              }
            }),
          )
        })
        ignore(t.wait())
      }) catch {
        _ => ()
      }
    }
    if self.in_flight > 0 {
      self.cancel_active_tasks()
      @async.with_task_group(wait_group => {
        let t = wait_group.spawn(allow_failure=true, () => {
          ignore(
            @async.with_timeout_opt(1000, () => {
              while self.in_flight > 0 {
                self.drain_cond.wait()
              }
            }),
          )
        })
        ignore(t.wait())
      }) catch {
        _ => ()
      }
    }
  }
}

///|
pub extend CronRunner with @runtime.Lifecycle::{
  lifecycle_name,
  on_start,
  on_stop,
  run_background,
}
