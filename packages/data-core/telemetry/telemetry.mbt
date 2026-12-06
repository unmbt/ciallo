///|
/// 统一数据查询观测 Span（SQL / Redis / MongoDB 共用）
#derive(Debug, Eq)
pub(all) struct QuerySpan {
  system : String
  operation : String
  statement : String
  duration_micros : Int64
  ok : Bool
  error_summary : String?
  source_loc : String
  traceparent : String?
}

///|
pub type QueryObserver = (QuerySpan) -> Unit

///|
/// 数据观测配置（支持慢查询阈值、SQLCommenter 注入与回调观察器）
pub(all) struct TelemetryConfig {
  slow_threshold_micros : Int64
  sql_commenter : Bool
  observer : QueryObserver?
}

///|
pub fn TelemetryConfig::TelemetryConfig(
  slow_threshold_micros~ : Int64 = 100000L,
  sql_commenter~ : Bool = false,
  observer? : QueryObserver,
) -> TelemetryConfig {
  { slow_threshold_micros, sql_commenter, observer, }
}

///|
pub fn TelemetryConfig::emit(self : TelemetryConfig, span : QuerySpan) -> Unit {
  match self.observer {
    Some(cb) => cb(span)
    None => ()
  }
}

///|
pub fn TelemetryConfig::is_slow(
  self : TelemetryConfig,
  span : QuerySpan,
) -> Bool {
  span.duration_micros >= self.slow_threshold_micros
}

///|
fn sqlcommenter_escape(raw : String) -> String {
  let sb = StringBuilder()
  for ch in raw {
    if ch == '\'' {
      sb.write_string("%27")
    } else if ch == ' ' {
      sb.write_string("%20")
    } else if ch == ',' {
      sb.write_string("%2C")
    } else if ch == '=' {
      sb.write_string("%3D")
    } else if ch == '*' {
      sb.write_string("%2A")
    } else if ch == '/' {
      sb.write_string("%2F")
    } else if ch == '\n' || ch == '\r' {
      sb.write_string("%0A")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// 在 SQL 语句末尾追加 Google SQLCommenter 注释，贯通 W3C traceparent 与源码位置
pub fn inject_sql_commenter(
  sql : String,
  traceparent? : String,
  source_loc? : String,
  route? : String,
) -> String {
  let parts : Array[String] = []
  match route {
    Some(r) =>
      if !r.is_empty() {
        let escaped = sqlcommenter_escape(r)
        parts.push("route='\{escaped}'")
      }
    None => ()
  }
  match source_loc {
    Some(loc) =>
      if !loc.is_empty() {
        let escaped = sqlcommenter_escape(loc)
        parts.push("loc='\{escaped}'")
      }
    None => ()
  }
  match traceparent {
    Some(tp) =>
      if !tp.is_empty() {
        let escaped = sqlcommenter_escape(tp)
        parts.push("traceparent='\{escaped}'")
      }
    None => ()
  }
  if parts.is_empty() {
    return sql
  }
  let comment = parts.join(",")
  "\{sql} /* \{comment} */"
}

///|
fn is_valid_sqlcommenter_pair(part : StringView) -> Bool {
  match part.find("=") {
    None => false
    Some(eq_idx) => {
      if eq_idx <= 0 || eq_idx + 2 >= part.length() {
        return false
      }
      // Key must be ASCII identifier chars [A-Za-z0-9_-]
      for i in 0..<eq_idx {
        let c = part.code_unit_at(i).to_int()
        let ok = (c >= 65 && c <= 90) ||
          (c >= 97 && c <= 122) ||
          (c >= 48 && c <= 57) ||
          c == 95 ||
          c == 45
        if !ok {
          return false
        }
      }
      // Value must be single-quoted without unescaped quotes or block-comment delimiters
      if part.code_unit_at(eq_idx + 1) != '\'' ||
        part.code_unit_at(part.length() - 1) != '\'' {
        return false
      }
      for i in (eq_idx + 2)..<(part.length() - 1) {
        let ch = part.code_unit_at(i)
        if ch == '\'' || ch == '*' || ch == '/' {
          return false
        }
      }
      true
    }
  }
}

///|
/// Returns `true` iff position `limit` in `sql` is outside single-quoted string literals
/// and outside any unclosed `/* ... */` block comment.
fn is_top_level_sql_pos(sql : String, limit : Int32) -> Bool {
  let mut in_single = false
  let mut in_block = false
  let mut i = 0
  while i < limit {
    let c = sql.code_unit_at(i)
    if in_single {
      if c == '\'' {
        if i + 1 < limit && sql.code_unit_at(i + 1) == '\'' {
          i += 2
          continue
        }
        in_single = false
      }
      i += 1
    } else if in_block {
      if c == '*' && i + 1 < limit && sql.code_unit_at(i + 1) == '/' {
        in_block = false
        i += 2
      } else {
        i += 1
      }
    } else if c == '\'' {
      in_single = true
      i += 1
    } else if c == '/' && i + 1 < limit && sql.code_unit_at(i + 1) == '*' {
      in_block = true
      i += 2
    } else {
      i += 1
    }
  }
  !in_single && !in_block
}

///|
/// Strips per-request dynamic `traceparent` / `tracestate` entries from a trailing
/// Google SQLCommenter block (`/* ... */`) while preserving static `route` / `loc` tags
/// and leaving arbitrary SQL comments untouched.
///
/// Drivers use this as the prepared-statement cache key and `Parse` / `prepare` text so
/// enabling `TelemetryConfig(sql_commenter=true)` preserves 100% statement cache hit rates
/// without baking a stale `traceparent` into cached server-side plans.
pub fn strip_sql_commenter_traceparent(sql : String) -> String {
  if !sql.has_suffix(" */") {
    return sql
  }
  let len = sql.length()
  let body_end = len - 3
  // Scan backwards for the matching " /* " opener without crossing another "*/"
  let mut open_idx = -1
  let mut i = body_end - 2
  while i >= 0 {
    if sql.code_unit_at(i) == '*' &&
      i + 1 < body_end &&
      sql.code_unit_at(i + 1) == '/' {
      return sql
    }
    if i + 4 <= body_end &&
      sql.code_unit_at(i) == ' ' &&
      sql.code_unit_at(i + 1) == '/' &&
      sql.code_unit_at(i + 2) == '*' &&
      sql.code_unit_at(i + 3) == ' ' {
      open_idx = i
      break
    }
    i -= 1
  }
  if open_idx < 0 || !is_top_level_sql_pos(sql, open_idx) {
    return sql
  }
  let body = sql[open_idx + 4:body_end]
  if body.is_empty() {
    return sql
  }
  let kept : Array[String] = []
  let mut stripped_any = false
  for part in body.split(",") {
    if !is_valid_sqlcommenter_pair(part) {
      return sql
    }
    let eq_idx = match part.find("=") {
      Some(idx) => idx
      None => return sql
    }
    let key = part[:eq_idx]
    if key == "traceparent" || key == "tracestate" {
      stripped_any = true
    } else {
      kept.push(part.to_owned())
    }
  }
  if !stripped_any {
    return sql
  }
  let prefix = sql[:open_idx].to_owned()
  if kept.is_empty() {
    prefix
  } else {
    let comment = kept.join(",")
    "\{prefix} /* \{comment} */"
  }
}

///|
priv enum FlightState[V] {
  Pending
  Resolved(V)
  Failed(Error)
  LeaderCancelled
}

///|
priv struct Flight[V] {
  cond : @async.Cond
  mut state : FlightState[V]
}

///|
/// 无锁协作式请求合并器（防缓存击穿与并发回源放大；Leader 取消时自动唤醒并晋升存活 Follower 接管重试）
pub struct SingleFlight[V] {
  priv inflight : Map[String, Flight[V]]
}

///|
pub fn[V] SingleFlight::SingleFlight() -> SingleFlight[V] {
  { inflight: Map([]), }
}

///|
pub fn[V] SingleFlight::in_flight_count(self : SingleFlight[V]) -> Int32 {
  self.inflight.length()
}

///|
pub async fn[V] SingleFlight::do_once(
  self : SingleFlight[V],
  key : StringView,
  loader : async () -> V,
) -> V {
  let k = key.to_owned()
  for ;; {
    match self.inflight.get(k) {
      Some(existing) => {
        while existing.state is Pending {
          existing.cond.wait()
        }
        match existing.state {
          Resolved(v) => return v
          Failed(err) => raise err
          LeaderCancelled => continue
          Pending => continue
        }
      }
      None => {
        let flight : Flight[V] = { cond: @async.Cond::Cond(), state: Pending, }
        self.inflight[k] = flight
        defer {
          if flight.state is Pending {
            flight.state = LeaderCancelled
          }
          match self.inflight.get(k) {
            Some(cur) if physical_equal(cur, flight) => self.inflight.remove(k)
            _ => ()
          }
          flight.cond.broadcast()
        }
        let outcome : Result[V, Error] = Ok(loader()) catch { err => Err(err) }
        match outcome {
          Ok(val) => {
            flight.state = Resolved(val)
            return val
          }
          Err(err) => {
            flight.state = Failed(err)
            raise err
          }
        }
      }
    }
  }
}
