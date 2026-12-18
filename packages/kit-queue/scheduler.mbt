///|
#derive(Debug, Eq)
pub(all) struct CronTime {
  minute : Int32
  hour : Int32
  day_of_month : Int32
  month : Int32
  day_of_week : Int32
}

///|
#derive(Debug, Eq)
pub struct CronExpr {
  raw : String
  second : String
  minute : String
  hour : String
  day_of_month : String
  month : String
  day_of_week : String
  priv has_seconds : Bool
  priv second_mask : UInt64
  priv minute_mask : UInt64
  priv hour_mask : UInt32
  priv dom_mask : UInt32
  priv month_mask : UInt32
  priv dow_mask : UInt32
}

///|
/// Returns `true` when this expression was parsed with an explicit 6th seconds field.
pub fn CronExpr::has_seconds(self : CronExpr) -> Bool {
  self.has_seconds
}

///|
fn split_cron_tokens(expr : StringView) -> Array[String] {
  let parts : Array[String] = []
  let sb = StringBuilder()
  let mut has_chars = false
  for ch in expr {
    if ch == ' ' || ch == '\t' || ch == '\r' || ch == '\n' {
      if has_chars {
        parts.push(sb.to_string())
        sb.reset()
        has_chars = false
      }
    } else {
      sb.write_char(ch)
      has_chars = true
    }
  }
  if has_chars {
    parts.push(sb.to_string())
  }
  parts
}

///|
fn parse_uint_ascii(s : StringView) -> Int32? {
  let mut has_digit = false
  let mut val = 0
  let mut len = 0
  for ch in s {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return None
    }
    len += 1
    if len > 6 {
      return None
    }
    val = val * 10 + (c - 48)
    has_digit = true
  }
  if has_digit {
    Some(val)
  } else {
    None
  }
}

///|
fn ascii_upper(s : StringView) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c >= 97 && c <= 122 {
      sb.write_char((c - 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn parse_cron_atom(s : StringView, is_month~ : Bool, is_dow~ : Bool) -> Int32? {
  match parse_uint_ascii(s) {
    Some(n) => Some(n)
    None => {
      let up = ascii_upper(s)
      if is_month {
        match up {
          "JAN" => Some(1)
          "FEB" => Some(2)
          "MAR" => Some(3)
          "APR" => Some(4)
          "MAY" => Some(5)
          "JUN" => Some(6)
          "JUL" => Some(7)
          "AUG" => Some(8)
          "SEP" => Some(9)
          "OCT" => Some(10)
          "NOV" => Some(11)
          "DEC" => Some(12)
          _ => None
        }
      } else if is_dow {
        match up {
          "SUN" => Some(0)
          "MON" => Some(1)
          "TUE" => Some(2)
          "WED" => Some(3)
          "THU" => Some(4)
          "FRI" => Some(5)
          "SAT" => Some(6)
          _ => None
        }
      } else {
        None
      }
    }
  }
}

///|
fn parse_cron_field(
  field : StringView,
  name : String,
  min_val : Int32,
  max_val : Int32,
  allow_question~ : Bool = false,
  is_month~ : Bool = false,
  is_dow~ : Bool = false,
) -> UInt64 raise QueueError {
  let trimmed = field.trim()
  if trimmed.is_empty() {
    raise QueueError::InvalidCron("empty \{name} field")
  }
  let mut mask = 0UL
  for raw_item in trimmed.split(",") {
    let item = raw_item.trim()
    if item.is_empty() {
      raise QueueError::InvalidCron("empty list item in \{name} field")
    }
    let (base, step, has_step) = match item.find("/") {
      Some(slash) => {
        let base_part = item[:slash]
        let step_part = item[slash + 1:]
        match parse_uint_ascii(step_part) {
          Some(s) if s > 0 => (base_part, s, true)
          _ =>
            raise QueueError::InvalidCron(
              "invalid step in \{name} field: \{item.to_owned()}",
            )
        }
      }
      None => (item, 1, false)
    }
    let (lo, hi) = if base == "*" {
      (min_val, max_val)
    } else if base == "?" {
      if allow_question && !has_step {
        (min_val, max_val)
      } else {
        raise QueueError::InvalidCron(
          "unexpected '?' in \{name} field: \{item.to_owned()}",
        )
      }
    } else {
      match base.find("-") {
        Some(dash) => {
          let lo_part = base[:dash]
          let hi_part = base[dash + 1:]
          match
            (
              parse_cron_atom(lo_part, is_month~, is_dow~),
              parse_cron_atom(hi_part, is_month~, is_dow~),
            ) {
            (Some(a), Some(b)) if a >= min_val && a <= b && b <= max_val =>
              (a, b)
            _ =>
              raise QueueError::InvalidCron(
                "invalid range in \{name} field: \{item.to_owned()}",
              )
          }
        }
        None =>
          match parse_cron_atom(base, is_month~, is_dow~) {
            Some(v) if v >= min_val && v <= max_val =>
              if has_step {
                (v, max_val)
              } else {
                (v, v)
              }
            _ =>
              raise QueueError::InvalidCron(
                "invalid value in \{name} field: \{item.to_owned()}",
              )
          }
      }
    }
    let mut cur = lo
    while cur <= hi {
      let bit = if is_dow && cur == 7 { 0 } else { cur }
      mask = mask | (1UL << bit)
      cur += step
    }
  }
  if mask == 0UL {
    raise QueueError::InvalidCron("no matching values in \{name} field")
  }
  mask
}

///|
fn parse_cron_fields(
  raw : String,
  second : String,
  minute : String,
  hour : String,
  day_of_month : String,
  month : String,
  day_of_week : String,
  has_seconds : Bool,
) -> CronExpr raise QueueError {
  let second_mask = parse_cron_field(second, "second", 0, 59)
  let minute_mask = parse_cron_field(minute, "minute", 0, 59)
  let hour_mask = parse_cron_field(hour, "hour", 0, 23).to_uint()
  let dom_mask = parse_cron_field(
    day_of_month,
    "day_of_month",
    1,
    31,
    allow_question=true,
  ).to_uint()
  let month_mask = parse_cron_field(month, "month", 1, 12, is_month=true).to_uint()
  let dow_mask = parse_cron_field(
    day_of_week,
    "day_of_week",
    0,
    7,
    allow_question=true,
    is_dow=true,
  ).to_uint()
  {
    raw,
    second,
    minute,
    hour,
    day_of_month,
    month,
    day_of_week,
    has_seconds,
    second_mask,
    minute_mask,
    hour_mask,
    dom_mask,
    month_mask,
    dow_mask,
  }
}

///|
/// Parses a standard 5-field cron expression (`min hour dom month dow`).
/// Second defaults to `0`.
pub fn CronExpr::parse(expr : StringView) -> CronExpr raise QueueError {
  let parts = split_cron_tokens(expr)
  if parts.length() != 5 {
    raise QueueError::InvalidCron(
      "expected 5-field cron expression (min hour dom month dow)",
    )
  }
  parse_cron_fields(
    expr.trim().to_owned(),
    "0",
    parts[0],
    parts[1],
    parts[2],
    parts[3],
    parts[4],
    false,
  )
}

///|
/// Parses a 6-field cron expression with leading seconds (`sec min hour dom month dow`).
pub fn CronExpr::parse_with_seconds(
  expr : StringView,
) -> CronExpr raise QueueError {
  let parts = split_cron_tokens(expr)
  if parts.length() != 6 {
    raise QueueError::InvalidCron(
      "expected 6-field cron expression (sec min hour dom month dow)",
    )
  }
  parse_cron_fields(
    expr.trim().to_owned(),
    parts[0],
    parts[1],
    parts[2],
    parts[3],
    parts[4],
    parts[5],
    true,
  )
}

///|
/// Automatically parses either a 5-field (`min hour dom month dow`) or 6-field
/// (`sec min hour dom month dow`) cron expression based on whitespace-delimited field count.
pub fn CronExpr::parse_auto(expr : StringView) -> CronExpr raise QueueError {
  parse_cron_5_or_6(expr)
}

///|
fn parse_cron_5_or_6(expr : StringView) -> CronExpr raise QueueError {
  let parts = split_cron_tokens(expr)
  if parts.length() == 5 {
    parse_cron_fields(
      expr.trim().to_owned(),
      "0",
      parts[0],
      parts[1],
      parts[2],
      parts[3],
      parts[4],
      false,
    )
  } else if parts.length() == 6 {
    parse_cron_fields(
      expr.trim().to_owned(),
      parts[0],
      parts[1],
      parts[2],
      parts[3],
      parts[4],
      parts[5],
      true,
    )
  } else {
    raise QueueError::InvalidCron("expected 5-field or 6-field cron expression")
  }
}

///|
fn has_bit_u64(mask : UInt64, bit : Int32) -> Bool {
  bit >= 0 && bit < 64 && ((mask >> bit) & 1UL) != 0UL
}

///|
fn has_bit_u32(mask : UInt32, bit : Int32) -> Bool {
  bit >= 0 && bit < 32 && ((mask >> bit) & 1U) != 0U
}

///|
fn next_bit_u64(mask : UInt64, from : Int32, max_val : Int32) -> Int32? {
  let mut i = if from < 0 { 0 } else { from }
  while i <= max_val {
    if ((mask >> i) & 1UL) != 0UL {
      return Some(i)
    }
    i += 1
  }
  None
}

///|
fn next_bit_u32(mask : UInt32, from : Int32, max_val : Int32) -> Int32? {
  let mut i = if from < 0 { 0 } else { from }
  while i <= max_val {
    if ((mask >> i) & 1U) != 0U {
      return Some(i)
    }
    i += 1
  }
  None
}

///|
pub fn CronExpr::matches(self : CronExpr, t : CronTime) -> Bool {
  let dow = if t.day_of_week == 7 { 0 } else { t.day_of_week }
  has_bit_u64(self.minute_mask, t.minute) &&
  has_bit_u32(self.hour_mask, t.hour) &&
  has_bit_u32(self.dom_mask, t.day_of_month) &&
  has_bit_u32(self.month_mask, t.month) &&
  has_bit_u32(self.dow_mask, dow)
}

///|
fn floor_div64(a : Int64, b : Int64) -> Int64 {
  let q = a / b
  let r = a % b
  if r < 0L {
    q - 1L
  } else {
    q
  }
}

///|
fn is_leap_year(year : Int32) -> Bool {
  (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

///|
fn days_in_month(year : Int32, month : Int32) -> Int32 {
  match month {
    1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
    4 | 6 | 9 | 11 => 30
    2 => if is_leap_year(year) { 29 } else { 28 }
    _ => 0
  }
}

///|
/// Howard Hinnant's civil-to-days algorithm (days since 1970-01-01).
fn days_from_civil(y0 : Int32, m : Int32, d : Int32) -> Int64 {
  let y = (if m <= 2 { y0 - 1 } else { y0 }).to_int64()
  let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
  let yoe = y - era * 400L
  let mp = (if m > 2 { m - 3 } else { m + 9 }).to_int64()
  let doy = (153L * mp + 2L) / 5L + d.to_int64() - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
/// Howard Hinnant's days-to-civil algorithm (days since 1970-01-01 -> (year, month, day)).
fn civil_from_days(z0 : Int64) -> (Int32, Int32, Int32) {
  let z = z0 + 719468L
  let era = if z >= 0L { z / 146097L } else { (z - 146096L) / 146097L }
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = doy - (153L * mp + 2L) / 5L + 1L
  let m = if mp < 10L { mp + 3L } else { mp - 9L }
  let year = if m <= 2L { y + 1L } else { y }
  (year.to_int(), m.to_int(), d.to_int())
}

///|
/// Day of week from days since 1970-01-01 (0=Sun, 1=Mon, ..., 6=Sat).
fn weekday_from_days(days : Int64) -> Int32 {
  let r = (days + 4L) % 7L
  (if r < 0L { r + 7L } else { r }).to_int()
}

///|
/// Computes the next UTC epoch millisecond strictly after `after_ms` matching this cron
/// expression evaluated in the fixed timezone offset `tz_offset_mins` (e.g. `480` for UTC+8).
///
/// Uses a bounded 400-year Gregorian search window (covering a complete leap/weekday cycle)
/// so unreachable dates such as Feb 30 return `None` quickly without looping indefinitely.
pub fn CronExpr::next_run_ms(
  self : CronExpr,
  after_ms~ : Int64,
  tz_offset_mins~ : Int32 = 0,
) -> Int64? {
  let tz_offset_ms = tz_offset_mins.to_int64() * 60_000L
  let start_local_sec = floor_div64(after_ms + tz_offset_ms, 1000L) + 1L
  let start_days = floor_div64(start_local_sec, 86_400L)
  let sec_of_day = (start_local_sec - start_days * 86_400L).to_int()
  let (start_year, start_month, start_day) = civil_from_days(start_days)
  let max_year = if start_year > 9599 { 9999 } else { start_year + 400 }

  let mut year = start_year
  let mut month = start_month
  let mut day = start_day
  let mut hour = sec_of_day / 3600
  let mut minute = sec_of_day % 3600 / 60
  let mut second = sec_of_day % 60

  while year <= max_year {
    // 1. Month
    match next_bit_u32(self.month_mask, month, 12) {
      None => {
        year += 1
        month = 1
        day = 1
        hour = 0
        minute = 0
        second = 0
        continue
      }
      Some(m) =>
        if m != month {
          month = m
          day = 1
          hour = 0
          minute = 0
          second = 0
        }
    }

    // 2. Day of month & day of week
    let max_day = days_in_month(year, month)
    let mut found_day = false
    let mut d = day
    while d <= max_day {
      if has_bit_u32(self.dom_mask, d) {
        let dow = weekday_from_days(days_from_civil(year, month, d))
        if has_bit_u32(self.dow_mask, dow) {
          if d != day {
            day = d
            hour = 0
            minute = 0
            second = 0
          }
          found_day = true
          break
        }
      }
      d += 1
    }
    if !found_day {
      month += 1
      if month > 12 {
        year += 1
        month = 1
      }
      day = 1
      hour = 0
      minute = 0
      second = 0
      continue
    }

    // 3. Hour
    match next_bit_u32(self.hour_mask, hour, 23) {
      None => {
        day += 1
        if day > max_day {
          month += 1
          if month > 12 {
            year += 1
            month = 1
          }
          day = 1
        }
        hour = 0
        minute = 0
        second = 0
        continue
      }
      Some(h) =>
        if h != hour {
          hour = h
          minute = 0
          second = 0
        }
    }

    // 4. Minute
    match next_bit_u64(self.minute_mask, minute, 59) {
      None => {
        hour += 1
        if hour > 23 {
          day += 1
          if day > max_day {
            month += 1
            if month > 12 {
              year += 1
              month = 1
            }
            day = 1
          }
          hour = 0
        }
        minute = 0
        second = 0
        continue
      }
      Some(mi) =>
        if mi != minute {
          minute = mi
          second = 0
        }
    }

    // 5. Second
    match next_bit_u64(self.second_mask, second, 59) {
      None => {
        minute += 1
        if minute > 59 {
          hour += 1
          if hour > 23 {
            day += 1
            if day > max_day {
              month += 1
              if month > 12 {
                year += 1
                month = 1
              }
              day = 1
            }
            hour = 0
          }
          minute = 0
        }
        second = 0
        continue
      }
      Some(s) => {
        second = s
        let match_days = days_from_civil(year, month, day)
        let match_local_sec = match_days * 86_400L +
          hour.to_int64() * 3600L +
          minute.to_int64() * 60L +
          second.to_int64()
        return Some(match_local_sec * 1000L - tz_offset_ms)
      }
    }
  }
  None
}

///|
/// Computes up to `count` upcoming UTC epoch millisecond trigger timestamps strictly after `after_ms`.
pub fn CronExpr::next_n_runs_ms(
  self : CronExpr,
  after_ms~ : Int64,
  count~ : Int32,
  tz_offset_mins~ : Int32 = 0,
) -> Array[Int64] {
  if count <= 0 {
    return []
  }
  let out : Array[Int64] = Array(capacity=count)
  let mut cursor = after_ms
  for _ in 0..<count {
    match self.next_run_ms(after_ms=cursor, tz_offset_mins~) {
      Some(next_ms) => {
        out.push(next_ms)
        cursor = next_ms
      }
      None => break
    }
  }
  out
}

///|
struct ScheduledEntry {
  name : String
  expr : CronExpr
  run : async () -> Unit
}

///|
/// Portable Cron Scheduler usable on Native loops or Cloudflare Cron Triggers.
pub struct Scheduler {
  tasks : Array[ScheduledEntry]
}

///|
pub fn Scheduler::Scheduler() -> Scheduler {
  { tasks: [], }
}

///|
pub fn Scheduler::schedule(
  self : Scheduler,
  name~ : String,
  cron~ : StringView,
  run : async () -> Unit,
) -> Scheduler raise QueueError {
  let expr = CronExpr::parse(cron)
  self.tasks.push({ name, expr, run, })
  self
}

///|
pub async fn Scheduler::tick(self : Scheduler, now : CronTime) -> Array[String] {
  let ran : Array[String] = []
  for task in self.tasks {
    if task.expr.matches(now) {
      (task.run)()
      ran.push(task.name)
    }
  }
  ran
}

///|
/// Cloudflare Workers Queue message envelope for zero-glue `queue(batch, env, ctx)` handlers.
#derive(Debug, Eq)
pub(all) struct CfQueueMessage {
  id : String
  timestamp_ms : Int64
  body : Json
  attempts : Int32
}

///|
#derive(Debug, Eq)
pub(all) struct CfQueueBatch {
  queue : String
  messages : Array[CfQueueMessage]
}

///|
#derive(Debug, Eq)
pub(all) struct CfBatchOutcome {
  acked : Array[String]
  retried : Array[String]
}

///|
/// Dispatches a Cloudflare Queues batch through a typed async handler,
/// recording per-message `ack` vs `retry` outcomes.
pub async fn dispatch_cf_queue_batch(
  batch : CfQueueBatch,
  handler : async (CfQueueMessage) -> Unit,
) -> CfBatchOutcome {
  let acked : Array[String] = []
  let retried : Array[String] = []
  for msg in batch.messages {
    try handler(msg) catch {
      _ => retried.push(msg.id)
    } noraise {
      _ => acked.push(msg.id)
    }
  }
  { acked, retried, }
}

///|
/// Cloudflare Workers Cron Trigger event envelope.
#derive(Debug, Eq)
pub(all) struct CfCronEvent {
  cron : String
  scheduled_time_ms : Int64
}

///|
/// Dispatches a Cloudflare Workers Cron Trigger event to matching `Scheduler` tasks.
pub async fn dispatch_cf_cron(
  scheduler : Scheduler,
  event : CfCronEvent,
) -> Array[String] {
  let ran : Array[String] = []
  for task in scheduler.tasks {
    if task.expr.raw == event.cron.trim().to_owned() {
      (task.run)()
      ran.push(task.name)
    }
  }
  ran
}
