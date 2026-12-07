///|
#derive(Debug, Eq)
pub(all) struct PoolMetricsSnapshot {
  name : String
  total : Int32
  idle : Int32
  in_use : Int32
  closed : Bool
}

///|
pub let default_latency_buckets_secs : Array[Double] = [
  0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1.0, 2.5, 5.0,
]

///|
priv struct HistogramData {
  buckets : Array[Double]
  counts : FixedArray[Int64]
  mut total_count : Int64
  mut sum : Double
}

///|
fn HistogramData::new(buckets : Array[Double]) -> HistogramData {
  {
    buckets,
    counts: FixedArray::make(buckets.length(), 0L),
    total_count: 0L,
    sum: 0.0,
  }
}

///|
fn HistogramData::observe(self : HistogramData, val : Double) -> Unit {
  self.total_count = self.total_count + 1L
  self.sum = self.sum + val
  for i in 0..<self.buckets.length() {
    if val <= self.buckets[i] {
      self.counts[i] = self.counts[i] + 1L
    }
  }
}

///|
let phase_label_names : FixedArray[String] = [
  "request", "parse", "transform", "before_handle", "handle", "after_handle", "map_response",
  "after_response", "on_error",
]

///|
fn phase_index(p : @core.LifecyclePhase) -> Int32 {
  match p {
    Request => 0
    Parse => 1
    Transform => 2
    BeforeHandle => 3
    Handle => 4
    AfterHandle => 5
    MapResponse => 6
    AfterResponse => 7
    OnError => 8
  }
}

///|
#derive(Eq, Hash)
priv struct ReqMetricKey {
  meth : @http.Method
  route : String
  status : Int32
}

///|
priv struct ReqMetricEntry {
  formatted_labels : String
  mut count : Int64
}

///|
#derive(Eq, Hash)
priv struct DurMetricKey {
  meth : @http.Method
  route : String
}

///|
priv struct DurMetricEntry {
  formatted_labels : String
  hist : HistogramData
}

///|
fn escape_label_value(v : String) -> String {
  let sb = StringBuilder()
  for ch in v {
    match ch {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\n' => sb.write_string("\\n")
      other => sb.write_char(other)
    }
  }
  sb.to_string()
}

///|
/// Prometheus / OpenMetrics 1.0 registry collecting HTTP QPS, per-route latency buckets,
/// all 9 LifecyclePhase histograms, and external connection pool stats.
pub struct MetricsRegistry {
  buckets : Array[Double]
  max_series : Int32
  priv http_requests : Map[ReqMetricKey, ReqMetricEntry]
  priv http_durations : Map[DurMetricKey, DurMetricEntry]
  priv phase_durations : FixedArray[HistogramData?]
  custom_counters : Map[String, Int64]
  custom_gauges : Map[String, Double]
  pool_collectors : Array[() -> PoolMetricsSnapshot]
}

///|
pub fn MetricsRegistry::MetricsRegistry(
  buckets~ : Array[Double] = default_latency_buckets_secs,
  max_series~ : Int32 = 10_000,
) -> MetricsRegistry {
  {
    buckets,
    max_series: if max_series < 1 {
      1
    } else {
      max_series
    },
    http_requests: Map([]),
    http_durations: Map([]),
    phase_durations: FixedArray::make(phase_label_names.length(), None),
    custom_counters: Map([]),
    custom_gauges: Map([]),
    pool_collectors: [],
  }
}

///|
pub fn MetricsRegistry::inc_counter(
  self : MetricsRegistry,
  name : String,
  delta~ : Int64 = 1L,
) -> Unit {
  match self.custom_counters.get(name) {
    Some(cur) => self.custom_counters[name] = cur + delta
    None =>
      if self.custom_counters.length() < self.max_series {
        self.custom_counters[name] = delta
      }
  }
}

///|
pub fn MetricsRegistry::set_gauge(
  self : MetricsRegistry,
  name : String,
  value : Double,
) -> Unit {
  if !self.custom_gauges.contains(name) &&
    self.custom_gauges.length() >= self.max_series {
    return
  }
  self.custom_gauges[name] = value
}

///|
pub fn MetricsRegistry::register_pool_collector(
  self : MetricsRegistry,
  collector : () -> PoolMetricsSnapshot,
) -> Unit {
  self.pool_collectors.push(collector)
}

///|
fn canonical_metric_method(meth : @http.Method) -> @http.Method {
  match meth {
    @http.Method::Custom("GET") => @http.Method::Get
    @http.Method::Custom("HEAD") => @http.Method::Head
    @http.Method::Custom("POST") => @http.Method::Post
    @http.Method::Custom("PUT") => @http.Method::Put
    @http.Method::Custom("PATCH") => @http.Method::Patch
    @http.Method::Custom("DELETE") => @http.Method::Delete
    @http.Method::Custom("OPTIONS") => @http.Method::Options
    @http.Method::Custom("TRACE") => @http.Method::Trace
    @http.Method::Custom("CONNECT") => @http.Method::Connect
    other => other
  }
}

///|
fn format_base_labels(meth : @http.Method, route : String) -> String {
  let meth_escaped = escape_label_value(meth.as_str())
  let route_escaped = escape_label_value(route)
  "method=\"\{meth_escaped}\",route=\"\{route_escaped}\""
}

///|
pub fn MetricsRegistry::record_trace(
  self : MetricsRegistry,
  summary : @core.TraceSummary,
) -> Unit {
  // Never fall back to raw summary.path on 404/405: prevent unbounded label cardinality OOM
  let route = match summary.pattern {
    Some(p) => p
    None => "<unmatched>"
  }
  let meth = canonical_metric_method(summary.meth)
  let mut cached_base_labels : String? = None
  let req_key : ReqMetricKey = { meth, route, status: summary.status, }
  match self.http_requests.get(req_key) {
    Some(entry) => entry.count = entry.count + 1L
    None =>
      if self.http_requests.length() < self.max_series {
        let base = format_base_labels(meth, route)
        cached_base_labels = Some(base)
        self.http_requests[req_key] = {
          formatted_labels: "\{base},status=\"\{summary.status}\"",
          count: 1L,
        }
      }
  }
  let dur_key : DurMetricKey = { meth, route, }
  let clamped_total_us = if summary.total_micros < 0L {
    0L
  } else {
    summary.total_micros
  }
  let dur_secs = clamped_total_us.to_double() / 1000000.0
  match self.http_durations.get(dur_key) {
    Some(entry) => entry.hist.observe(dur_secs)
    None =>
      if self.http_durations.length() < self.max_series {
        let base = match cached_base_labels {
          Some(s) => s
          None => format_base_labels(meth, route)
        }
        let hist = HistogramData::new(self.buckets)
        hist.observe(dur_secs)
        self.http_durations[dur_key] = { formatted_labels: base, hist, }
      }
  }
  for ev in summary.events {
    let idx = phase_index(ev.phase)
    let hist = match self.phase_durations[idx] {
      Some(h) => h
      None => {
        let h = HistogramData::new(self.buckets)
        self.phase_durations[idx] = Some(h)
        h
      }
    }
    let clamped_ev_us = if ev.duration_micros < 0L {
      0L
    } else {
      ev.duration_micros
    }
    hist.observe(clamped_ev_us.to_double() / 1000000.0)
  }
}

///|
fn MetricsRegistry::render_text(
  self : MetricsRegistry,
  openmetrics~ : Bool,
) -> String {
  let sb = StringBuilder()
  if openmetrics {
    sb.write_string("# HELP ciallo_http_requests Total HTTP requests handled\n")
    sb.write_string("# TYPE ciallo_http_requests counter\n")
  } else {
    sb.write_string(
      "# HELP ciallo_http_requests_total Total HTTP requests handled\n",
    )
    sb.write_string("# TYPE ciallo_http_requests_total counter\n")
  }
  self.http_requests.each((_, entry) => {
    sb.write_string(
      "ciallo_http_requests_total{\{entry.formatted_labels}} \{entry.count}\n",
    )
  })

  sb.write_string(
    "# HELP ciallo_http_request_duration_seconds HTTP request duration in seconds\n",
  )
  sb.write_string("# TYPE ciallo_http_request_duration_seconds histogram\n")
  self.http_durations.each((_, entry) => {
    let labels = entry.formatted_labels
    let hist = entry.hist
    for i in 0..<hist.buckets.length() {
      let le = hist.buckets[i]
      let c = hist.counts[i]
      sb.write_string(
        "ciallo_http_request_duration_seconds_bucket{\{labels},le=\"\{le}\"} \{c}\n",
      )
    }
    sb.write_string(
      "ciallo_http_request_duration_seconds_bucket{\{labels},le=\"+Inf\"} \{hist.total_count}\n",
    )
    sb.write_string(
      "ciallo_http_request_duration_seconds_sum{\{labels}} \{hist.sum}\n",
    )
    sb.write_string(
      "ciallo_http_request_duration_seconds_count{\{labels}} \{hist.total_count}\n",
    )
  })

  sb.write_string(
    "# HELP ciallo_lifecycle_phase_duration_seconds Duration spent per ciallo 9-stage LifecyclePhase\n",
  )
  sb.write_string("# TYPE ciallo_lifecycle_phase_duration_seconds histogram\n")
  for idx in 0..<phase_label_names.length() {
    match self.phase_durations[idx] {
      None => ()
      Some(hist) => {
        let phase = phase_label_names[idx]
        for i in 0..<hist.buckets.length() {
          let le = hist.buckets[i]
          let c = hist.counts[i]
          sb.write_string(
            "ciallo_lifecycle_phase_duration_seconds_bucket{phase=\"\{phase}\",le=\"\{le}\"} \{c}\n",
          )
        }
        sb.write_string(
          "ciallo_lifecycle_phase_duration_seconds_bucket{phase=\"\{phase}\",le=\"+Inf\"} \{hist.total_count}\n",
        )
        sb.write_string(
          "ciallo_lifecycle_phase_duration_seconds_sum{phase=\"\{phase}\"} \{hist.sum}\n",
        )
        sb.write_string(
          "ciallo_lifecycle_phase_duration_seconds_count{phase=\"\{phase}\"} \{hist.total_count}\n",
        )
      }
    }
  }

  if !self.pool_collectors.is_empty() {
    sb.write_string(
      "# HELP ciallo_pool_connections Connection pool statistics\n",
    )
    sb.write_string("# TYPE ciallo_pool_connections gauge\n")
    for collector in self.pool_collectors {
      let snap = collector()
      let pn = escape_label_value(snap.name)
      sb.write_string(
        "ciallo_pool_connections{pool=\"\{pn}\",state=\"total\"} \{snap.total}\n",
      )
      sb.write_string(
        "ciallo_pool_connections{pool=\"\{pn}\",state=\"idle\"} \{snap.idle}\n",
      )
      sb.write_string(
        "ciallo_pool_connections{pool=\"\{pn}\",state=\"in_use\"} \{snap.in_use}\n",
      )
    }
  }

  // Group custom counters by base family name (stripping optional `{labels}` and `_total`)
  // so `# TYPE` is emitted once per family and strictly obeys OpenMetrics 1.0 vs Prometheus 0.0.4.
  let counter_families : Map[String, Array[(String, Int64)]] = Map([])
  self.custom_counters.each((raw_name, val) => {
    let (metric_part, label_part) = match raw_name.find("{") {
      Some(idx) => (raw_name[:idx].to_owned(), raw_name[idx:].to_owned())
      None => (raw_name, "")
    }
    let base_name = if metric_part.has_suffix("_total") &&
      metric_part.length() > 6 {
      metric_part[:metric_part.length() - 6].to_owned()
    } else {
      metric_part
    }
    let sample_name = "\{base_name}_total\{label_part}"
    match counter_families.get(base_name) {
      Some(list) => list.push((sample_name, val))
      None => counter_families[base_name] = [(sample_name, val)]
    }
  })
  counter_families.each((base_name, samples) => {
    if openmetrics {
      sb.write_string("# TYPE \{base_name} counter\n")
    } else {
      sb.write_string("# TYPE \{base_name}_total counter\n")
    }
    for s in samples {
      sb.write_string("\{s.0} \{s.1}\n")
    }
  })
  let gauge_families : Map[String, Array[(String, Double)]] = Map([])
  self.custom_gauges.each((raw_name, val) => {
    let base_name = match raw_name.find("{") {
      Some(idx) => raw_name[:idx].to_owned()
      None => raw_name
    }
    match gauge_families.get(base_name) {
      Some(list) => list.push((raw_name, val))
      None => gauge_families[base_name] = [(raw_name, val)]
    }
  })
  gauge_families.each((base_name, samples) => {
    sb.write_string("# TYPE \{base_name} gauge\n")
    for s in samples {
      sb.write_string("\{s.0} \{s.1}\n")
    }
  })
  if openmetrics {
    sb.write_string("# EOF\n")
  }
  sb.to_string()
}

///|
/// Renders metrics in OpenMetrics 1.0 text exposition format (includes `# EOF`).
pub fn MetricsRegistry::render_openmetrics(self : MetricsRegistry) -> String {
  self.render_text(openmetrics=true)
}

///|
/// Renders metrics in Prometheus Text 0.0.4 exposition format (`# TYPE ..._total counter`, omits `# EOF`).
pub fn MetricsRegistry::render_prometheus(self : MetricsRegistry) -> String {
  self.render_text(openmetrics=false)
}
