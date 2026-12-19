///|
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror RuntimeError {
  Unavailable(String)
  IoFailure(String)
  Timeout(String)
}

///|
let next_key_id : Ref[Int64] = { val: 1L, }

///|
/// Opaque type-erased container for heterogeneous `ContextStore` entries.
/// Always holds a boxed `ValueBox[T]` whose concrete `T` is uniquely tied to
/// the monotonic `Int64` identity of the `ContextKey[T]` that wrote it.
priv type ErasedVal

///|
priv struct ValueBox[T] {
  value : T
}

///|
fn[T] erase_value(x : ValueBox[T]) -> ErasedVal = "%identity"

///|
fn[T] unerase_value(x : ErasedVal) -> ValueBox[T] = "%identity"

///|
/// 零反射、无锁并发安全强类型上下文键（支持在定义 Key 时绑定 ctx.require 缺失状态码，如鉴权 401、租户头 400）
pub struct ContextKey[T] {
  priv id : Int64
  priv name : String
  priv missing_status : Int32
  priv missing_detail : String?
  priv phantom : T?
}

///|
pub fn[T] ContextKey::ContextKey(
  name : String,
  missing_status~ : Int32 = 401,
  missing_detail? : String,
) -> ContextKey[T] {
  let id = next_key_id.val
  next_key_id.val = id + 1L
  { id, name, missing_status, missing_detail, phantom: None, }
}

///|
pub fn[T] ContextKey::new(
  name : String,
  missing_status~ : Int32 = 401,
  missing_detail? : String,
) -> ContextKey[T] {
  ContextKey::ContextKey(name, missing_status~, missing_detail?)
}

///|
pub fn[T] ContextKey::name(self : ContextKey[T]) -> String {
  self.name
}

///|
pub fn[T] ContextKey::missing_status(self : ContextKey[T]) -> Int32 {
  self.missing_status
}

///|
pub fn[T] ContextKey::missing_detail(self : ContextKey[T]) -> String? {
  self.missing_detail
}

///|
/// Returns true if two `ContextKey` values refer to the exact same key identity.
pub fn[T, U] ContextKey::same_key(
  self : ContextKey[T],
  other : ContextKey[U],
) -> Bool {
  self.id == other.id
}

///|
priv struct ErasedEntry {
  key_name : String
  value : ErasedVal
}

///|
/// 内部类型擦除存储容器（供 Env、Context 与 App providers 复用，零闭包分配且无共享可变槽，并发安全）
pub struct ContextStore {
  priv entries : Map[Int64, ErasedEntry]
}

///|
pub fn ContextStore::ContextStore() -> ContextStore {
  { entries: Map([]), }
}

///|
pub fn[T] ContextStore::set(
  self : ContextStore,
  key : ContextKey[T],
  value : T,
) -> Unit {
  self.entries[key.id] = { key_name: key.name, value: erase_value({ value, }), }
}

///|
pub fn[T] ContextStore::get(self : ContextStore, key : ContextKey[T]) -> T? {
  match self.entries.get(key.id) {
    None => key.phantom
    Some(entry) => Some((unerase_value(entry.value) : ValueBox[T]).value)
  }
}

///|
pub fn[T] ContextStore::contains(
  self : ContextStore,
  key : ContextKey[T],
) -> Bool {
  self.entries.contains(key.id)
}

///|
pub fn ContextStore::clone(self : ContextStore) -> ContextStore {
  let copied : Map[Int64, ErasedEntry] = Map([])
  self.entries.each((k, v) => copied[k] = v)
  { entries: copied, }
}

///|
/// 合并另一个容器；若检测到重复键且 allow_override=false，返回冲突键名
pub fn ContextStore::merge_from(
  self : ContextStore,
  other : ContextStore,
  allow_override~ : Bool = false,
) -> String? {
  let mut conflict : String? = None
  other.entries.each((k, v) => {
    if conflict is None {
      if !allow_override && self.entries.contains(k) {
        conflict = Some(v.key_name)
      } else {
        self.entries[k] = v
      }
    }
  })
  conflict
}

///|
/// 组装期环境变量与宿主绑定构建器（构建完成后生成运行期纯只读 Env，根除 Native 多协程跨请求状态污染）
pub struct EnvBuilder {
  priv vars : Map[String, String]
  priv bindings : ContextStore
}

///|
pub fn EnvBuilder::EnvBuilder(
  vars~ : Map[String, String] = Map([]),
) -> EnvBuilder {
  let copied : Map[String, String] = Map([])
  vars.each((k, v) => copied[k] = v)
  { vars: copied, bindings: ContextStore::ContextStore(), }
}

///|
pub fn EnvBuilder::set_var(
  self : EnvBuilder,
  key : StringView,
  value : StringView,
) -> EnvBuilder {
  self.vars[key.to_owned()] = value.to_owned()
  self
}

///|
pub fn[T] EnvBuilder::bind(
  self : EnvBuilder,
  key : ContextKey[T],
  value : T,
) -> EnvBuilder {
  self.bindings.set(key, value)
  self
}

///|
pub fn EnvBuilder::build(self : EnvBuilder) -> Env {
  let copied : Map[String, String] = Map([])
  self.vars.each((k, v) => copied[k] = v)
  { vars: copied, bindings: Base(self.bindings.clone()), }
}

///|
/// Immutable linked overlay for per-request `Env::with_binding` derivations without cloning the base Map.
priv enum BindingOverlay {
  Base(ContextStore)
  Layer(id~ : Int64, entry~ : ErasedEntry, parent~ : BindingOverlay)
}

///|
/// 运行期纯只读环境变量与宿主绑定容器（Native 启动构建一次零拷贝共享，JS Workers 按请求零开销包装宿主 env）
pub struct Env {
  priv vars : Map[String, String]
  priv bindings : BindingOverlay
}

///|
pub fn Env::Env(vars~ : Map[String, String] = Map([])) -> Env {
  let copied : Map[String, String] = Map([])
  vars.each((k, v) => copied[k] = v)
  { vars: copied, bindings: Base(ContextStore::ContextStore()), }
}

///|
pub fn Env::get_var(self : Env, key : StringView) -> String? {
  self.vars.get(key.to_owned())
}

///|
pub fn Env::require_var(
  self : Env,
  key : StringView,
) -> String raise RuntimeError {
  let k = key.to_owned()
  match self.vars.get(k) {
    Some(v) => v
    None =>
      raise RuntimeError::Unavailable("missing environment variable: \{k}")
  }
}

///|
pub fn[T] Env::get_binding(self : Env, key : ContextKey[T]) -> T? {
  let mut cur = self.bindings
  for ;; {
    match cur {
      Layer(id~, entry~, parent~) =>
        if id == key.id {
          return Some((unerase_value(entry.value) : ValueBox[T]).value)
        } else {
          cur = parent
        }
      Base(store) => return store.get(key)
    }
  }
}

///|
/// 纯函数式派生包含新绑定的只读 Env（O(1) 不可变叠加层，绝不克隆基础 Map 或修改原 Env 实例）
pub fn[T] Env::with_binding(self : Env, key : ContextKey[T], value : T) -> Env {
  let entry : ErasedEntry = {
    key_name: key.name,
    value: erase_value({ value, }),
  }
  { vars: self.vars, bindings: Layer(id=key.id, entry~, parent=self.bindings), }
}

///|
/// 请求级异步任务托管上下文（Native 走任务组收尾，JS Workers 透传 ctx.waitUntil）
pub struct ExecutionContext {
  priv schedule_fn : ((async () -> Unit) -> Unit)?
  priv pending : Array[async () -> Unit]
}

///|
pub fn ExecutionContext::ExecutionContext(
  schedule_fn? : (async () -> Unit) -> Unit,
) -> ExecutionContext {
  { schedule_fn, pending: [], }
}

///|
pub fn ExecutionContext::has_scheduler(self : ExecutionContext) -> Bool {
  self.schedule_fn is Some(_)
}

///|
pub fn ExecutionContext::wait_until(
  self : ExecutionContext,
  task : async () -> Unit,
) -> Unit {
  match self.schedule_fn {
    Some(scheduler) => scheduler(task)
    None => self.pending.push(task)
  }
}

///|
pub async fn ExecutionContext::drain_background(
  self : ExecutionContext,
) -> Unit {
  while !self.pending.is_empty() {
    let batch = self.pending.copy()
    self.pending.clear()
    @async.with_task_group(group => {
      for task in batch {
        group.spawn_bg(allow_failure=true, () => task())
      }
    })
  }
}

///|
/// 可移植键值存储抽象
pub(open) trait KvStore {
  async fn get(Self, key : StringView) -> String? raise RuntimeError
  async fn put(Self, key : StringView, value : StringView, ttl_sec? : Int32) -> Unit raise RuntimeError
  async fn delete(Self, key : StringView) -> Unit raise RuntimeError
  /// Atomic compare-and-insert (`SET NX`). Returns `true` if inserted, `false` if key already exists.
  async fn put_if_absent(
    Self,
    key : StringView,
    value : StringView,
    ttl_sec? : Int32,
  ) -> Bool raise RuntimeError = _
  /// Atomic compare-and-delete (`GET == expected -> DEL`). Returns `true` iff the key existed with
  /// `expected` value and was removed by this call (prevents lock-release fencing races).
  async fn delete_if_equals(Self, key : StringView, expected : StringView) -> Bool raise RuntimeError = _
  /// Atomic compare-and-swap (`GET == expected -> SET new_value [EX ttl_sec]`).
  /// Returns `true` iff the key existed (not expired) with value `expected` and was updated.
  /// If `ttl_sec` is `Some(sec)` with `sec <= 0`, the key is deleted and `true` is returned.
  async fn compare_and_swap(
    Self,
    key : StringView,
    expected : StringView,
    new_value : StringView,
    ttl_sec? : Int32,
  ) -> Bool raise RuntimeError = _
  /// Atomic conditional TTL update (`GET == expected -> EXPIRE ttl_sec`).
  /// Returns `true` iff the key existed (not expired) with value `expected` and its TTL was updated.
  /// If `ttl_sec <= 0`, the key is deleted and `true` is returned.
  async fn expire_if_equals(
    Self,
    key : StringView,
    expected : StringView,
    ttl_sec : Int32,
  ) -> Bool raise RuntimeError = _
  /// Returns `true` iff this `KvStore` implements `put_if_absent`, `delete_if_equals`,
  /// `compare_and_swap`, and `expire_if_equals` with genuine atomic CAS semantics.
  /// Defaults to `false` so external/non-atomic backends cannot silently run unsafe distributed locks.
  fn supports_atomic_cas(Self) -> Bool = _
}

///|
impl KvStore with fn supports_atomic_cas(_self) -> Bool {
  false
}

///|
impl KvStore with fn put_if_absent(self, key, value, ttl_sec?) -> Bool raise RuntimeError {
  match self.get(key) {
    Some(_) => false
    None => {
      self.put(key, value, ttl_sec?)
      true
    }
  }
}

///|
impl KvStore with fn delete_if_equals(self, key, expected) -> Bool raise RuntimeError {
  match self.get(key) {
    Some(cur) if cur == expected.to_owned() => {
      self.delete(key)
      true
    }
    _ => false
  }
}

///|
impl KvStore with fn compare_and_swap(self, key, expected, new_value, ttl_sec?) -> Bool raise RuntimeError {
  match self.get(key) {
    Some(cur) if cur == expected.to_owned() => {
      self.put(key, new_value, ttl_sec?)
      true
    }
    _ => false
  }
}

///|
impl KvStore with fn expire_if_equals(self, key, expected, ttl_sec) -> Bool raise RuntimeError {
  self.compare_and_swap(key, expected, expected, ttl_sec~)
}

///|
/// Decision returned by an outbound `HttpClient` per-hop redirect callback (`HttpSendOptions.on_redirect`).
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum RedirectDecision {
  /// Follow the redirect to the target URL.
  Follow
  /// Stop following redirects and return the 3xx response as-is.
  Stop
  /// Abort the request immediately with `RuntimeError::IoFailure(reason)`.
  Reject(String)
}

///|
/// Per-request outbound HTTP options controlling redirects, response streaming,
/// timeouts, payload bounds, and content decompression.
pub(all) struct HttpSendOptions {
  follow_redirects : Bool
  stream_response : Bool
  total_timeout_ms : Int32?
  idle_read_timeout_ms : Int32?
  max_response_bytes : Int64?
  decompress : Bool
  /// Optional per-hop redirect interceptor `(hop_1_based, current_url, target_url) -> RedirectDecision`.
  /// Invoked whenever `follow_redirects == true` and an HTTP 3xx `Location` redirect is received.
  on_redirect : ((Int32, String, String) -> RedirectDecision)?
}

///|
pub fn HttpSendOptions::HttpSendOptions(
  follow_redirects~ : Bool = true,
  stream_response~ : Bool = false,
  total_timeout_ms? : Int32,
  idle_read_timeout_ms? : Int32,
  max_response_bytes? : Int64,
  decompress~ : Bool = true,
  on_redirect? : (Int32, String, String) -> RedirectDecision,
) -> HttpSendOptions {
  {
    follow_redirects,
    stream_response,
    total_timeout_ms,
    idle_read_timeout_ms,
    max_response_bytes,
    decompress,
    on_redirect,
  }
}

///|
/// 可移植出站 HTTP 客户端抽象
pub(open) trait HttpClient {
  async fn send(Self, req : @http.Request) -> @http.Response raise RuntimeError
  async fn send_no_redirect(Self, req : @http.Request) -> @http.Response raise RuntimeError = _
  async fn send_with_options(
    Self,
    req : @http.Request,
    options : HttpSendOptions,
  ) -> @http.Response raise RuntimeError = _
}

///|
impl HttpClient with fn send_no_redirect(self : Self, req : @http.Request) -> @http.Response raise RuntimeError {
  self.send(req)
}

///|
impl HttpClient with fn send_with_options(
  self : Self,
  req : @http.Request,
  options : HttpSendOptions,
) -> @http.Response raise RuntimeError {
  if options.follow_redirects {
    self.send(req)
  } else {
    self.send_no_redirect(req)
  }
}

///|
/// 可移植单调/墙钟微秒与毫秒时钟抽象（真实时间戳保留 Int64）
pub(open) trait Clock {
  fn now_micros(Self) -> Int64
  fn now_ms(Self) -> Int64 = _
}

///|
impl Clock with fn now_ms(self : Self) -> Int64 {
  self.now_micros() / 1000L
}

///|
/// 统一拓扑启停生命周期契约（Native 收到 SIGTERM 按依赖逆序优雅释放；Workers 模式可被 Tree-shake）
pub(open) trait Lifecycle {
  fn lifecycle_name(Self) -> String
  /// Optional names of other `Lifecycle` components that must start before (and stop after) this one.
  /// Defaults to `[]` (preserves registration order).
  fn depends_on(Self) -> Array[String] = _
  async fn on_start(Self) -> Unit
  async fn on_stop(Self) -> Unit
  async fn run_background(Self) -> Unit = _
}

///|
impl Lifecycle with fn depends_on(_self) -> Array[String] {
  []
}

///|
impl Lifecycle with fn run_background(_self) -> Unit {
  ()
}

///|
/// 标准就绪探针契约（供 CapabilityBundle 注册与 ciallo-actuator /readyz 并行聚合）
#derive(Debug, Eq, ToJson)
pub(all) struct HealthStatus {
  name : String
  ok : Bool
  detail : String?
  elapsed_micros : Int64
}

///|
pub extend HealthStatus with ToJson::{to_json}

///|
pub(open) trait HealthCheck {
  fn check_name(Self) -> String
  async fn check(Self) -> HealthStatus
}

///|
/// W3C Trace Context (traceparent / tracestate) 全链路贯通上下文
#derive(Debug, Eq)
pub(all) struct TraceContext {
  trace_id : String
  span_id : String
  parent_span_id : String?
  sampled : Bool
  tracestate : String?
}

///|
fn is_lower_hex(s : StringView) -> Bool {
  for ch in s {
    let c = ch.to_int()
    if !((c >= 48 && c <= 57) || (c >= 97 && c <= 102)) {
      return false
    }
  }
  true
}

///|
fn is_all_zero(s : StringView) -> Bool {
  for ch in s {
    if ch != '0' {
      return false
    }
  }
  true
}

///|
fn hex_nibble(n : Int32) -> Char {
  match n & 0xF {
    0 => '0'
    1 => '1'
    2 => '2'
    3 => '3'
    4 => '4'
    5 => '5'
    6 => '6'
    7 => '7'
    8 => '8'
    9 => '9'
    10 => 'a'
    11 => 'b'
    12 => 'c'
    13 => 'd'
    14 => 'e'
    _ => 'f'
  }
}

///|
fn u64_to_hex16(v : UInt64) -> String {
  let sb = StringBuilder()
  let mut i = 15
  while i >= 0 {
    let shift = i * 4
    let nib = ((v >> shift) & 0xFUL).to_int()
    sb.write_char(hex_nibble(nib))
    i = i - 1
  }
  sb.to_string()
}

///|
let trace_seq : Ref[UInt64] = { val: 1UL, }

///|
fn next_id_u64(clock : &Clock) -> UInt64 {
  let seq = trace_seq.val
  trace_seq.val = seq + 1UL
  let t = clock.now_micros().reinterpret_as_uint64()
  // SplitMix64 mixing for non-zero well-distributed 64-bit IDs
  let mut x = (t ^ (seq * 0x9e3779b97f4a7c15UL)) + 0x9e3779b97f4a7c15UL
  x = (x ^ (x >> 30)) * 0xbf58476d1ce4e5b9UL
  x = (x ^ (x >> 27)) * 0x94d049bb133111ebUL
  x = x ^ (x >> 31)
  if x == 0UL {
    1UL
  } else {
    x
  }
}

///|
fn hex_byte_val(ch : Char) -> Int32 {
  let c = ch.to_int()
  if c >= 48 && c <= 57 {
    c - 48
  } else {
    c - 87
  }
}

///|
pub fn parse_traceparent(header : StringView) -> TraceContext? {
  let s = header.trim().to_owned()
  if s.length() != 55 {
    return None
  }
  if s.code_unit_at(2) != '-' ||
    s.code_unit_at(35) != '-' ||
    s.code_unit_at(52) != '-' {
    return None
  }
  let version = s[:2]
  let trace_id = s[3:35]
  let span_id = s[36:52]
  let flags = s[53:55]
  if !is_lower_hex(version) ||
    !is_lower_hex(trace_id) ||
    !is_lower_hex(span_id) ||
    !is_lower_hex(flags) {
    return None
  }
  if version.to_owned() == "ff" {
    return None
  }
  if is_all_zero(trace_id) || is_all_zero(span_id) {
    return None
  }
  let flag_val = (hex_byte_val(flags.code_unit_at(0).unsafe_to_char()) << 4) |
    hex_byte_val(flags.code_unit_at(1).unsafe_to_char())
  let sampled = (flag_val & 1) == 1
  Some({
    trace_id: trace_id.to_owned(),
    span_id: span_id.to_owned(),
    parent_span_id: None,
    sampled,
    tracestate: None,
  })
}

///|
pub fn TraceContext::to_traceparent(self : TraceContext) -> String {
  let flags = if self.sampled { "01" } else { "00" }
  "00-\{self.trace_id}-\{self.span_id}-\{flags}"
}

///|
pub fn TraceContext::new_root(clock : &Clock) -> TraceContext {
  let hi = u64_to_hex16(next_id_u64(clock))
  let lo = u64_to_hex16(next_id_u64(clock))
  let span = u64_to_hex16(next_id_u64(clock))
  {
    trace_id: "\{hi}\{lo}",
    span_id: span,
    parent_span_id: None,
    sampled: true,
    tracestate: None,
  }
}

///|
pub fn TraceContext::child_span(
  self : TraceContext,
  clock : &Clock,
) -> TraceContext {
  {
    trace_id: self.trace_id,
    span_id: u64_to_hex16(next_id_u64(clock)),
    parent_span_id: Some(self.span_id),
    sampled: self.sampled,
    tracestate: self.tracestate,
  }
}

///|
/// 跨平台墙钟时钟（Native / JS 使用 `@async.now()`；Wasm 零私有宿主导入，默认采用单调递增安全回退时钟并在 WASI 宿主中通过 `set_wasm_clock_provider` / `install_wasi_wall_clock()` 接入 `wasi:clocks/wall-clock@0.2.0`）
pub struct SystemClock {}

///|
pub fn SystemClock::SystemClock() -> SystemClock {
  SystemClock::{ }
}

///|
pub impl Clock for SystemClock with fn now_micros(_self) -> Int64 {
  system_clock_now_micros()
}

///|
pub impl Clock for SystemClock with fn now_ms(_self) -> Int64 {
  system_clock_now_ms()
}

///|
pub struct MemoryKv {
  priv data : Map[String, (String, Int64?, Int64)]
  priv clock : &Clock
  priv max_entries : Int32
  priv lru_order : Array[(String, Int64)]
  priv mut lru_head : Int32
  priv mut lru_seq : Int64
}

///|
pub fn MemoryKv::MemoryKv(
  clock~ : &Clock = SystemClock::SystemClock(),
  max_entries~ : Int32 = 10_000,
) -> MemoryKv {
  {
    data: Map([]),
    clock,
    max_entries: if max_entries > 0 {
      max_entries
    } else {
      10_000
    },
    lru_order: [],
    lru_head: 0,
    lru_seq: 0L,
  }
}

///|
fn MemoryKv::compact_lru(self : MemoryKv, now_ms : Int64) -> Unit {
  let mut write = 0
  for i in self.lru_head..<self.lru_order.length() {
    let (cand_key, cand_gen) = self.lru_order[i]
    match self.data.get(cand_key) {
      Some((_, exp_opt, cur_gen)) =>
        if cur_gen == cand_gen {
          let expired = match exp_opt {
            Some(exp) => now_ms >= exp
            None => false
          }
          if expired {
            self.data.remove(cand_key)
          } else {
            self.lru_order[write] = (cand_key, cand_gen)
            write += 1
          }
        }
      None => ()
    }
  }
  self.lru_order.truncate(write)
  self.lru_head = 0
}

///|
fn MemoryKv::next_lru_gen(self : MemoryKv) -> Int64 {
  self.lru_seq += 1L
  self.lru_seq
}

///|
fn MemoryKv::record_lru(
  self : MemoryKv,
  k : String,
  gen : Int64,
  now_ms : Int64,
) -> Unit {
  self.lru_order.push((k, gen))
  // KIT-02: Bound lru_order memory even under repeated get()/overwrite put()/delete()
  // when self.data.length() stays below max_entries (so lru_head stays 0).
  // Must be called AFTER `self.data[k]` has been updated to `gen` so compaction retains `(k, gen)`.
  let len = self.lru_order.length()
  let live = self.data.length()
  let cap_limit = if self.max_entries < 1_073_741_823 {
    self.max_entries * 2
  } else {
    2_147_483_647
  }
  if (self.lru_head > 1024 && self.lru_head * 2 >= len) ||
    len > cap_limit ||
    (len > 4096 && len > live * 4 + 64) {
    self.compact_lru(now_ms)
  }
}

///|
fn MemoryKv::evict_to_capacity(self : MemoryKv, now_ms : Int64) -> Unit {
  while self.data.length() >= self.max_entries &&
        self.lru_head < self.lru_order.length() {
    let (cand_key, cand_gen) = self.lru_order[self.lru_head]
    self.lru_head += 1
    match self.data.get(cand_key) {
      Some((_, exp_opt, cur_gen)) =>
        if cur_gen == cand_gen ||
          (match exp_opt {
            Some(exp) => now_ms >= exp
            None => false
          }) {
          self.data.remove(cand_key)
        }
      None => ()
    }
  }
}

///|
pub impl KvStore for MemoryKv with fn supports_atomic_cas(_self) -> Bool {
  true
}

///|
pub impl KvStore for MemoryKv with fn get(self, key) -> String? raise RuntimeError {
  @async.pause()
  let now_ms = self.clock.now_ms()
  let k = key.to_owned()
  match self.data.get(k) {
    None => None
    Some((val, exp_opt, _)) =>
      match exp_opt {
        Some(exp) if now_ms >= exp => {
          self.data.remove(k)
          None
        }
        _ => {
          let gen = self.next_lru_gen()
          self.data[k] = (val, exp_opt, gen)
          self.record_lru(k, gen, now_ms)
          Some(val)
        }
      }
  }
}

///|
pub impl KvStore for MemoryKv with fn put(self, key, value, ttl_sec?) -> Unit raise RuntimeError {
  @async.pause()
  let now_ms = self.clock.now_ms()
  let k = key.to_owned()
  let expires_at : Int64? = match ttl_sec {
    Some(sec) if sec > 0 => Some(now_ms + sec.to_int64() * 1000L)
    Some(_) => {
      // Non-positive TTL immediately expires / removes key
      self.data.remove(k)
      return
    }
    None => None
  }
  if !self.data.contains(k) {
    self.evict_to_capacity(now_ms)
  }
  let gen = self.next_lru_gen()
  self.data[k] = (value.to_owned(), expires_at, gen)
  self.record_lru(k, gen, now_ms)
}

///|
pub impl KvStore for MemoryKv with fn put_if_absent(self, key, value, ttl_sec?) -> Bool raise RuntimeError {
  // Check and insert synchronously BEFORE @async.pause() so concurrent coroutines are strictly atomic
  let now_ms = self.clock.now_ms()
  let k = key.to_owned()
  match self.data.get(k) {
    Some((_, exp_opt, _)) =>
      match exp_opt {
        Some(exp) if now_ms >= exp => self.data.remove(k)
        _ => {
          @async.pause()
          return false
        }
      }
    None => ()
  }
  let expires_at : Int64? = match ttl_sec {
    Some(sec) if sec > 0 => Some(now_ms + sec.to_int64() * 1000L)
    Some(_) => {
      @async.pause()
      return true
    }
    None => None
  }
  self.evict_to_capacity(now_ms)
  let gen = self.next_lru_gen()
  self.data[k] = (value.to_owned(), expires_at, gen)
  self.record_lru(k, gen, now_ms)
  @async.pause()
  true
}

///|
pub impl KvStore for MemoryKv with fn delete(self, key) -> Unit raise RuntimeError {
  @async.pause()
  self.data.remove(key.to_owned())
}

///|
pub impl KvStore for MemoryKv with fn delete_if_equals(self, key, expected) -> Bool raise RuntimeError {
  // Compare and remove synchronously BEFORE @async.pause() so concurrent coroutines are strictly atomic
  let now_ms = self.clock.now_ms()
  let k = key.to_owned()
  let expected_str = expected.to_owned()
  let deleted = match self.data.get(k) {
    Some((val, exp_opt, _)) =>
      match exp_opt {
        Some(exp) if now_ms >= exp => {
          self.data.remove(k)
          false
        }
        _ =>
          if val == expected_str {
            self.data.remove(k)
            true
          } else {
            false
          }
      }
    None => false
  }
  @async.pause()
  deleted
}

///|
pub impl KvStore for MemoryKv with fn compare_and_swap(
  self,
  key,
  expected,
  new_value,
  ttl_sec?,
) -> Bool raise RuntimeError {
  // Compare and swap synchronously BEFORE @async.pause() so concurrent coroutines are strictly atomic
  let now_ms = self.clock.now_ms()
  let k = key.to_owned()
  let expected_str = expected.to_owned()
  let updated = match self.data.get(k) {
    Some((val, exp_opt, _)) =>
      match exp_opt {
        Some(exp) if now_ms >= exp => {
          self.data.remove(k)
          false
        }
        _ =>
          if val == expected_str {
            match ttl_sec {
              Some(sec) if sec <= 0 => self.data.remove(k)
              _ => {
                let expires_at = ttl_sec.map(sec => {
                  now_ms + sec.to_int64() * 1000L
                })
                let gen = self.next_lru_gen()
                self.data[k] = (new_value.to_owned(), expires_at, gen)
                self.record_lru(k, gen, now_ms)
              }
            }
            true
          } else {
            false
          }
      }
    None => false
  }
  @async.pause()
  updated
}

///|
pub impl KvStore for MemoryKv with fn expire_if_equals(
  self,
  key,
  expected,
  ttl_sec,
) -> Bool raise RuntimeError {
  // Compare and update TTL synchronously BEFORE @async.pause() so concurrent coroutines are strictly atomic
  let now_ms = self.clock.now_ms()
  let k = key.to_owned()
  let expected_str = expected.to_owned()
  let updated = match self.data.get(k) {
    Some((val, exp_opt, _)) =>
      match exp_opt {
        Some(exp) if now_ms >= exp => {
          self.data.remove(k)
          false
        }
        _ =>
          if val == expected_str {
            if ttl_sec <= 0 {
              self.data.remove(k)
            } else {
              let expires_at = Some(now_ms + ttl_sec.to_int64() * 1000L)
              let gen = self.next_lru_gen()
              self.data[k] = (val, expires_at, gen)
              self.record_lru(k, gen, now_ms)
            }
            true
          } else {
            false
          }
      }
    None => false
  }
  @async.pause()
  updated
}

///|
pub struct MockHttpClient {
  priv handler : async (@http.Request) -> @http.Response raise RuntimeError
}

///|
pub fn MockHttpClient::MockHttpClient(
  handler : async (@http.Request) -> @http.Response raise RuntimeError,
) -> MockHttpClient {
  { handler, }
}

///|
pub impl HttpClient for MockHttpClient with fn send(self, req) -> @http.Response raise RuntimeError {
  (self.handler)(req)
}

///|
pub struct FixedClock {
  priv mut current_micros : Int64
  priv step_micros : Int64
}

///|
pub fn FixedClock::FixedClock(
  start_micros~ : Int64 = 0L,
  step_micros~ : Int64 = 0L,
) -> FixedClock {
  { current_micros: start_micros, step_micros, }
}

///|
pub fn FixedClock::advance(self : FixedClock, delta_micros : Int64) -> Unit {
  self.current_micros = self.current_micros + delta_micros
}

///|
pub impl Clock for FixedClock with fn now_micros(self) -> Int64 {
  let out = self.current_micros
  self.current_micros = out + self.step_micros
  out
}
