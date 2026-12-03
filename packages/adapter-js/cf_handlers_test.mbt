///|
extern "js" fn js_make_mock_queue_batch() -> (
  @ciallo_js.JsQueueBatch,
  () -> FixedArray[String],
) =
  #| () => {
  #|   const events = [];
  #|   const batch = {
  #|     queue: "orders-q",
  #|     messages: [
  #|       {
  #|         id: "m1",
  #|         timestamp: 1700000000000,
  #|         attempts: 1,
  #|         body: { orderId: 101 },
  #|         ack() { events.push("ack:m1"); },
  #|         retry(opts) { events.push("retry:m1:" + (opts?.delaySeconds ?? 0)); },
  #|       },
  #|       {
  #|         id: "m2",
  #|         timestamp: 1700000001000,
  #|         attempts: 2,
  #|         body: { orderId: 102 },
  #|         ack() { events.push("ack:m2"); },
  #|         retry(opts) { events.push("retry:m2:" + (opts?.delaySeconds ?? 0)); },
  #|       },
  #|     ],
  #|   };
  #|   return { _0: batch, _1: () => events };
  #| }

///|
extern "js" fn js_make_mock_scheduled_ctrl() -> @ciallo_js.JsScheduledController =
  #| () => ({ cron: "*/5 * * * *", scheduledTime: 1700000005000 })

///|
extern "js" fn js_make_mock_env_and_ctx() -> (
  @ciallo_js.JsEnv,
  @ciallo_js.JsExecutionContext,
  () -> Int32,
) =
  #| () => {
  #|   let waitCount = 0;
  #|   const ctx = { waitUntil(p) { waitCount++; Promise.resolve(p).catch(() => {}); } };
  #|   return { _0: {}, _1: ctx, _2: () => waitCount | 0 };
  #| }

///|
async test "to_queue_handler maps ack/retry({delaySeconds}) and binds ctx.waitUntil" {
  let (batch, get_events) = js_make_mock_queue_batch()
  let (js_env, js_ctx, get_waits) = js_make_mock_env_and_ctx()
  let seen : Array[String] = []
  let handler = @ciallo_js.to_queue_handler((entry, _env, exec_ctx) => {
    seen.push("\{entry.queue}:\{entry.id}")
    exec_ctx.wait_until(() => @async.pause())
    if entry.id == "m1" {
      @ciallo_js.QueueAction::Ack
    } else {
      @ciallo_js.QueueAction::Retry(delay_seconds=Some(30))
    }
  })
  handler(batch, js_env, js_ctx).wait()
  let events = get_events()
  inspect(seen.length(), content="2")
  inspect(events[0], content="ack:m1")
  inspect(events[1], content="retry:m2:30")
  inspect(get_waits() >= 3, content="true")
}

///|
async test "to_scheduled_handler invokes cron trigger and drains waitUntil" {
  let ctrl = js_make_mock_scheduled_ctrl()
  let (js_env, js_ctx, get_waits) = js_make_mock_env_and_ctx()
  let seen_cron = Ref("")
  let seen_ts = Ref(0L)
  let handler = @ciallo_js.to_scheduled_handler((trigger, _env, exec_ctx) => {
    seen_cron.val = trigger.cron
    seen_ts.val = trigger.scheduled_time_ms
    exec_ctx.wait_until(() => @async.pause())
  })
  handler(ctrl, js_env, js_ctx).wait()
  inspect(seen_cron.val, content="*/5 * * * *")
  inspect(seen_ts.val, content="1700000005000")
  inspect(get_waits() >= 2, content="true")
}
