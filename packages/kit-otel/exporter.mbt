///|
/// Async batch OTLP/HTTP JSON exporter implementing `@runtime.Lifecycle`.
/// Features an O(1) bounded circular ring queue (`max_queue_size`), non-blocking
/// `record()` wake-up signaling, bounded export HTTP timeout (`export_timeout_ms`),
/// transient failure re-queueing, periodic background flushing (`flush_interval_ms`),
/// and single-backoff shutdown retry.
pub struct OtlpBatchExporter {
  endpoint : String
  resource : ResourceInfo
  http_client : &@runtime.HttpClient
  max_batch_size : Int32
  max_queue_size : Int32
  flush_interval_ms : Int32
  retry_backoff_ms : Int32
  export_timeout_ms : Int32
  headers : Map[String, String]
  priv ring_buf : FixedArray[OtelSpan?]
  priv mut ring_head : Int32
  priv mut ring_len : Int32
  mut exported_count : Int64
  mut dropped_count : Int64
  priv mut flushing : Bool
  priv flush_cond : @async.Cond
  priv wake_cond : @async.Cond
  priv stop_cond : @async.Cond
  priv mut flush_requested : Bool
  priv mut bg_running : Bool
  priv mut stopped : Bool
  priv mut last_flush_ms : Int64
  priv mut backoff_until_ms : Int64
}

///|
pub fn OtlpBatchExporter::OtlpBatchExporter(
  endpoint~ : String = "http://localhost:4318/v1/traces",
  resource~ : ResourceInfo,
  http_client~ : &@runtime.HttpClient,
  max_batch_size~ : Int32 = 32,
  max_queue_size~ : Int32 = 2048,
  flush_interval_ms~ : Int32 = 5000,
  retry_backoff_ms~ : Int32 = 100,
  export_timeout_ms~ : Int32 = 5000,
  headers~ : Map[String, String] = Map([]),
) -> OtlpBatchExporter {
  let cap = if max_queue_size < 1 { 1 } else { max_queue_size }
  let clamped_batch = if max_batch_size < 1 {
    1
  } else if max_batch_size > cap {
    cap
  } else {
    max_batch_size
  }
  {
    endpoint,
    resource,
    http_client,
    max_batch_size: clamped_batch,
    max_queue_size: cap,
    flush_interval_ms: if flush_interval_ms < 0 {
      0
    } else {
      flush_interval_ms
    },
    retry_backoff_ms: if retry_backoff_ms < 0 {
      0
    } else {
      retry_backoff_ms
    },
    export_timeout_ms: if export_timeout_ms < 0 {
      0
    } else {
      export_timeout_ms
    },
    headers,
    ring_buf: FixedArray::make(cap, None),
    ring_head: 0,
    ring_len: 0,
    exported_count: 0L,
    dropped_count: 0L,
    flushing: false,
    flush_cond: @async.Cond::Cond(),
    wake_cond: @async.Cond::Cond(),
    stop_cond: @async.Cond::Cond(),
    flush_requested: false,
    bg_running: false,
    stopped: false,
    last_flush_ms: @async.now(),
    backoff_until_ms: 0L,
  }
}

///|
pub fn OtlpBatchExporter::pending_count(self : OtlpBatchExporter) -> Int32 {
  self.ring_len
}

///|
pub fn OtlpBatchExporter::exported_count(self : OtlpBatchExporter) -> Int64 {
  self.exported_count
}

///|
pub fn OtlpBatchExporter::dropped_count(self : OtlpBatchExporter) -> Int64 {
  self.dropped_count
}

///|
pub fn OtlpBatchExporter::is_background_running(
  self : OtlpBatchExporter,
) -> Bool {
  self.bg_running
}

///|
fn OtlpBatchExporter::is_flush_due(self : OtlpBatchExporter) -> Bool {
  if self.ring_len == 0 {
    return false
  }
  let now = @async.now()
  if now < self.backoff_until_ms {
    return false
  }
  let elapsed_due = self.flush_interval_ms > 0 &&
    now - self.last_flush_ms >= self.flush_interval_ms.to_int64()
  self.ring_len >= self.max_batch_size || elapsed_due
}

///|
/// Enqueues a span into the O(1) bounded circular ring queue (dropping the oldest span if full)
/// and wakes the background flusher when the batch threshold is reached. Never performs network I/O.
pub fn OtlpBatchExporter::enqueue(
  self : OtlpBatchExporter,
  span : OtelSpan,
) -> Unit {
  let cap = self.max_queue_size
  if self.ring_len >= cap {
    self.ring_buf[self.ring_head] = Some(span)
    self.ring_head = (self.ring_head + 1) % cap
    self.dropped_count = self.dropped_count + 1L
  } else {
    let tail = (self.ring_head + self.ring_len) % cap
    self.ring_buf[tail] = Some(span)
    self.ring_len = self.ring_len + 1
  }
  if self.ring_len >= self.max_batch_size &&
    @async.now() >= self.backoff_until_ms {
    self.flush_requested = true
    self.wake_cond.signal()
  }
}

///|
/// Records a span synchronously into the bounded in-memory ring queue and signals
/// the detached background flusher when a batch or interval is due.
/// Never blocks business request coroutines on collector HTTP I/O.
pub fn OtlpBatchExporter::record(
  self : OtlpBatchExporter,
  span : OtelSpan,
) -> Unit {
  self.enqueue(span)
  if self.is_flush_due() {
    self.flush_requested = true
    self.wake_cond.signal()
  }
}

///|
fn cancel_response_stream(body : @http.Body) -> Unit {
  match body {
    @http.Body::Stream(st) => (st.cancel)("otlp_export_complete")
    _ => ()
  }
}

///|
async fn OtlpBatchExporter::try_send_batch(
  self : OtlpBatchExporter,
  batch : Array[OtelSpan],
) -> Bool noraise {
  let payload = encode_otlp_payload(self.resource, batch).stringify()
  let hdrs = @http.Headers::Headers(entries=[
    ("content-type", "application/json"),
  ])
  self.headers.each((k, v) => hdrs.set(k, v))
  let req = @http.Request::Request(
    meth=@http.Method::Post,
    url=self.endpoint,
    headers=hdrs,
    body=@http.Body::Text(payload),
  ) catch {
    _ => return false
  }
  let resp_opt : @http.Response? = if self.export_timeout_ms > 0 {
    @async.with_timeout_opt(self.export_timeout_ms, () => {
      self.http_client.send(req)
    }) catch {
      _ => None
    }
  } else {
    Some(self.http_client.send(req)) catch {
      _ => None
    }
  }
  match resp_opt {
    Some(resp) => {
      cancel_response_stream(resp.body)
      resp.status >= 200 && resp.status < 300
    }
    None => false
  }
}

///|
fn OtlpBatchExporter::requeue_front(
  self : OtlpBatchExporter,
  batch : Array[OtelSpan],
) -> Unit {
  let cap = self.max_queue_size
  let existing_len = self.ring_len
  let batch_len = batch.length()
  let total = batch_len + existing_len
  let combined : Array[OtelSpan] = Array(capacity=total)
  for sp in batch {
    combined.push(sp)
  }
  for i in 0..<existing_len {
    let idx = (self.ring_head + i) % cap
    match self.ring_buf[idx] {
      Some(sp) => combined.push(sp)
      None => ()
    }
    self.ring_buf[idx] = None
  }
  self.ring_head = 0
  self.ring_len = 0
  let excess = combined.length() - cap
  let start_idx = if excess > 0 {
    self.dropped_count = self.dropped_count + excess.to_int64()
    excess
  } else {
    0
  }
  for i in start_idx..<combined.length() {
    let pos = self.ring_len
    self.ring_buf[pos] = Some(combined[i])
    self.ring_len = pos + 1
  }
}

///|
fn OtlpBatchExporter::take_chunk(self : OtlpBatchExporter) -> Array[OtelSpan] {
  let cap = self.max_queue_size
  let take_n = if self.ring_len > self.max_batch_size {
    self.max_batch_size
  } else {
    self.ring_len
  }
  let batch : Array[OtelSpan] = Array(capacity=take_n)
  for _ in 0..<take_n {
    let idx = self.ring_head
    match self.ring_buf[idx] {
      Some(sp) => batch.push(sp)
      None => ()
    }
    self.ring_buf[idx] = None
    self.ring_head = (idx + 1) % cap
    self.ring_len = self.ring_len - 1
  }
  if self.ring_len == 0 {
    self.ring_head = 0
  }
  batch
}

///|
pub async fn OtlpBatchExporter::flush(self : OtlpBatchExporter) -> Unit noraise {
  while self.flushing {
    self.flush_cond.wait()
  }
  if self.ring_len == 0 {
    return
  }
  self.flushing = true
  defer {
    self.flushing = false
    self.flush_cond.broadcast()
  }
  while self.ring_len > 0 {
    let batch = self.take_chunk()
    let mut delivered = false
    // Synchronous defer preserves `batch` even under sticky coroutine cancellation!
    defer (if !delivered { self.requeue_front(batch) })
    if self.try_send_batch(batch) {
      delivered = true
      self.exported_count = self.exported_count + batch.length().to_int64()
      self.last_flush_ms = @async.now()
    } else {
      break
    }
  }
}

///|
/// Spawns the cancellable background flush loop inside `group` (auto-stopped on `on_stop`).
pub fn OtlpBatchExporter::start_background(
  self : OtlpBatchExporter,
  group : @async.TaskGroup,
) -> Unit {
  self.stopped = false
  self.last_flush_ms = @async.now()
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    @runtime.Lifecycle::run_background(self)
  })
}

///|
pub impl @runtime.Lifecycle for OtlpBatchExporter with fn lifecycle_name(_self) -> String {
  "ciallo-otel-exporter"
}

///|
pub impl @runtime.Lifecycle for OtlpBatchExporter with fn on_start(self) -> Unit {
  self.stopped = false
  self.backoff_until_ms = 0L
  self.last_flush_ms = @async.now()
}

///|
pub impl @runtime.Lifecycle for OtlpBatchExporter with fn run_background(self) -> Unit {
  self.bg_running = true
  defer {
    self.bg_running = false
  }
  while !self.stopped {
    if self.flush_requested || self.is_flush_due() {
      self.flush_requested = false
      if self.ring_len > 0 {
        let before_exported = self.exported_count
        self.flush()
        if self.stopped {
          break
        }
        // If export failed (spans remain and nothing made progress), apply mandatory bounded
        // backoff waiting only on `stop_cond` so incoming `record()` calls cannot trigger a retry storm.
        if self.ring_len > 0 && self.exported_count == before_exported {
          let backoff_ms = if self.retry_backoff_ms > 0 {
            self.retry_backoff_ms
          } else if self.flush_interval_ms > 0 {
            self.flush_interval_ms
          } else {
            100
          }
          self.backoff_until_ms = @async.now() + backoff_ms.to_int64()
          self.flush_requested = false
          ignore(
            @async.with_timeout_opt(backoff_ms, () => {
              while !self.stopped {
                self.stop_cond.wait()
              }
            }),
          ) catch {
            _ => ()
          }
          self.backoff_until_ms = 0L
          continue
        }
      }
      if self.stopped {
        break
      }
    }
    if self.flush_interval_ms > 0 {
      let woken = @async.with_timeout_opt(self.flush_interval_ms, () => {
        while !self.stopped && !self.flush_requested {
          self.wake_cond.wait()
        }
      }) catch {
        _ => Some(())
      }
      if woken is None && !self.stopped && self.ring_len > 0 {
        self.flush_requested = true
      }
    } else {
      while !self.stopped && !self.flush_requested {
        self.wake_cond.wait()
      }
    }
  }
}

///|
pub impl @runtime.Lifecycle for OtlpBatchExporter with fn on_stop(self) -> Unit {
  self.stopped = true
  self.backoff_until_ms = 0L
  self.wake_cond.broadcast()
  self.stop_cond.broadcast()
  // Run shutdown drain inside a non-shielded child task so `export_timeout_ms`
  // remains enforceable even if `on_stop` is invoked inside `protect_from_cancel`.
  @async.with_task_group(group => {
    ignore(
      group.spawn(allow_failure=true, () => {
        self.flush()
        if self.ring_len > 0 {
          if self.retry_backoff_ms > 0 {
            @async.sleep(self.retry_backoff_ms)
          }
          self.flush()
        }
      }),
    )
  }) catch {
    _ => ()
  }
}
