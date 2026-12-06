///|
/// 异步连接池配置（对齐 ADR-012：连接数与获取超时毫秒使用 Int32，空转与生命周期毫秒使用 Int64）
#derive(Debug, Eq)
pub(all) struct PoolConfig {
  max_connections : Int32
  min_idle : Int32
  acquire_timeout_ms : Int32
  idle_timeout_ms : Int64
  max_lifetime_ms : Int64
}

///|
pub fn PoolConfig::PoolConfig(
  max_connections~ : Int32 = 16,
  min_idle~ : Int32 = 0,
  acquire_timeout_ms~ : Int32 = 5000,
  idle_timeout_ms~ : Int64 = 600000L,
  max_lifetime_ms~ : Int64 = 1800000L,
) -> PoolConfig {
  {
    max_connections: if max_connections <= 0 {
      1
    } else {
      max_connections
    },
    min_idle: if min_idle < 0 {
      0
    } else {
      min_idle
    },
    acquire_timeout_ms: if acquire_timeout_ms <= 0 {
      1
    } else {
      acquire_timeout_ms
    },
    idle_timeout_ms,
    max_lifetime_ms,
  }
}

///|
#derive(Debug, Eq)
pub(all) struct PoolStats {
  total : Int32
  idle : Int32
  in_use : Int32
  closed : Bool
}

///|
priv struct IdleEntry[Conn] {
  conn : Conn
  created_at_ms : Int64
  last_used_at_ms : Int64
}

///|
/// 连接池租约（协程取消或事务 ROLLBACK 失败时调用 mark_tainted 立即驱逐销毁脏连接）
pub struct Lease[Conn] {
  priv conn_val : Conn
  priv created_at_ms : Int64
  priv mut tainted : Bool
  priv mut released : Bool
}

///|
pub fn[Conn] Lease::conn(self : Lease[Conn]) -> Conn {
  self.conn_val
}

///|
pub fn[Conn] Lease::mark_tainted(self : Lease[Conn]) -> Unit {
  self.tainted = true
}

///|
pub fn[Conn] Lease::is_tainted(self : Lease[Conn]) -> Bool {
  self.tainted
}

///|
priv enum SlotResult[Conn] {
  Reused(IdleEntry[Conn])
  CreateNew
  PoolClosed
}

///|
/// 协作式无锁连接池（同步 while + @async.Cond::wait 防边缘信号丢失；defer + protect_from_cancel 保底归还/销毁；
/// 后台维护协程异步补齐 `min_idle` 并清扫过期空闲连接，绝不阻塞业务请求协程）
pub struct Pool[Conn] {
  priv config : PoolConfig
  priv connect : async () -> Conn raise @codec.DataError
  priv health_check : (async (Conn) -> Bool)?
  priv close_conn : async (Conn) -> Unit
  priv idle : Array[IdleEntry[Conn]]
  priv mut total : Int32
  priv mut closed : Bool
  priv cond : @async.Cond
  priv maint_cond : @async.Cond
  priv stop_cond : @async.Cond
  priv mut replenish_pending : Bool
}

///|
pub fn[Conn] Pool::Pool(
  config~ : PoolConfig = PoolConfig::PoolConfig(),
  connect~ : async () -> Conn raise @codec.DataError,
  health_check? : async (Conn) -> Bool,
  close~ : async (Conn) -> Unit,
) -> Pool[Conn] {
  {
    config,
    connect,
    health_check,
    close_conn: close,
    idle: [],
    total: 0,
    closed: false,
    cond: @async.Cond::Cond(),
    maint_cond: @async.Cond::Cond(),
    stop_cond: @async.Cond::Cond(),
    replenish_pending: false,
  }
}

///|
pub fn[Conn] Pool::stats(self : Pool[Conn]) -> PoolStats {
  let idle_count = self.idle.length()
  let in_use = if self.total >= idle_count {
    self.total - idle_count
  } else {
    0
  }
  { total: self.total, idle: idle_count, in_use, closed: self.closed, }
}

///|
fn[Conn] Pool::is_entry_expired(
  self : Pool[Conn],
  entry : IdleEntry[Conn],
  now_ms : Int64,
) -> Bool {
  if self.config.max_lifetime_ms > 0L &&
    now_ms - entry.created_at_ms >= self.config.max_lifetime_ms {
    return true
  }
  if self.config.idle_timeout_ms > 0L &&
    now_ms - entry.last_used_at_ms >= self.config.idle_timeout_ms {
    return true
  }
  false
}

///|
async fn[Conn] Pool::discard_conn(
  self : Pool[Conn],
  conn : Conn,
) -> Unit noraise {
  @async.protect_from_cancel(() => {
    (self.close_conn)(conn) catch {
      _ => ()
    }
    self.total = self.total - 1
    self.cond.signal()
  }) catch {
    _ => ()
  }
}

///|
async fn[Conn] Pool::release_lease(
  self : Pool[Conn],
  lease : Lease[Conn],
  tainted~ : Bool,
) -> Bool noraise {
  let now_ms = @async.now()
  let expired = self.config.max_lifetime_ms > 0L &&
    now_ms - lease.created_at_ms >= self.config.max_lifetime_ms
  if tainted || self.closed || expired {
    (self.close_conn)(lease.conn_val) catch {
      _ => ()
    }
    self.total = self.total - 1
    self.cond.signal()
    true
  } else {
    self.idle.push({
      conn: lease.conn_val,
      created_at_ms: lease.created_at_ms,
      last_used_at_ms: now_ms,
    })
    self.cond.signal()
    false
  }
}

///|
fn[Conn] Pool::remaining_ms(
  self : Pool[Conn],
  deadline_ms : Int64,
) -> Int32 raise @codec.DataError {
  let rem = deadline_ms - @async.now()
  if rem <= 0L {
    raise @codec.DataError::PoolExhausted(
      timeout_ms=self.config.acquire_timeout_ms,
    )
  }
  if rem > 2147483647L {
    2147483647
  } else {
    rem.to_int()
  }
}

///|
/// 预热并补足空闲连接至 `config.min_idle`（单次按需补齐，失败静默中止不影响主路径）
pub async fn[Conn] Pool::warm_up(self : Pool[Conn]) -> Unit {
  let target = if self.config.min_idle > self.config.max_connections {
    self.config.max_connections
  } else {
    self.config.min_idle
  }
  while !self.closed &&
        self.idle.length() < target &&
        self.total < self.config.max_connections {
    self.total = self.total + 1
    let mut ok = false
    defer (if !ok {
      self.total = self.total - 1
      self.cond.signal()
    })
    let conn_opt : Conn? = @async.with_timeout_opt(
      self.config.acquire_timeout_ms,
      () => (self.connect)(),
    ) catch {
      _ => None
    }
    match conn_opt {
      Some(conn) => {
        ok = true
        if self.closed {
          @async.protect_from_cancel(() => {
            (self.close_conn)(conn) catch {
              _ => ()
            }
            self.total = self.total - 1
            self.cond.signal()
          }) catch {
            _ => ()
          }
          break
        }
        let now_ms = @async.now()
        self.idle.push({ conn, created_at_ms: now_ms, last_used_at_ms: now_ms, })
        self.cond.signal()
      }
      None => break
    }
  }
}

///|
/// 清扫空闲栈中已超过 `idle_timeout_ms` 或 `max_lifetime_ms` 的陈旧连接（覆盖 LIFO 栈底），返回已驱逐数量
pub async fn[Conn] Pool::sweep_expired(self : Pool[Conn]) -> Int32 noraise {
  if self.closed || self.idle.is_empty() {
    return 0
  }
  let now_ms = @async.now()
  let expired_conns : Array[Conn] = []
  let kept : Array[IdleEntry[Conn]] = Array(capacity=self.idle.length())
  for entry in self.idle {
    if self.is_entry_expired(entry, now_ms) {
      expired_conns.push(entry.conn)
    } else {
      kept.push(entry)
    }
  }
  if expired_conns.is_empty() {
    return 0
  }
  self.idle.clear()
  for entry in kept {
    self.idle.push(entry)
  }
  // Protect the entire teardown loop under a single `protect_from_cancel` so sticky
  // cancellation cannot unwind mid-loop and permanently leak remaining connections / `total` slots.
  @async.protect_from_cancel(() => {
    for conn in expired_conns {
      (self.close_conn)(conn) catch {
        _ => ()
      }
      self.total = self.total - 1
      self.cond.signal()
    }
  }) catch {
    _ => ()
  }
  expired_conns.length()
}

///|
async fn[Conn] Pool::replenish_one(self : Pool[Conn]) -> Bool noraise {
  if self.closed || self.config.min_idle <= 0 {
    return false
  }
  let target = if self.config.min_idle > self.config.max_connections {
    self.config.max_connections
  } else {
    self.config.min_idle
  }
  if self.idle.length() >= target || self.total >= self.config.max_connections {
    return false
  }
  let budget_ms = if self.config.acquire_timeout_ms > 1000 {
    1000
  } else {
    self.config.acquire_timeout_ms
  }
  self.total = self.total + 1
  let mut created = false
  defer (if !created {
    self.total = self.total - 1
    self.cond.signal()
  })
  let conn_opt = @async.with_timeout_opt(budget_ms, () => (self.connect)()) catch {
    _ => None
  }
  match conn_opt {
    Some(conn) =>
      if self.closed {
        @async.protect_from_cancel(() => {
          (self.close_conn)(conn) catch {
            _ => ()
          }
        }) catch {
          _ => ()
        }
        false
      } else {
        let now = @async.now()
        self.idle.push({ conn, created_at_ms: now, last_used_at_ms: now, })
        created = true
        self.cond.signal()
        true
      }
    None => false
  }
}

///|
/// 后台维护循环：异步响应 `release` 触发的 `min_idle` 补齐信号，并周期性清扫 LIFO 栈底过期空闲连接。
/// 彻底脱离业务请求协程，避免慢速 TCP/TLS/SCRAM 握手阻塞 HTTP 响应返回。
pub async fn[Conn] Pool::run_background(
  self : Pool[Conn],
  sweep_interval_ms~ : Int32 = 30000,
) -> Unit {
  let interval = if sweep_interval_ms <= 0 { 30000 } else { sweep_interval_ms }
  let fail_backoff_ms = if interval < 200 { interval } else { 200 }
  while !self.closed {
    ignore(self.sweep_expired())
    let mut replenish_failed = false
    if !self.closed && self.config.min_idle > 0 {
      let target = if self.config.min_idle > self.config.max_connections {
        self.config.max_connections
      } else {
        self.config.min_idle
      }
      self.replenish_pending = false
      while !self.closed &&
            self.idle.length() < target &&
            self.total < self.config.max_connections {
        if !self.replenish_one() {
          replenish_failed = true
          break
        }
      }
    } else {
      self.replenish_pending = false
    }
    if self.closed {
      break
    }
    if replenish_failed {
      // Clear any pending flag set during failed connect and wait on `stop_cond`
      // with bounded backoff so a down backend never causes a zero-backoff retry loop.
      self.replenish_pending = false
      ignore(
        @async.with_timeout_opt(fail_backoff_ms, () => {
          while !self.closed {
            self.stop_cond.wait()
          }
        }),
      ) catch {
        _ => ()
      }
      continue
    }
    ignore(
      @async.with_timeout_opt(interval, () => {
        while !self.closed && !self.replenish_pending {
          self.maint_cond.wait()
        }
      }),
    ) catch {
      _ => ()
    }
  }
}

///|
/// 在 `group` 中挂载后台连接池维护任务（随 `Pool::close` 或任务组取消自动退出）
pub fn[Conn] Pool::start_background(
  self : Pool[Conn],
  group : @async.TaskGroup,
  sweep_interval_ms~ : Int32 = 30000,
) -> Unit {
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    self.run_background(sweep_interval_ms~)
  })
}

///|
async fn[Conn] Pool::acquire_slot(
  self : Pool[Conn],
  timeout_ms : Int32,
) -> SlotResult[Conn] raise @codec.DataError {
  let waited = @async.with_timeout_opt(timeout_ms, () => {
    // 严格遵守同步 while 谓词 + Cond::wait 铁律：条件检查与 wait 之间绝不夹杂其他 async 调用
    while !self.closed &&
          self.idle.is_empty() &&
          self.total >= self.config.max_connections {
      self.cond.wait()
    }
    if self.closed {
      SlotResult::PoolClosed
    } else {
      match self.idle.pop() {
        Some(entry) => SlotResult::Reused(entry)
        None => {
          self.total = self.total + 1
          SlotResult::CreateNew
        }
      }
    }
  }) catch {
    err => raise @codec.DataError::ConnectionFailed("\{err}")
  }
  match waited {
    Some(res) => res
    None =>
      raise @codec.DataError::PoolExhausted(
        timeout_ms=self.config.acquire_timeout_ms,
      )
  }
}

///|
/// 从连接池租借一条健康连接（调用方必须通过 `Pool::release` 归还，或在异常/取消路径经 `defer` 保底释放）
pub async fn[Conn] Pool::acquire(
  self : Pool[Conn],
) -> Lease[Conn] raise @codec.DataError {
  let deadline_ms = @async.now() + self.config.acquire_timeout_ms.to_int64()
  while true {
    let rem = self.remaining_ms(deadline_ms)
    match self.acquire_slot(rem) {
      PoolClosed =>
        raise @codec.DataError::ConnectionFailed("connection pool is closed")
      Reused(entry) => {
        let mut handed_out = false
        defer (if !handed_out {
          @async.protect_from_cancel(() => self.discard_conn(entry.conn)) catch {
            _ => ()
          }
        })
        let now_ms = @async.now()
        if self.is_entry_expired(entry, now_ms) {
          handed_out = true
          self.discard_conn(entry.conn)
          continue
        }
        let healthy = match self.health_check {
          Some(check) => {
            let rem_before_hc = deadline_ms - @async.now()
            if rem_before_hc <= 0L {
              // Caller's acquire budget expired BEFORE touching `entry.conn`:
              // return the healthy connection back to `self.idle` instead of destroying it!
              handed_out = true
              if !self.closed {
                self.idle.push(entry)
                self.cond.signal()
              } else {
                self.discard_conn(entry.conn)
              }
              raise @codec.DataError::PoolExhausted(
                timeout_ms=self.config.acquire_timeout_ms,
              )
            }
            let hc_rem = if rem_before_hc > 2147483647L {
              2147483647
            } else {
              rem_before_hc.to_int()
            }
            let hc_res = @async.with_timeout_opt(hc_rem, () => check(entry.conn)) catch {
              _ => Some(false)
            }
            hc_res.unwrap_or(false)
          }
          None => true
        }
        if !healthy || self.closed {
          handed_out = true
          self.discard_conn(entry.conn)
          if self.closed {
            raise @codec.DataError::ConnectionFailed(
              "connection pool is closed",
            )
          }
          continue
        }
        handed_out = true
        return {
          conn_val: entry.conn,
          created_at_ms: entry.created_at_ms,
          tainted: false,
          released: false,
        }
      }
      CreateNew => {
        let mut created = false
        defer (if !created {
          self.total = self.total - 1
          self.cond.signal()
        })
        let conn_rem = self.remaining_ms(deadline_ms)
        let conn_res : Result[Conn?, @codec.DataError] = Ok(
          @async.with_timeout_opt(conn_rem, () => (self.connect)()),
        ) catch {
          err =>
            match err {
              @codec.DataError::ConnectionFailed(m) =>
                Err(@codec.DataError::ConnectionFailed(m))
              @codec.DataError::Timeout(op~, elapsed_ms~) =>
                Err(@codec.DataError::Timeout(op~, elapsed_ms~))
              @codec.DataError::PoolExhausted(timeout_ms~) =>
                Err(@codec.DataError::PoolExhausted(timeout_ms~))
              @codec.DataError::AuthFailed(m) =>
                Err(@codec.DataError::AuthFailed(m))
              @codec.DataError::ProtocolError(m) =>
                Err(@codec.DataError::ProtocolError(m))
              @codec.DataError::BackendError(code~, message~) =>
                Err(@codec.DataError::BackendError(code~, message~))
              other => Err(@codec.DataError::ConnectionFailed("\{other}"))
            }
        }
        match conn_res {
          Ok(Some(conn)) => {
            if self.closed {
              created = true
              self.discard_conn(conn)
              raise @codec.DataError::ConnectionFailed(
                "connection pool is closed",
              )
            }
            created = true
            return {
              conn_val: conn,
              created_at_ms: @async.now(),
              tainted: false,
              released: false,
            }
          }
          Ok(None) =>
            raise @codec.DataError::PoolExhausted(
              timeout_ms=self.config.acquire_timeout_ms,
            )
          Err(e) => raise e
        }
      }
    }
  }
  raise @codec.DataError::ConnectionFailed("unreachable pool acquire exit")
}

///|
/// 幂等归还 `Pool::acquire` 借出的租约；若已调用 `mark_tainted` 或协程处于取消态，经 `protect_from_cancel` 销毁脏连接
pub async fn[Conn] Pool::release(
  self : Pool[Conn],
  lease : Lease[Conn],
  skip_replenish~ : Bool = false,
) -> Unit noraise {
  if lease.released {
    return
  }
  lease.released = true
  let was_cancelled = @async.is_being_cancelled()
  let should_taint = lease.tainted || was_cancelled
  @async.protect_from_cancel(() => {
    let evicted = self.release_lease(lease, tainted=should_taint)
    if evicted &&
      !was_cancelled &&
      !skip_replenish &&
      !self.closed &&
      self.config.min_idle > 0 {
      // Never block business request coroutines waiting on network connect();
      // signal the detached background maintenance loop to replenish asynchronously.
      self.replenish_pending = true
      self.maint_cond.signal()
    }
  }) catch {
    _ => ()
  }
}

///|
/// 从池中获取租约执行任务；若主动 mark_tainted 或协程被取消，经 protect_from_cancel 销毁脏连接
pub async fn[Conn, R] Pool::with_conn(
  self : Pool[Conn],
  task : async (Lease[Conn]) -> R,
) -> R {
  let lease = self.acquire()
  defer {
    let was_cancelled = @async.is_being_cancelled()
    if was_cancelled {
      lease.mark_tainted()
    }
    @async.protect_from_cancel(() => {
      self.release(lease, skip_replenish=was_cancelled)
    })
  }
  task(lease)
}

///|
/// 关闭连接池：标记关闭、释放全部空闲连接并唤醒所有等待协程
pub async fn[Conn] Pool::close(self : Pool[Conn]) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  self.cond.broadcast()
  self.maint_cond.broadcast()
  self.stop_cond.broadcast()
  let to_close = self.idle.copy()
  self.idle.clear()
  @async.protect_from_cancel(() => {
    for entry in to_close {
      (self.close_conn)(entry.conn) catch {
        _ => ()
      }
      self.total = self.total - 1
    }
  }) catch {
    _ => ()
  }
  self.cond.broadcast()
}
