///|
/// Async batch OTLP/HTTP JSON exporter implementing `@runtime.Lifecycle`.
/// Features bounded FIFO queue (`max_queue_size`), transient failure re-queueing,
/// periodic timer flushing (`flush_interval_ms`), and single-backoff shutdown retry.
pub struct OtlpBatchExporter {
  endpoint : String
  resource : ResourceInfo
  http_client : &@runtime.HttpClient
  max_batch_size : Int32
  max_queue_size : Int32
  flush_interval_ms : Int32
  retry_backoff_ms : Int32
  headers : Map[String, String]
  pending : Array[OtelSpan]
  mut exported_count : Int64
  mut dropped_count : Int64
  priv mut flushing : Bool
  priv flush_cond : @async.Cond
  priv mut stopped : Bool
  priv mut active_timer : @async.Timer?
  priv mut last_flush_ms : Int64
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
  headers~ : Map[String, String] = Map([]),
) -> OtlpBatchExporter {
  {
    endpoint,
    resource,
    http_client,
    max_batch_size: if max_batch_size < 1 {
      1
    } else {
      max_batch_size
    },
    max_queue_size: if max_queue_size < 1 {
      1
    } else {
      max_queue_size
    },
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
    headers,
    pending: [],
    exported_count: 0L,
    dropped_count: 0L,
    flushing: false,
    flush_cond: @async.Cond::Cond(),
    stopped: false,
    active_timer: None,
    last_flush_ms: @async.now(),
  }
}

///|
pub fn OtlpBatchExporter::pending_count(self : OtlpBatchExporter) -> Int32 {
  self.pending.length()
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
pub fn OtlpBatchExporter::enqueue(
  self : OtlpBatchExporter,
  span : OtelSpan,
) -> Unit {
  while self.pending.length() >= self.max_queue_size {
    ignore(self.pending.remove(0))
    self.dropped_count = self.dropped_count + 1L
  }
  self.pending.push(span)
}

///|
pub async fn OtlpBatchExporter::record(
  self : OtlpBatchExporter,
  span : OtelSpan,
) -> Unit noraise {
  self.enqueue(span)
  let elapsed_due = self.flush_interval_ms > 0 &&
    @async.now() - self.last_flush_ms >= self.flush_interval_ms.to_int64()
  if self.pending.length() >= self.max_batch_size || elapsed_due {
    self.flush()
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
  let resp = self.http_client.send(req) catch { _ => return false }
  resp.status >= 200 && resp.status < 300
}

///|
fn OtlpBatchExporter::requeue_front(
  self : OtlpBatchExporter,
  batch : Array[OtelSpan],
) -> Unit {
  let combined : Array[OtelSpan] = Array(
    capacity=batch.length() + self.pending.length(),
  )
  for sp in batch {
    combined.push(sp)
  }
  for sp in self.pending {
    combined.push(sp)
  }
  self.pending.clear()
  let excess = combined.length() - self.max_queue_size
  let start_idx = if excess > 0 {
    self.dropped_count = self.dropped_count + excess.to_int64()
    excess
  } else {
    0
  }
  for i in start_idx..<combined.length() {
    self.pending.push(combined[i])
  }
}

///|
fn OtlpBatchExporter::take_chunk(self : OtlpBatchExporter) -> Array[OtelSpan] {
  let take_n = if self.pending.length() > self.max_batch_size {
    self.max_batch_size
  } else {
    self.pending.length()
  }
  let batch : Array[OtelSpan] = Array(capacity=take_n)
  for i in 0..<take_n {
    batch.push(self.pending[i])
  }
  if take_n == self.pending.length() {
    self.pending.clear()
  } else {
    let rem : Array[OtelSpan] = Array(capacity=self.pending.length() - take_n)
    for i in take_n..<self.pending.length() {
      rem.push(self.pending[i])
    }
    self.pending.clear()
    for sp in rem {
      self.pending.push(sp)
    }
  }
  batch
}

///|
pub async fn OtlpBatchExporter::flush(self : OtlpBatchExporter) -> Unit noraise {
  while self.flushing {
    self.flush_cond.wait()
  }
  if self.pending.is_empty() {
    return
  }
  self.flushing = true
  defer {
    self.flushing = false
    self.flush_cond.broadcast()
  }
  while !self.pending.is_empty() {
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
/// Spawns the cancellable periodic flush loop inside `group` (auto-stopped on `on_stop`).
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
  self.last_flush_ms = @async.now()
}

///|
pub impl @runtime.Lifecycle for OtlpBatchExporter with fn run_background(self) -> Unit {
  if self.flush_interval_ms <= 0 {
    return
  }
  while !self.stopped {
    let timer = @async.Timer::Timer(self.flush_interval_ms)
    self.active_timer = Some(timer)
    let cancelled = try {
      timer.wait()
      false
    } catch {
      _ => true
    }
    self.active_timer = None
    if cancelled || self.stopped {
      break
    }
    self.flush()
  }
}

///|
pub impl @runtime.Lifecycle for OtlpBatchExporter with fn on_stop(self) -> Unit {
  self.stopped = true
  match self.active_timer {
    Some(timer) => {
      self.active_timer = None
      timer.cancel()
    }
    None => ()
  }
  self.flush()
  if !self.pending.is_empty() {
    if self.retry_backoff_ms > 0 {
      @async.sleep(self.retry_backoff_ms)
    }
    self.flush()
  }
}
