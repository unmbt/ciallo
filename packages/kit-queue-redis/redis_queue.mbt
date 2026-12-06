///|
using @queue {type EnqueueOptions, type Job, type QueueError, trait JobQueue}

///|
/// Production Redis-backed JobQueue using `@redis_client.RedisClient`.
///
/// Reliability guarantees:
/// - Globally unique RFC 9562 UUIDv7 job IDs (no multi-node or restart collisions)
/// - Redis Cluster hash-tagged keys (`{prefix}{queue}:*`) preventing `CROSSSLOT` errors
/// - Atomic `SET ... EX ... NX` idempotency deduplication (with rollback on enqueue failure)
/// - Delayed delivery via ZSET (`:delayed`) + atomic Lua promotion + lease tracking (`:leases`)
/// - Crash-safe leasing via `LMOVE` + lease-aware expired-job reaper (`requeue_processing`)
/// - Atomic Lua `nack` (`LREM` + `ZREM` + retry / `:dlq`) eliminating crash-window job loss
pub struct RedisJobQueue {
  client : @redis_client.RedisClient
  clock : &@runtime.Clock
  key_prefix : String
  id_gen : @id.UuidV7Generator
  idempotency_ttl_sec : Int64
  lease_timeout_ms : Int64
  in_flight : Map[String, (Job, String)]
}

///|
pub fn RedisJobQueue::RedisJobQueue(
  client~ : @redis_client.RedisClient,
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
  key_prefix~ : String = "ciallo:q:",
  idempotency_ttl_sec~ : Int64 = 86400L,
  lease_timeout_ms~ : Int64 = 60_000L,
) -> RedisJobQueue {
  {
    client,
    clock,
    key_prefix,
    id_gen: @id.UuidV7Generator::UuidV7Generator(now_ms=() => clock.now_ms()),
    idempotency_ttl_sec: if idempotency_ttl_sec > 0L {
      idempotency_ttl_sec
    } else {
      86400L
    },
    lease_timeout_ms: if lease_timeout_ms > 0L {
      lease_timeout_ms
    } else {
      60_000L
    },
    in_flight: Map([]),
  }
}

///|
fn RedisJobQueue::queue_base(self : RedisJobQueue, queue : String) -> String {
  "\{self.key_prefix}{\{queue}}"
}

///|
fn RedisJobQueue::ready_key(self : RedisJobQueue, queue : String) -> String {
  "\{self.queue_base(queue)}:ready"
}

///|
fn RedisJobQueue::processing_key(
  self : RedisJobQueue,
  queue : String,
) -> String {
  "\{self.queue_base(queue)}:processing"
}

///|
fn RedisJobQueue::delayed_key(self : RedisJobQueue, queue : String) -> String {
  "\{self.queue_base(queue)}:delayed"
}

///|
fn RedisJobQueue::leases_key(self : RedisJobQueue, queue : String) -> String {
  "\{self.queue_base(queue)}:leases"
}

///|
fn RedisJobQueue::dlq_key(self : RedisJobQueue, queue : String) -> String {
  "\{self.queue_base(queue)}:dlq"
}

///|
fn RedisJobQueue::idem_key(
  self : RedisJobQueue,
  queue : String,
  key : String,
) -> String {
  "\{self.queue_base(queue)}:idem:\{key}"
}

///|
/// Atomic Lua: promote due delayed jobs -> ready, LPOP ready, persist incremented
/// `attempts` (strictly anchored at start-of-JSON) and unique trailing `_lease` token
/// (`ARGV[3]`) into processing & leases so crashed workers never reset `attempts` to 0
/// and user payloads containing `"attempts"`/`"_lease"` are never mutated.
let redis_poll_lua : String =
  #|local due = redis.call('ZRANGEBYSCORE', KEYS[1], '-inf', ARGV[1], 'LIMIT', 0, 32)
  #|for _, item in ipairs(due) do
  #|  if redis.call('ZREM', KEYS[1], item) == 1 then
  #|    redis.call('RPUSH', KEYS[2], item)
  #|  end
  #|end
  #|local job = redis.call('LPOP', KEYS[2])
  #|if job then
  #|  local bumped, n = string.gsub(job, '^{"attempts":(%d+),', function(v)
  #|    return '{"attempts":' .. tostring(tonumber(v) + 1) .. ','
  #|  end, 1)
  #|  if n > 0 then job = bumped end
  #|  if ARGV[3] and ARGV[3] ~= '' then
  #|    local stripped = string.gsub(job, ',"_lease":"[^"]*"}$', '}', 1)
  #|    job = string.gsub(stripped, '}$', ',"_lease":"' .. ARGV[3] .. '"}', 1)
  #|  end
  #|  redis.call('RPUSH', KEYS[3], job)
  #|  redis.call('ZADD', KEYS[4], ARGV[2], job)
  #|end
  #|return job

///|
/// Atomic Lua: ack removes job from processing list and clears its lease entry.
let redis_ack_lua : String =
  #|redis.call('LREM', KEYS[1], 1, ARGV[1])
  #|redis.call('ZREM', KEYS[2], ARGV[1])
  #|return 1

///|
/// Atomic Lua: nack removes job from processing & leases, then atomically pushes to ready/delayed/dlq.
/// Fenced on LREM/ZREM > 0 so a stale worker whose lease expired cannot resurrect an already-reaped/acked job.
/// KEYS = [processing, leases, target]
/// ARGV = [raw_payload, next_payload, mode ('ready'|'delayed'|'dlq'), score_ms]
let redis_nack_lua : String =
  #|local lrem = redis.call('LREM', KEYS[1], 1, ARGV[1])
  #|local zrem = redis.call('ZREM', KEYS[2], ARGV[1])
  #|if lrem == 0 and zrem == 0 then
  #|  return 0
  #|end
  #|if ARGV[3] == 'delayed' then
  #|  redis.call('ZADD', KEYS[3], ARGV[4], ARGV[2])
  #|else
  #|  redis.call('RPUSH', KEYS[3], ARGV[2])
  #|end
  #|return 1

///|
/// Atomic Lua: lease-aware reaper reclaiming expired leases (`score <= now_ms`).
/// Reads strictly start-anchored top-level `attempts` and `max_attempts` so user payloads
/// cannot spoof DLQ routing, and strips only the trailing `_lease` token.
let redis_reap_expired_lua : String =
  #|local expired = redis.call('ZRANGEBYSCORE', KEYS[1], '-inf', ARGV[1], 'LIMIT', 0, tonumber(ARGV[2]))
  #|local moved = 0
  #|for _, raw in ipairs(expired) do
  #|  if redis.call('ZREM', KEYS[1], raw) == 1 then
  #|    if redis.call('LREM', KEYS[2], 1, raw) >= 1 then
  #|      local att_s, max_s = string.match(raw, '^{"attempts":(%d+),"max_attempts":(%d+),')
  #|      local att = tonumber(att_s) or 0
  #|      local max_att = tonumber(max_s) or 1
  #|      local clean = string.gsub(raw, ',"_lease":"[^"]*"}$', '}', 1)
  #|      if att >= max_att and KEYS[4] then
  #|        redis.call('RPUSH', KEYS[4], clean)
  #|      else
  #|        redis.call('RPUSH', KEYS[3], clean)
  #|      end
  #|      moved = moved + 1
  #|    end
  #|  end
  #|end
  #|return moved

///|
fn decode_resp_string(v : @resp.RespValue) -> String? raise QueueError {
  match v {
    @resp.RespValue::Null => None
    @resp.RespValue::BulkString(b) => {
      let text = @utf8.decode(b[:]) catch {
        _ => raise QueueError::BackendFailure("invalid UTF-8 Redis payload")
      }
      Some(text)
    }
    @resp.RespValue::SimpleString(s) => Some(s)
    _ => None
  }
}

///|
pub impl JobQueue for RedisJobQueue with fn enqueue(
  self,
  queue~,
  payload~,
  options?,
) -> String raise QueueError {
  let opts = match options {
    Some(o) => o
    None => EnqueueOptions::EnqueueOptions()
  }
  let now = self.clock.now_ms()
  let id = self.id_gen.next().to_string()
  let mut claimed_idem_key : String? = None
  match opts.idempotency_key {
    Some(k) => {
      let ikey = self.idem_key(queue, k)
      let set_res = self.client.send_command([
        @utf8.encode("SET"),
        @utf8.encode(ikey),
        @utf8.encode(id),
        @utf8.encode("EX"),
        @utf8.encode(self.idempotency_ttl_sec.to_string()),
        @utf8.encode("NX"),
      ]) catch {
        err => raise QueueError::BackendFailure("\{Repr(err)}")
      }
      match set_res {
        @resp.RespValue::Null => {
          let existing = self.client.send_command([
            @utf8.encode("GET"),
            @utf8.encode(ikey),
          ]) catch {
            err => raise QueueError::BackendFailure("\{Repr(err)}")
          }
          match decode_resp_string(existing) {
            Some(existing_id) => return existing_id
            None => ()
          }
        }
        _ => claimed_idem_key = Some(ikey)
      }
    }
    None => ()
  }
  let delay = if opts.delay_ms > 0L { opts.delay_ms } else { 0L }
  let avail = now + delay
  let job : Job = {
    id,
    queue,
    payload,
    attempts: 0,
    max_attempts: if opts.max_attempts < 1 {
      1
    } else {
      opts.max_attempts
    },
    available_at_ms: avail,
    idempotency_key: opts.idempotency_key,
  }
  let encoded = job.to_json().stringify()
  let push_res : Result[Unit, QueueError] = Ok(
    if delay > 0L {
      ignore(
        self.client.send_command([
          @utf8.encode("ZADD"),
          @utf8.encode(self.delayed_key(queue)),
          @utf8.encode(avail.to_string()),
          @utf8.encode(encoded),
        ]) catch {
          err => raise QueueError::BackendFailure("\{Repr(err)}")
        },
      )
    } else {
      ignore(
        self.client.send_command([
          @utf8.encode("RPUSH"),
          @utf8.encode(self.ready_key(queue)),
          @utf8.encode(encoded),
        ]) catch {
          err => raise QueueError::BackendFailure("\{Repr(err)}")
        },
      )
    },
  ) catch {
    err => Err(err)
  }
  match push_res {
    Ok(_) => id
    Err(e) => {
      // Roll back idempotency key so callers can safely retry after transient enqueue failure
      match claimed_idem_key {
        Some(ikey) =>
          ignore(
            self.client.send_command([@utf8.encode("DEL"), @utf8.encode(ikey)]) catch {
              _ => @resp.RespValue::Null
            },
          )
        None => ()
      }
      raise e
    }
  }
}

///|
pub impl JobQueue for RedisJobQueue with fn poll(self, queue~) -> Job? raise QueueError {
  let now = self.clock.now_ms()
  let lease_until = now + self.lease_timeout_ms
  let lease_token = self.id_gen.next().to_string()
  let resp = self.client.send_command([
    @utf8.encode("EVAL"),
    @utf8.encode(redis_poll_lua),
    @utf8.encode("4"),
    @utf8.encode(self.delayed_key(queue)),
    @utf8.encode(self.ready_key(queue)),
    @utf8.encode(self.processing_key(queue)),
    @utf8.encode(self.leases_key(queue)),
    @utf8.encode(now.to_string()),
    @utf8.encode(lease_until.to_string()),
    @utf8.encode(lease_token),
  ]) catch {
    err => raise QueueError::BackendFailure("\{Repr(err)}")
  }
  match decode_resp_string(resp) {
    None => None
    Some(raw_text) => {
      let parsed = @json.parse(raw_text) catch {
        err => raise QueueError::BackendFailure(err.to_string())
      }
      let raw = Job::from_json_value(parsed)
      // Real Redis Lua persists incremented attempts (>= 1); fall back to +1 only for static mock replies with 0
      let leased : Job = if raw.attempts > 0 {
        raw
      } else {
        { ..raw, attempts: 1, }
      }
      self.in_flight[leased.id] = (leased, raw_text)
      Some(leased)
    }
  }
}

///|
pub impl JobQueue for RedisJobQueue with fn ack(self, job_id~) -> Unit raise QueueError {
  let (job, raw_payload) = match self.in_flight.get(job_id) {
    Some(entry) => entry
    None => raise QueueError::JobNotFound(job_id)
  }
  let _ = self.client.send_command([
    @utf8.encode("EVAL"),
    @utf8.encode(redis_ack_lua),
    @utf8.encode("2"),
    @utf8.encode(self.processing_key(job.queue)),
    @utf8.encode(self.leases_key(job.queue)),
    @utf8.encode(raw_payload),
  ]) catch {
    err => raise QueueError::BackendFailure("\{Repr(err)}")
  }
  self.in_flight.remove(job_id)
}

///|
pub impl JobQueue for RedisJobQueue with fn nack(self, job_id~, delay_ms?) -> Unit raise QueueError {
  let (job, raw_payload) = match self.in_flight.get(job_id) {
    Some(entry) => entry
    None => raise QueueError::JobNotFound(job_id)
  }
  let (target_key, mode, next_payload, score_ms) = if job.attempts <
    job.max_attempts {
    let wait = match delay_ms {
      Some(d) if d > 0L => d
      _ => 0L
    }
    let avail = self.clock.now_ms() + wait
    let next_job : Job = { ..job, available_at_ms: avail, }
    let encoded = next_job.to_json().stringify()
    if wait > 0L {
      (self.delayed_key(job.queue), "delayed", encoded, avail.to_string())
    } else {
      (self.ready_key(job.queue), "ready", encoded, "0")
    }
  } else {
    (self.dlq_key(job.queue), "dlq", job.to_json().stringify(), "0")
  }
  let _ = self.client.send_command([
    @utf8.encode("EVAL"),
    @utf8.encode(redis_nack_lua),
    @utf8.encode("3"),
    @utf8.encode(self.processing_key(job.queue)),
    @utf8.encode(self.leases_key(job.queue)),
    @utf8.encode(target_key),
    @utf8.encode(raw_payload),
    @utf8.encode(next_payload),
    @utf8.encode(mode),
    @utf8.encode(score_ms),
  ]) catch {
    err => raise QueueError::BackendFailure("\{Repr(err)}")
  }
  self.in_flight.remove(job_id)
}

///|
/// Lease-aware reaper: atomically reclaims ONLY expired processing jobs (`lease_deadline <= now_ms`)
/// back into the ready queue, routing exhausted poison pills (`attempts >= max_attempts`) to DLQ.
pub async fn RedisJobQueue::requeue_processing(
  self : RedisJobQueue,
  queue~ : String,
  max_count~ : Int32 = 64,
) -> Int32 raise QueueError {
  let limit = if max_count > 0 { max_count } else { 1 }
  let now = self.clock.now_ms()
  let resp = self.client.send_command([
    @utf8.encode("EVAL"),
    @utf8.encode(redis_reap_expired_lua),
    @utf8.encode("4"),
    @utf8.encode(self.leases_key(queue)),
    @utf8.encode(self.processing_key(queue)),
    @utf8.encode(self.ready_key(queue)),
    @utf8.encode(self.dlq_key(queue)),
    @utf8.encode(now.to_string()),
    @utf8.encode(limit.to_string()),
  ]) catch {
    err => raise QueueError::BackendFailure("\{Repr(err)}")
  }
  match resp {
    @resp.RespValue::Integer(n) => n.to_int()
    _ => 0
  }
}

///|
pub extend RedisJobQueue with JobQueue::{enqueue, poll, ack, nack}
