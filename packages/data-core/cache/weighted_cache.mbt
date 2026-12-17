///|
/// Configuration for `WeightedCache[K, V]`.
/// - `max_weight_bytes`: maximum total estimated byte weight across all cached entries.
/// - `max_entry_bytes`: maximum byte weight of any single cached entry (entries above this bypass caching).
/// - `ttl_ms`: default entry time-to-live in milliseconds (`<= 0L` disables automatic TTL expiration).
#derive(Debug, Eq)
pub(all) struct WeightedCacheConfig {
  max_weight_bytes : Int64
  max_entry_bytes : Int64
  ttl_ms : Int64
}

///|
pub fn WeightedCacheConfig::WeightedCacheConfig(
  max_weight_bytes~ : Int64 = 16L * 1024L * 1024L,
  max_entry_bytes~ : Int64 = 1L * 1024L * 1024L,
  ttl_ms~ : Int64 = 60_000L,
) -> WeightedCacheConfig {
  {
    max_weight_bytes: if max_weight_bytes > 0L {
      max_weight_bytes
    } else {
      0L
    },
    max_entry_bytes: if max_entry_bytes > 0L {
      max_entry_bytes
    } else {
      0L
    },
    ttl_ms,
  }
}

///|
/// Point-in-time metrics snapshot for `WeightedCache[K, V]`.
#derive(Debug, Eq)
pub(all) struct WeightedCacheStats {
  entries : Int32
  weight_bytes : Int64
  max_weight_bytes : Int64
  hits : Int64
  misses : Int64
  evictions : Int64
  expirations : Int64
  rejected_oversized : Int64
  loads : Int64
  coalesced_loads : Int64
  failed_loads : Int64
}

///|
priv struct CacheSlot[K, V] {
  key : K
  mut value : V
  mut weight : Int64
  mut expires_at_ms : Int64?
  mut prev : Int32
  mut next : Int32
}

///|
priv enum CacheFlightState[V] {
  Pending
  Resolved(V)
  Failed(Error)
  LeaderCancelled
}

///|
priv struct CacheFlight[V] {
  cond : @async.Cond
  mut state : CacheFlightState[V]
  mut invalidated : Bool
}

///|
/// Bounded byte-weight LRU cache with TTL expiration and built-in cooperative `SingleFlight`
/// miss coalescing (ADR-025).
///
/// Uses an index-based intrusive doubly-linked list for strict $O(1)$ LRU operations and
/// zero reference cycles on Native RC, JS, and Wasm targets.
pub struct WeightedCache[K, V] {
  priv config : WeightedCacheConfig
  priv weight_of : (V) -> Int64
  priv now_ms : () -> Int64
  priv index : Map[K, Int32]
  priv slots : Array[CacheSlot[K, V]?]
  priv free_slots : Array[Int32]
  priv mut head : Int32
  priv mut tail : Int32
  priv mut total_weight : Int64
  priv inflight : Map[K, CacheFlight[V]]
  priv mut hits : Int64
  priv mut misses : Int64
  priv mut evictions : Int64
  priv mut expirations : Int64
  priv mut rejected_oversized : Int64
  priv mut loads : Int64
  priv mut coalesced_loads : Int64
  priv mut failed_loads : Int64
}

///|
pub fn[K : Eq + Hash, V] WeightedCache::from_config(
  config : WeightedCacheConfig,
  weight_of~ : (V) -> Int64 = _ => 1L,
  now_ms~ : () -> Int64 = () => @async.now(),
) -> WeightedCache[K, V] {
  {
    config,
    weight_of,
    now_ms,
    index: Map([]),
    slots: [],
    free_slots: [],
    head: -1,
    tail: -1,
    total_weight: 0L,
    inflight: Map([]),
    hits: 0L,
    misses: 0L,
    evictions: 0L,
    expirations: 0L,
    rejected_oversized: 0L,
    loads: 0L,
    coalesced_loads: 0L,
    failed_loads: 0L,
  }
}

///|
pub fn[K : Eq + Hash, V] WeightedCache::WeightedCache(
  max_weight_bytes~ : Int64 = 16L * 1024L * 1024L,
  max_entry_bytes~ : Int64 = 1L * 1024L * 1024L,
  ttl_ms~ : Int64 = 60_000L,
  weight_of~ : (V) -> Int64 = _ => 1L,
  now_ms~ : () -> Int64 = () => @async.now(),
) -> WeightedCache[K, V] {
  WeightedCache::from_config(
    WeightedCacheConfig::WeightedCacheConfig(
      max_weight_bytes~,
      max_entry_bytes~,
      ttl_ms~,
    ),
    weight_of~,
    now_ms~,
  )
}

///|
pub fn[K, V] WeightedCache::len(self : WeightedCache[K, V]) -> Int32 {
  self.index.length()
}

///|
pub fn[K, V] WeightedCache::is_empty(self : WeightedCache[K, V]) -> Bool {
  self.index.is_empty()
}

///|
pub fn[K, V] WeightedCache::weight_bytes(self : WeightedCache[K, V]) -> Int64 {
  self.total_weight
}

///|
pub fn[K, V] WeightedCache::in_flight_count(
  self : WeightedCache[K, V],
) -> Int32 {
  self.inflight.length()
}

///|
pub fn[K, V] WeightedCache::stats(
  self : WeightedCache[K, V],
) -> WeightedCacheStats {
  {
    entries: self.index.length(),
    weight_bytes: self.total_weight,
    max_weight_bytes: self.config.max_weight_bytes,
    hits: self.hits,
    misses: self.misses,
    evictions: self.evictions,
    expirations: self.expirations,
    rejected_oversized: self.rejected_oversized,
    loads: self.loads,
    coalesced_loads: self.coalesced_loads,
    failed_loads: self.failed_loads,
  }
}

///|
fn[K, V] WeightedCache::unlink_slot(
  self : WeightedCache[K, V],
  idx : Int32,
  slot : CacheSlot[K, V],
) -> Unit {
  let prev = slot.prev
  let next = slot.next
  if prev >= 0 {
    match self.slots[prev] {
      Some(p) => p.next = next
      None => ()
    }
  } else if self.head == idx {
    self.head = next
  }
  if next >= 0 {
    match self.slots[next] {
      Some(n) => n.prev = prev
      None => ()
    }
  } else if self.tail == idx {
    self.tail = prev
  }
  slot.prev = -1
  slot.next = -1
}

///|
fn[K, V] WeightedCache::link_front(
  self : WeightedCache[K, V],
  idx : Int32,
  slot : CacheSlot[K, V],
) -> Unit {
  slot.prev = -1
  slot.next = self.head
  if self.head >= 0 {
    match self.slots[self.head] {
      Some(h) => h.prev = idx
      None => ()
    }
  } else {
    self.tail = idx
  }
  self.head = idx
}

///|
fn[K, V] WeightedCache::move_to_front(
  self : WeightedCache[K, V],
  idx : Int32,
  slot : CacheSlot[K, V],
) -> Unit {
  if self.head == idx {
    return
  }
  self.unlink_slot(idx, slot)
  self.link_front(idx, slot)
}

///|
fn[K : Eq + Hash, V] WeightedCache::remove_slot(
  self : WeightedCache[K, V],
  idx : Int32,
) -> V? {
  match self.slots[idx] {
    None => None
    Some(slot) => {
      self.unlink_slot(idx, slot)
      self.total_weight = self.total_weight - slot.weight
      if self.total_weight < 0L {
        self.total_weight = 0L
      }
      self.index.remove(slot.key)
      self.slots[idx] = None
      self.free_slots.push(idx)
      Some(slot.value)
    }
  }
}

///|
fn is_expired(expires_at_ms : Int64?, now : Int64) -> Bool {
  match expires_at_ms {
    Some(exp) => now >= exp
    None => false
  }
}

///|
fn[K : Eq + Hash, V] WeightedCache::get_inner(
  self : WeightedCache[K, V],
  key : K,
  record_stats : Bool,
) -> V? {
  match self.index.get(key) {
    None => {
      if record_stats {
        self.misses = self.misses + 1L
      }
      None
    }
    Some(idx) =>
      match self.slots[idx] {
        None => {
          self.index.remove(key)
          if record_stats {
            self.misses = self.misses + 1L
          }
          None
        }
        Some(slot) => {
          let now = (self.now_ms)()
          if is_expired(slot.expires_at_ms, now) {
            ignore(self.remove_slot(idx))
            self.expirations = self.expirations + 1L
            if record_stats {
              self.misses = self.misses + 1L
            }
            None
          } else {
            self.move_to_front(idx, slot)
            if record_stats {
              self.hits = self.hits + 1L
            }
            Some(slot.value)
          }
        }
      }
  }
}

///|
/// Looks up `key`, promoting it to most-recently-used on hit and lazily removing expired entries.
pub fn[K : Eq + Hash, V] WeightedCache::get(
  self : WeightedCache[K, V],
  key : K,
) -> V? {
  self.get_inner(key, true)
}

///|
fn[K : Eq + Hash, V] WeightedCache::evict_to_budget(
  self : WeightedCache[K, V],
  now : Int64,
) -> Unit {
  while self.total_weight > self.config.max_weight_bytes && self.tail >= 0 {
    let victim_idx = self.tail
    let was_expired = match self.slots[victim_idx] {
      Some(slot) => is_expired(slot.expires_at_ms, now)
      None => false
    }
    ignore(self.remove_slot(victim_idx))
    if was_expired {
      self.expirations = self.expirations + 1L
    } else {
      self.evictions = self.evictions + 1L
    }
  }
}

///|
/// Inserts or updates `key` with `value`.
/// Returns `true` if cached; returns `false` (and removes any stale prior value for `key`)
/// if the entry exceeds `max_entry_bytes` / `max_weight_bytes` or has an explicit non-positive `ttl_ms`.
pub fn[K : Eq + Hash, V] WeightedCache::put(
  self : WeightedCache[K, V],
  key : K,
  value : V,
  ttl_ms? : Int64,
) -> Bool {
  let now = (self.now_ms)()
  let expires_at_ms : Int64? = match ttl_ms {
    Some(ms) =>
      if ms <= 0L {
        match self.index.get(key) {
          Some(idx) => ignore(self.remove_slot(idx))
          None => ()
        }
        return false
      } else {
        Some(now + ms)
      }
    None =>
      if self.config.ttl_ms > 0L {
        Some(now + self.config.ttl_ms)
      } else {
        None
      }
  }
  let raw_weight = (self.weight_of)(value)
  let weight = if raw_weight < 0L { 0L } else { raw_weight }
  if self.config.max_weight_bytes <= 0L ||
    self.config.max_entry_bytes <= 0L ||
    weight > self.config.max_entry_bytes ||
    weight > self.config.max_weight_bytes {
    match self.index.get(key) {
      Some(idx) => ignore(self.remove_slot(idx))
      None => ()
    }
    self.rejected_oversized = self.rejected_oversized + 1L
    return false
  }
  match self.index.get(key) {
    Some(idx) =>
      match self.slots[idx] {
        Some(slot) => {
          self.total_weight = self.total_weight - slot.weight + weight
          slot.value = value
          slot.weight = weight
          slot.expires_at_ms = expires_at_ms
          self.move_to_front(idx, slot)
        }
        None => {
          let slot : CacheSlot[K, V] = {
            key,
            value,
            weight,
            expires_at_ms,
            prev: -1,
            next: -1,
          }
          self.slots[idx] = Some(slot)
          self.total_weight = self.total_weight + weight
          self.link_front(idx, slot)
        }
      }
    None => {
      let slot : CacheSlot[K, V] = {
        key,
        value,
        weight,
        expires_at_ms,
        prev: -1,
        next: -1,
      }
      let idx = match self.free_slots.pop() {
        Some(reused) => {
          self.slots[reused] = Some(slot)
          reused
        }
        None => {
          let new_idx = self.slots.length()
          self.slots.push(Some(slot))
          new_idx
        }
      }
      self.index[key] = idx
      self.total_weight = self.total_weight + weight
      self.link_front(idx, slot)
    }
  }
  self.evict_to_budget(now)
  true
}

///|
/// Removes `key` from the cache and marks any in-flight `get_or_load` for `key` as invalidated
/// so stale loads do not repopulate the cache. Returns `true` if an entry was removed.
pub fn[K : Eq + Hash, V] WeightedCache::invalidate(
  self : WeightedCache[K, V],
  key : K,
) -> Bool {
  match self.inflight.get(key) {
    Some(flight) => flight.invalidated = true
    None => ()
  }
  match self.index.get(key) {
    Some(idx) => self.remove_slot(idx) is Some(_)
    None => false
  }
}

///|
/// Removes and returns the live value for `key` (or `None` if missing or expired),
/// marking any in-flight `get_or_load` for `key` as invalidated.
pub fn[K : Eq + Hash, V] WeightedCache::remove(
  self : WeightedCache[K, V],
  key : K,
) -> V? {
  match self.inflight.get(key) {
    Some(flight) => flight.invalidated = true
    None => ()
  }
  match self.index.get(key) {
    None => None
    Some(idx) => {
      let expired = match self.slots[idx] {
        Some(slot) => is_expired(slot.expires_at_ms, (self.now_ms)())
        None => false
      }
      let val = self.remove_slot(idx)
      if expired {
        self.expirations = self.expirations + 1L
        None
      } else {
        val
      }
    }
  }
}

///|
/// Evicts all entries immediately and marks all currently in-flight `get_or_load` calls as
/// invalidated so pre-clear loads cannot repopulate stale values.
pub fn[K, V] WeightedCache::clear(self : WeightedCache[K, V]) -> Unit {
  self.inflight.each((_, flight) => flight.invalidated = true)
  self.index.clear()
  self.slots.clear()
  self.free_slots.clear()
  self.head = -1
  self.tail = -1
  self.total_weight = 0L
}

///|
/// Proactively removes all expired entries, returning the number of removed entries.
pub fn[K : Eq + Hash, V] WeightedCache::sweep_expired(
  self : WeightedCache[K, V],
) -> Int32 {
  let now = (self.now_ms)()
  let mut removed = 0
  let mut cur = self.tail
  while cur >= 0 {
    match self.slots[cur] {
      None => break
      Some(slot) => {
        let prev = slot.prev
        if is_expired(slot.expires_at_ms, now) {
          ignore(self.remove_slot(cur))
          self.expirations = self.expirations + 1L
          removed = removed + 1
        }
        cur = prev
      }
    }
  }
  removed
}

///|
/// Returns the cached value for `key`, or coalesces concurrent misses via built-in `SingleFlight`
/// so `loader` runs at most once per key at a time.
/// - Failed loads are NEVER cached and propagate the error to all waiters.
/// - If the leader coroutine is cancelled mid-flight, waiting followers are woken and one promotes
///   to retry without failing healthy peers.
/// - If `invalidate(key)` or `clear()` runs while `loader` is in-flight, the resolved value is
///   still returned to current callers but is NOT stored back into the cache.
pub async fn[K : Eq + Hash, V] WeightedCache::get_or_load(
  self : WeightedCache[K, V],
  key : K,
  ttl_ms? : Int64,
  loader : async () -> V,
) -> V {
  match self.get(key) {
    Some(v) => return v
    None => ()
  }
  for ;; {
    match self.get_inner(key, false) {
      Some(v) => return v
      None => ()
    }
    match self.inflight.get(key) {
      Some(existing) => {
        self.coalesced_loads = self.coalesced_loads + 1L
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
        let flight : CacheFlight[V] = {
          cond: @async.Cond::Cond(),
          state: Pending,
          invalidated: false,
        }
        self.inflight[key] = flight
        self.loads = self.loads + 1L
        defer {
          if flight.state is Pending {
            flight.state = LeaderCancelled
          }
          match self.inflight.get(key) {
            Some(cur) if physical_equal(cur, flight) =>
              self.inflight.remove(key)
            _ => ()
          }
          flight.cond.broadcast()
        }
        let outcome : Result[V, Error] = Ok(loader()) catch { err => Err(err) }
        match outcome {
          Ok(val) => {
            if !flight.invalidated {
              ignore(self.put(key, val, ttl_ms?))
            }
            flight.state = Resolved(val)
            return val
          }
          Err(err) => {
            self.failed_loads = self.failed_loads + 1L
            flight.state = Failed(err)
            raise err
          }
        }
      }
    }
  }
}
