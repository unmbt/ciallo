///|
/// 强类型 Redis 客户端依赖注入键（供 CapabilityBundle 注册并在 Handler 中 ctx.state(redis_key) 获取）
pub let redis_key : @runtime.ContextKey[@redis_client.RedisClient] = @runtime.ContextKey::ContextKey(
  "ciallo.redis.client",
  missing_status=500,
)

///|
/// 强类型 KvStore 依赖注入键
pub let kv_key : @runtime.ContextKey[&@runtime.KvStore] = @runtime.ContextKey::ContextKey(
  "ciallo.redis.kv",
  missing_status=500,
)

///|
/// 强类型分布式锁依赖注入键
pub let lock_key : @runtime.ContextKey[@redis_client.RedisLock] = @runtime.ContextKey::ContextKey(
  "ciallo.redis.lock",
  missing_status=500,
)

///|
/// 将 unmbt/ciallo-redis 无缝桥接为 unmbt/ciallo/runtime::KvStore（本地 MemoryKv <-> 生产 Redis 一键切换）
pub struct RedisKvStore {
  client : @redis_client.RedisClient
  namespace_prefix : String
}

///|
pub fn RedisKvStore::RedisKvStore(
  client : @redis_client.RedisClient,
  namespace_prefix~ : String = "",
) -> RedisKvStore {
  { client, namespace_prefix, }
}

///|
fn RedisKvStore::scoped_key(self : RedisKvStore, key : StringView) -> String {
  if self.namespace_prefix.is_empty() {
    key.to_owned()
  } else {
    "\{self.namespace_prefix}\{key}"
  }
}

///|
fn map_redis_to_runtime_err(err : @codec.DataError) -> @runtime.RuntimeError {
  match err {
    @codec.DataError::Timeout(..) | @codec.DataError::PoolExhausted(..) =>
      @runtime.RuntimeError::Timeout(err.summary())
    @codec.DataError::ConnectionFailed(_) =>
      @runtime.RuntimeError::Unavailable(err.summary())
    _ => @runtime.RuntimeError::IoFailure(err.summary())
  }
}

///|
pub impl @runtime.KvStore for RedisKvStore with fn supports_atomic_cas(_self) -> Bool {
  true
}

///|
pub impl @runtime.KvStore for RedisKvStore with fn get(self, key) -> String? raise @runtime.RuntimeError {
  self.client.get(self.scoped_key(key)) catch {
    err => raise map_redis_to_runtime_err(err)
  }
}

///|
pub impl @runtime.KvStore for RedisKvStore with fn put(
  self,
  key,
  value,
  ttl_sec?,
) -> Unit raise @runtime.RuntimeError {
  let scoped = self.scoped_key(key)
  match ttl_sec {
    Some(sec) if sec <= 0 =>
      ignore(
        self.client.del([scoped]) catch {
          err => raise map_redis_to_runtime_err(err)
        },
      )
    _ =>
      ignore(
        self.client.set(scoped, value, ex?=ttl_sec) catch {
          err => raise map_redis_to_runtime_err(err)
        },
      )
  }
}

///|
/// Atomic Redis `SET key value [EX ttl_sec] NX` for distributed locks & idempotency.
pub impl @runtime.KvStore for RedisKvStore with fn put_if_absent(
  self,
  key,
  value,
  ttl_sec?,
) -> Bool raise @runtime.RuntimeError {
  let scoped = self.scoped_key(key)
  match ttl_sec {
    Some(sec) if sec <= 0 => {
      let existing = self.client.get(scoped) catch {
        err => raise map_redis_to_runtime_err(err)
      }
      existing is None
    }
    _ => {
      let res = self.client.set(scoped, value, ex?=ttl_sec, nx=true) catch {
        err => raise map_redis_to_runtime_err(err)
      }
      res is Some(_)
    }
  }
}

///|
let redis_delete_if_equals_lua : String =
  #|if redis.call('GET', KEYS[1]) == ARGV[1] then
  #|  return redis.call('DEL', KEYS[1])
  #|else
  #|  return 0
  #|end

///|
let redis_delete_if_equals_sha1 : String = @redis_client.sha1_str_hex(
  redis_delete_if_equals_lua,
)

///|
pub impl @runtime.KvStore for RedisKvStore with fn delete(self, key) -> Unit raise @runtime.RuntimeError {
  ignore(
    self.client.del([self.scoped_key(key)]) catch {
      err => raise map_redis_to_runtime_err(err)
    },
  )
}

///|
/// Atomic Redis compare-and-delete via Lua (`GET == ARGV[1] -> DEL`) using cached `EVALSHA` with `NOSCRIPT` fallback.
pub impl @runtime.KvStore for RedisKvStore with fn delete_if_equals(
  self,
  key,
  expected,
) -> Bool raise @runtime.RuntimeError {
  let scoped = self.scoped_key(key)
  let resp = self.client.evalsha_cached(
    redis_delete_if_equals_lua,
    redis_delete_if_equals_sha1,
    keys=[scoped],
    args=[expected.to_owned()],
  ) catch {
    err => raise map_redis_to_runtime_err(err)
  }
  match resp {
    @resp.RespValue::Integer(n) => n > 0L
    _ => false
  }
}

///|
let redis_cas_lua : String =
  #|if redis.call('GET', KEYS[1]) == ARGV[1] then
  #|  redis.call('SET', KEYS[1], ARGV[2])
  #|  return 1
  #|else
  #|  return 0
  #|end

///|
let redis_cas_sha1 : String = @redis_client.sha1_str_hex(redis_cas_lua)

///|
let redis_cas_ex_lua : String =
  #|if redis.call('GET', KEYS[1]) == ARGV[1] then
  #|  redis.call('SET', KEYS[1], ARGV[2], 'EX', ARGV[3])
  #|  return 1
  #|else
  #|  return 0
  #|end

///|
let redis_cas_ex_sha1 : String = @redis_client.sha1_str_hex(redis_cas_ex_lua)

///|
let redis_expire_if_equals_lua : String =
  #|if redis.call('GET', KEYS[1]) == ARGV[1] then
  #|  return redis.call('EXPIRE', KEYS[1], ARGV[2])
  #|else
  #|  return 0
  #|end

///|
let redis_expire_if_equals_sha1 : String = @redis_client.sha1_str_hex(
  redis_expire_if_equals_lua,
)

///|
/// Atomic Redis compare-and-swap via cached `EVALSHA` Lua (`GET == ARGV[1] -> SET [EX]`).
/// When `ttl_sec` is `Some(sec)` with `sec <= 0`, delegates to `delete_if_equals`.
pub impl @runtime.KvStore for RedisKvStore with fn compare_and_swap(
  self,
  key,
  expected,
  new_value,
  ttl_sec?,
) -> Bool raise @runtime.RuntimeError {
  match ttl_sec {
    Some(sec) if sec <= 0 =>
      @runtime.KvStore::delete_if_equals(self, key, expected)
    Some(sec) => {
      let scoped = self.scoped_key(key)
      let resp = self.client.evalsha_cached(
        redis_cas_ex_lua,
        redis_cas_ex_sha1,
        keys=[scoped],
        args=[expected.to_owned(), new_value.to_owned(), sec.to_string()],
      ) catch {
        err => raise map_redis_to_runtime_err(err)
      }
      match resp {
        @resp.RespValue::Integer(n) => n > 0L
        _ => false
      }
    }
    None => {
      let scoped = self.scoped_key(key)
      let resp = self.client.evalsha_cached(
        redis_cas_lua,
        redis_cas_sha1,
        keys=[scoped],
        args=[expected.to_owned(), new_value.to_owned()],
      ) catch {
        err => raise map_redis_to_runtime_err(err)
      }
      match resp {
        @resp.RespValue::Integer(n) => n > 0L
        _ => false
      }
    }
  }
}

///|
/// Atomic Redis conditional TTL update via cached `EVALSHA` Lua (`GET == ARGV[1] -> EXPIRE`).
/// When `ttl_sec <= 0`, delegates to `delete_if_equals`.
pub impl @runtime.KvStore for RedisKvStore with fn expire_if_equals(
  self,
  key,
  expected,
  ttl_sec,
) -> Bool raise @runtime.RuntimeError {
  if ttl_sec <= 0 {
    return @runtime.KvStore::delete_if_equals(self, key, expected)
  }
  let scoped = self.scoped_key(key)
  let resp = self.client.evalsha_cached(
    redis_expire_if_equals_lua,
    redis_expire_if_equals_sha1,
    keys=[scoped],
    args=[expected.to_owned(), ttl_sec.to_string()],
  ) catch {
    err => raise map_redis_to_runtime_err(err)
  }
  match resp {
    @resp.RespValue::Integer(n) => n > 0L
    _ => false
  }
}

///|
/// Adapts a `RedisClient` into an `EVALSHA`-cached Lua evaluator returning `Array[Int64]`,
/// directly compatible with `@resilience.RedisRateLimiter::RedisRateLimiter(eval_lua=redis_eval_lua(client))`.
/// Caches SHA-1 digests per script source (bounded to 256 entries) and falls back to `EVAL` only on `NOSCRIPT`.
pub fn redis_eval_lua(
  client : @redis_client.RedisClient,
) -> async (String, Array[String], Array[String]) -> Array[Int64] {
  let sha_cache : Map[String, String] = Map([])
  async fn(script, keys, args) -> Array[Int64] {
    let sha = match sha_cache.get(script) {
      Some(s) => s
      None => {
        let computed = @redis_client.sha1_str_hex(script)
        if sha_cache.length() >= 256 {
          sha_cache.clear()
        }
        sha_cache[script] = computed
        computed
      }
    }
    let resp = client.evalsha_cached(script, sha, keys~, args~)
    match resp {
      @resp.RespValue::Array(items) => {
        let out : Array[Int64] = Array(capacity=items.length())
        for item in items {
          match item {
            @resp.RespValue::Integer(n) => out.push(n)
            @resp.RespValue::BulkString(b) => {
              let s = @utf8.decode(b) catch { _ => "0" }
              out.push(@string.parse_int64(s) catch { _ => 0L })
            }
            @resp.RespValue::SimpleString(s) =>
              out.push(@string.parse_int64(s) catch { _ => 0L })
            _ => out.push(0L)
          }
        }
        out
      }
      @resp.RespValue::Integer(n) => [n]
      _ => []
    }
  }
}

///|
/// Built-in readiness `HealthCheck` executing `PING` against a `@redis_client.RedisClient`.
pub struct RedisHealthCheck {
  priv name : String
  priv client : @redis_client.RedisClient
}

///|
pub fn RedisHealthCheck::RedisHealthCheck(
  client : @redis_client.RedisClient,
  name~ : String = "ciallo-redis",
) -> RedisHealthCheck {
  { name, client, }
}

///|
pub impl @runtime.HealthCheck for RedisHealthCheck with fn check_name(self) -> String {
  self.name
}

///|
pub impl @runtime.HealthCheck for RedisHealthCheck with fn check(self) -> @runtime.HealthStatus {
  let start = @async.now()
  let res : Result[String, @codec.DataError] = Ok(self.client.ping()) catch {
    err => Err(err)
  }
  let elapsed = (@async.now() - start) * 1000L
  match res {
    Ok(pong) =>
      {
        name: self.name,
        ok: true,
        detail: Some(pong),
        elapsed_micros: elapsed,
      }
    Err(e) =>
      {
        name: self.name,
        ok: false,
        detail: Some(e.summary()),
        elapsed_micros: elapsed,
      }
  }
}

///|
priv struct RedisLifecycle {
  name : String
  client : @redis_client.RedisClient
}

///|
impl @runtime.Lifecycle for RedisLifecycle with fn lifecycle_name(self) -> String {
  self.name
}

///|
impl @runtime.Lifecycle for RedisLifecycle with fn on_start(_self) -> Unit {
  @async.pause()
}

///|
impl @runtime.Lifecycle for RedisLifecycle with fn on_stop(self) -> Unit {
  self.client.close()
}

///|
impl @runtime.Lifecycle for RedisLifecycle with fn run_background(self) -> Unit {
  self.client.run_flusher()
}

///|
priv struct RedisBundle {
  name : String
  seed : String?
  client : @redis_client.RedisClient
  namespace_prefix : String
}

///|
impl @core.CapabilityBundle for RedisBundle with fn meta(self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name=self.name, seed?=self.seed)
}

///|
impl @core.CapabilityBundle for RedisBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  let kv = RedisKvStore::RedisKvStore(
    self.client,
    namespace_prefix=self.namespace_prefix,
  )
  let lock = @redis_client.RedisLock::RedisLock(
    self.client,
    key_prefix=self.namespace_prefix,
  )
  ignore(app.provide(redis_key, self.client))
  ignore(app.provide(kv_key, kv as &@runtime.KvStore))
  ignore(app.provide(lock_key, lock))
  ignore(
    app.provide(
      distributed_lock_key,
      RedisDistributedLock::from_lock(lock) as &@runtime.DistributedLock,
    ),
  )
  ignore(
    app.register_health_check(
      RedisHealthCheck::RedisHealthCheck(self.client, name=self.name)
      as &@runtime.HealthCheck,
    ),
  )
  ignore(
    app.register_lifecycle(
      ({ name: self.name, client: self.client, } : RedisLifecycle)
      as &@runtime.Lifecycle,
    ),
  )
}

///|
/// 一键 Redis Web 能力包：挂载 redis_key + kv_key Provider、/readyz PING 探针与 on_stop 优雅关闭
pub fn bundle_client(
  client : @redis_client.RedisClient,
  name~ : String = "ciallo-redis",
  seed? : String,
  namespace_prefix~ : String = "",
) -> &@core.CapabilityBundle {
  let b : RedisBundle = { name, seed, client, namespace_prefix, }
  b as &@core.CapabilityBundle
}

///|
/// Bridges any `@runtime.HttpClient` (`native_http_client` or `fetch_http_client`) into
/// an Upstash REST `/pipeline` `RedisTransport` for Edge/Serverless deployments.
pub fn upstash_transport(
  url~ : String,
  token~ : String,
  http_client~ : &@runtime.HttpClient,
) -> @redis_client.UpstashHttpTransport {
  @redis_client.UpstashHttpTransport::UpstashHttpTransport(url~, token~, post=(
    endpoint,
    hdrs,
    body_bytes,
  ) => {
    let req_headers = @http.Headers::Headers()
    for pair in hdrs {
      req_headers.set(pair.0, pair.1)
    }
    let req = @http.Request::Request(
      meth=@http.Method::Post,
      url=endpoint,
      headers=req_headers,
      body=@http.Body::Bytes(body_bytes),
    ) catch {
      err =>
        raise @codec.DataError::ConnectionFailed(
          "invalid Upstash request URL: \{Repr(err)}",
        )
    }
    let resp = http_client.send(req) catch {
      err =>
        raise @codec.DataError::ConnectionFailed(
          "Upstash HTTP request failed: \{Repr(err)}",
        )
    }
    let out = resp.body.read_all_bytes() catch {
      err =>
        raise @codec.DataError::ProtocolError(
          "failed reading Upstash HTTP response body: \{err}",
        )
    }
    (resp.status, out)
  })
}
