///|
/// Stateful opaque token session record stored in `@runtime.KvStore` keyed by SHA-256(raw_token).
#derive(Debug, Eq, @json.FromJson, @json.ToJson)
pub(all) struct TokenSessionRecord {
  token_id : String
  subject : String
  roles : Array[String]
  permissions : Array[String]
  revision : Int64
  issued_at_ms : Int64
  expires_at_ms : Int64
  last_active_ms : Int64
  metadata : Map[String, @json.Json]
}

///|
pub extend TokenSessionRecord with @json.ToJson::{to_json}

///|
pub fn TokenSessionRecord::TokenSessionRecord(
  token_id~ : String,
  subject~ : String,
  roles~ : Array[String] = [],
  permissions~ : Array[String] = [],
  revision~ : Int64 = 0L,
  issued_at_ms~ : Int64 = 0L,
  expires_at_ms~ : Int64 = 0L,
  last_active_ms~ : Int64 = 0L,
  metadata~ : Map[String, @json.Json] = Map([]),
) -> TokenSessionRecord {
  let copied_meta : Map[String, @json.Json] = Map([])
  metadata.each((k, v) => copied_meta[k] = v)
  {
    token_id,
    subject,
    roles: roles.copy(),
    permissions: permissions.copy(),
    revision,
    issued_at_ms,
    expires_at_ms,
    last_active_ms,
    metadata: copied_meta,
  }
}

///|
/// Concurrent login policy per `subject`.
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum ConcurrentLoginPolicy {
  /// Unlimited concurrent devices/sessions per subject.
  MultiDevice
  /// Only one active session per subject; issuing a new session revokes previous ones.
  SingleDevice
  /// Keeps at most `N` active sessions per subject, evicting the oldest sessions on overflow.
  MaxDevices(Int32)
}

///|
#derive(@json.FromJson, @json.ToJson)
priv struct SubjectTokenEntry {
  h : String
  e : Int64
}

///|
/// Context key holding the verified `TokenSessionRecord` for the current request.
pub let token_session_key : @runtime.ContextKey[TokenSessionRecord] = @runtime.ContextKey::ContextKey(
  "ciallo.security.token_session",
  missing_status=401,
  missing_detail="authentication required",
)

///|
/// App-state provider key holding the active `TokenSessionManager` registered by `TokenSessionBundle`.
pub let token_session_manager_key : @runtime.ContextKey[TokenSessionManager] = @runtime.ContextKey::ContextKey(
  "ciallo.security.token_session_manager",
  missing_status=500,
  missing_detail="TokenSessionBundle is not installed",
)

///|
/// Stateful opaque-token session manager built purely on `&@runtime.KvStore`
/// (compatible with `MemoryKv` and `RedisKvStore` without depending on `ciallo-redis`).
pub struct TokenSessionManager {
  priv kv : &@runtime.KvStore
  priv clock : &@runtime.Clock
  priv key_prefix : String
  priv ttl_secs : Int32
  priv sliding_ttl : Bool
  priv refresh_throttle_ms : Int64
  priv concurrent_policy : ConcurrentLoginPolicy
  priv token_bytes : Int32
  priv token_generator : (() -> Bytes)?
}

///|
pub fn TokenSessionManager::TokenSessionManager(
  kv~ : &@runtime.KvStore,
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
  key_prefix~ : String = "ciallo:token_session:",
  ttl_secs~ : Int32 = 86400,
  sliding_ttl~ : Bool = true,
  refresh_throttle_ms~ : Int64 = 60_000L,
  concurrent_policy~ : ConcurrentLoginPolicy = ConcurrentLoginPolicy::MultiDevice,
  token_bytes~ : Int32 = 32,
  token_generator? : () -> Bytes,
) -> TokenSessionManager {
  {
    kv,
    clock,
    key_prefix,
    ttl_secs: if ttl_secs > 0 {
      ttl_secs
    } else {
      86400
    },
    sliding_ttl,
    refresh_throttle_ms: if refresh_throttle_ms > 0L {
      refresh_throttle_ms
    } else {
      0L
    },
    concurrent_policy,
    token_bytes: if token_bytes >= 16 {
      token_bytes
    } else {
      32
    },
    token_generator,
  }
}

///|
fn hash_opaque_token(token : StringView) -> String {
  @crypto.sha256_hex(@utf8.encode(token.to_owned())[:])
}

///|
fn TokenSessionManager::tok_key(
  self : TokenSessionManager,
  token_hash : String,
) -> String {
  "\{self.key_prefix}tok:\{token_hash}"
}

///|
fn TokenSessionManager::sub_key(
  self : TokenSessionManager,
  subject : String,
) -> String {
  "\{self.key_prefix}sub:\{subject}"
}

///|
fn TokenSessionManager::safe_key(
  self : TokenSessionManager,
  token_id : StringView,
  scope : String,
) -> String {
  let scope_hash = @crypto.sha256_hex(@utf8.encode(scope)[:])
  "\{self.key_prefix}safe:\{token_id}:\{scope_hash}"
}

///|
fn map_kv_err(err : @runtime.RuntimeError) -> SecurityError {
  SecurityError::StorageFailure("\{Repr(err)}")
}

///|
async fn TokenSessionManager::load_subject_index(
  self : TokenSessionManager,
  subject : String,
) -> Array[SubjectTokenEntry] raise SecurityError {
  let raw = self.kv.get(self.sub_key(subject)[:]) catch {
    err => raise map_kv_err(err)
  }
  match raw {
    None => []
    Some(text) => {
      let parsed = @json.parse(text) catch { _ => return [] }
      @json.from_json(parsed) catch {
        _ => []
      }
    }
  }
}

///|
fn compute_index_ttl_secs(
  entries : Array[SubjectTokenEntry],
  now_ms : Int64,
  min_ttl_secs : Int32,
) -> Int32 {
  let mut max_exp = now_ms + min_ttl_secs.to_int64() * 1000L
  for entry in entries {
    if entry.e > max_exp {
      max_exp = entry.e
    }
  }
  let diff_ms = max_exp - now_ms
  if diff_ms <= 0L {
    1
  } else {
    let secs = (diff_ms + 999L) / 1000L
    if secs > 2_147_483_647L {
      2_147_483_647
    } else {
      secs.to_int()
    }
  }
}

///|
async fn TokenSessionManager::save_subject_index(
  self : TokenSessionManager,
  subject : String,
  entries : Array[SubjectTokenEntry],
  now_ms : Int64,
  min_ttl_secs : Int32,
) -> Unit raise SecurityError {
  let key = self.sub_key(subject)
  if entries.is_empty() {
    self.kv.delete(key[:]) catch {
      err => raise map_kv_err(err)
    }
    return
  }
  let encoded = @json.ToJson::to_json(entries).stringify()
  let ttl = compute_index_ttl_secs(entries, now_ms, min_ttl_secs)
  self.kv.put(key[:], encoded[:], ttl_sec=ttl) catch {
    err => raise map_kv_err(err)
  }
}

///|
/// Issues a fresh CSPRNG opaque token and persists its SHA-256-keyed `TokenSessionRecord`
/// and `subject -> token_hash` index into `KvStore`, enforcing `concurrent_policy`.
/// Returns `(raw_opaque_token, record)`.
pub async fn TokenSessionManager::issue(
  self : TokenSessionManager,
  subject~ : String,
  roles~ : Array[String] = [],
  permissions~ : Array[String] = [],
  revision~ : Int64 = 0L,
  metadata~ : Map[String, @json.Json] = Map([]),
  ttl_secs? : Int32,
) -> (String, TokenSessionRecord) raise SecurityError {
  if subject.is_empty() {
    raise SecurityError::InvalidClaim(
      claim="subject",
      message="token session subject must not be empty",
    )
  }
  let raw_bytes = match self.token_generator {
    Some(gen) => gen()
    None => security_random_bytes(self.token_bytes)
  }
  if raw_bytes.is_empty() {
    raise SecurityError::CryptoFailure("token generator returned empty bytes")
  }
  let raw_token = @crypto.base64url_encode(raw_bytes[:])
  let token_hash = hash_opaque_token(raw_token[:])
  let now_ms = self.clock.now_ms()
  let effective_ttl = match ttl_secs {
    Some(s) if s > 0 => s
    _ => self.ttl_secs
  }
  let expires_at_ms = now_ms + effective_ttl.to_int64() * 1000L
  let record = TokenSessionRecord::TokenSessionRecord(
    token_id=token_hash,
    subject~,
    roles~,
    permissions~,
    revision~,
    issued_at_ms=now_ms,
    expires_at_ms~,
    last_active_ms=now_ms,
    metadata~,
  )

  // Load existing subject index and enforce concurrent login policy
  let existing = self.load_subject_index(subject)
  let kept : Array[SubjectTokenEntry] = []
  match self.concurrent_policy {
    ConcurrentLoginPolicy::SingleDevice =>
      for entry in existing {
        self.kv.delete(self.tok_key(entry.h)[:]) catch {
          err => raise map_kv_err(err)
        }
      }
    ConcurrentLoginPolicy::MaxDevices(max_n) => {
      let limit = if max_n > 0 { max_n } else { 1 }
      for entry in existing {
        if entry.e > now_ms && entry.h != token_hash {
          kept.push(entry)
        }
      }
      while kept.length() >= limit {
        let evicted = kept.remove(0)
        self.kv.delete(self.tok_key(evicted.h)[:]) catch {
          err => raise map_kv_err(err)
        }
      }
    }
    ConcurrentLoginPolicy::MultiDevice =>
      for entry in existing {
        if entry.e > now_ms && entry.h != token_hash {
          kept.push(entry)
        }
      }
  }
  kept.push({ h: token_hash, e: expires_at_ms, })

  let encoded_rec = record.to_json().stringify()
  self.kv.put(
    self.tok_key(token_hash)[:],
    encoded_rec[:],
    ttl_sec=effective_ttl,
  ) catch {
    err => raise map_kv_err(err)
  }
  self.save_subject_index(subject, kept, now_ms, effective_ttl)
  (raw_token, record)
}

///|
/// Verifies an opaque bearer token against `KvStore` via its SHA-256 hash key.
/// Applies throttled sliding TTL renewal when `sliding_ttl=true`.
pub async fn TokenSessionManager::verify(
  self : TokenSessionManager,
  token : StringView,
) -> TokenSessionRecord? raise SecurityError {
  if token.is_empty() {
    return None
  }
  let token_hash = hash_opaque_token(token)
  let key = self.tok_key(token_hash)
  let raw = self.kv.get(key[:]) catch { err => raise map_kv_err(err) }
  let text = match raw {
    Some(s) => s
    None => return None
  }
  let parsed = @json.parse(text) catch { _ => return None }
  let record : TokenSessionRecord = @json.from_json(parsed) catch {
    _ => return None
  }
  let now_ms = self.clock.now_ms()
  if now_ms >= record.expires_at_ms {
    self.kv.delete(key[:]) catch {
      _ => ()
    }
    return None
  }
  if self.sliding_ttl {
    let elapsed = now_ms - record.last_active_ms
    if self.refresh_throttle_ms <= 0L || elapsed >= self.refresh_throttle_ms {
      let new_exp = now_ms + self.ttl_secs.to_int64() * 1000L
      let updated : TokenSessionRecord = {
        ..record,
        last_active_ms: now_ms,
        expires_at_ms: new_exp,
      }
      let encoded = updated.to_json().stringify()
      self.kv.put(key[:], encoded[:], ttl_sec=self.ttl_secs) catch {
        err => raise map_kv_err(err)
      }
      // Keep subject index entry TTL in sync with the renewed session
      let existing = self.load_subject_index(record.subject)
      let refreshed : Array[SubjectTokenEntry] = []
      let mut found = false
      for entry in existing {
        if entry.h == token_hash {
          refreshed.push({ h: token_hash, e: new_exp, })
          found = true
        } else if entry.e > now_ms {
          refreshed.push(entry)
        }
      }
      if !found {
        refreshed.push({ h: token_hash, e: new_exp, })
      }
      self.save_subject_index(record.subject, refreshed, now_ms, self.ttl_secs)
      return Some(updated)
    }
  }
  Some(record)
}

///|
/// Revokes a single token session by its non-secret `token_id` (SHA-256 hex digest)
/// and removes it from the subject's active session index.
pub async fn TokenSessionManager::revoke_token_id(
  self : TokenSessionManager,
  token_id : StringView,
) -> Unit raise SecurityError {
  if token_id.is_empty() {
    return
  }
  let tid = token_id.to_owned()
  let key = self.tok_key(tid)
  let existing_raw = self.kv.get(key[:]) catch { err => raise map_kv_err(err) }
  self.kv.delete(key[:]) catch {
    err => raise map_kv_err(err)
  }
  match existing_raw {
    Some(text) => {
      let parsed = @json.parse(text) catch { _ => return }
      let rec : TokenSessionRecord = @json.from_json(parsed) catch {
        _ => return
      }
      let now_ms = self.clock.now_ms()
      let entries = self.load_subject_index(rec.subject)
      let remaining : Array[SubjectTokenEntry] = []
      for entry in entries {
        if entry.h != tid && entry.e > now_ms {
          remaining.push(entry)
        }
      }
      self.save_subject_index(rec.subject, remaining, now_ms, 1)
    }
    None => ()
  }
}

///|
/// Revokes a single opaque token session (single-device logout).
pub async fn TokenSessionManager::revoke(
  self : TokenSessionManager,
  token : StringView,
) -> Unit raise SecurityError {
  if token.is_empty() {
    return
  }
  let token_hash = hash_opaque_token(token)
  self.revoke_token_id(token_hash[:])
}

///|
/// Revokes ALL active token sessions belonging to `subject` (kick all devices / account disable).
pub async fn TokenSessionManager::revoke_subject(
  self : TokenSessionManager,
  subject : StringView,
) -> Unit raise SecurityError {
  if subject.is_empty() {
    return
  }
  let sub = subject.to_owned()
  let entries = self.load_subject_index(sub)
  for entry in entries {
    self.kv.delete(self.tok_key(entry.h)[:]) catch {
      err => raise map_kv_err(err)
    }
  }
  self.kv.delete(self.sub_key(sub)[:]) catch {
    err => raise map_kv_err(err)
  }
}

///|
/// Grants a one-time secondary authentication (SafeAuth) authorization for `(token_id, scope)`.
pub async fn TokenSessionManager::grant_safe_token(
  self : TokenSessionManager,
  token_id : StringView,
  scope~ : String,
  ttl_secs~ : Int32,
) -> Unit raise SecurityError {
  let key = self.safe_key(token_id, scope)
  if ttl_secs <= 0 {
    self.kv.delete(key[:]) catch {
      err => raise map_kv_err(err)
    }
    return
  }
  self.kv.put(key[:], "1", ttl_sec=ttl_secs) catch {
    err => raise map_kv_err(err)
  }
}

///|
/// Atomically consumes a one-time SafeAuth authorization for `(token_id, scope)`.
/// Returns `true` exactly once if valid and unexpired; subsequent replays return `false`.
pub async fn TokenSessionManager::consume_safe_token(
  self : TokenSessionManager,
  token_id : StringView,
  scope~ : String,
) -> Bool raise SecurityError {
  let key = self.safe_key(token_id, scope)
  self.kv.delete_if_equals(key[:], "1") catch {
    err => raise map_kv_err(err)
  }
}

///|
/// CapabilityBundle that extracts stateful bearer/custom-header tokens in Stage 3 (`Transform`),
/// populates `token_session_key` when valid (leaving context unpolluted on failure),
/// registers `token_session_manager_key`, and optionally refreshes live permissions via `permission_loader`.
pub struct TokenSessionBundle {
  manager : TokenSessionManager
  fallback_headers : Array[String]
  allow_authorization_header : Bool
  permission_loader : (async (String, Int64) -> Array[String]?)?
}

///|
pub fn TokenSessionBundle::TokenSessionBundle(
  manager~ : TokenSessionManager,
  fallback_headers~ : Array[String] = [],
  allow_authorization_header~ : Bool = true,
  permission_loader? : async (String, Int64) -> Array[String]?,
) -> TokenSessionBundle {
  {
    manager,
    fallback_headers: fallback_headers.copy(),
    allow_authorization_header,
    permission_loader,
  }
}

///|
fn extract_token_from_headers(
  ctx : @core.Context,
  allow_auth : Bool,
  fallback_headers : Array[String],
) -> String? {
  if allow_auth {
    match ctx.header("authorization") {
      Some(auth) =>
        match extract_bearer_token(auth) {
          Some(tok) => return Some(tok.to_owned())
          None => ()
        }
      None => ()
    }
  }
  for hdr in fallback_headers {
    match ctx.header(hdr[:]) {
      Some(raw) => {
        let trimmed = raw.trim()
        if !trimmed.is_empty() {
          match extract_bearer_token(trimmed.to_owned()) {
            Some(tok) => return Some(tok.to_owned())
            None => return Some(trimmed.to_owned())
          }
        }
      }
      None => ()
    }
  }
  None
}

///|
pub impl @core.CapabilityBundle for TokenSessionBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="ciallo-security-token-session")
}

///|
pub impl @core.CapabilityBundle for TokenSessionBundle with fn install(
  self,
  app,
) -> Unit raise @core.AppBuildError {
  let mgr = self.manager
  let allow_auth = self.allow_authorization_header
  let fallbacks = self.fallback_headers.copy()
  let loader_opt = self.permission_loader
  ignore(app.provide(token_session_manager_key, mgr, allow_override=true))
  ignore(
    app.on_transform(scope=@core.Scope::Global, ctx => {
      let token = match extract_token_from_headers(ctx, allow_auth, fallbacks) {
        Some(t) => t
        None => return
      }
      let record = match (mgr.verify(token[:]) catch { _ => None }) {
        Some(r) => r
        None => return
      }
      let final_record = match loader_opt {
        Some(loader) => {
          let loaded : Array[String]? = loader(record.subject, record.revision) catch {
            _ => return
          }
          match loaded {
            Some(live_perms) => { ..record, permissions: live_perms.copy(), }
            None => record
          }
        }
        None => record
      }
      ctx.set(token_session_key, final_record)
    }),
  )
}

///|
fn permission_matches(granted : String, required : String) -> Bool {
  if granted == required {
    return true
  }
  if granted == "*" || granted == "*:*:*" {
    return true
  }
  if granted.has_suffix(":*") {
    let prefix = granted[:granted.length() - 1]
    return required.has_prefix(prefix)
  }
  false
}

///|
fn has_permission(permissions : Array[String], required : String) -> Bool {
  for granted in permissions {
    if permission_matches(granted, required) {
      return true
    }
  }
  false
}

///|
/// Auth Guard: requires either a valid `TokenSessionRecord` (`token_session_key`)
/// or a valid `AuthPrincipal` (`principal_key`). Returns `401 Unauthorized` otherwise.
pub fn require_authenticated() -> @core.EarlyHook {
  ctx => {
    if ctx.get(token_session_key) is Some(_) ||
      ctx.get(principal_key) is Some(_) {
      None
    } else {
      Some(
        @core.HttpError::unauthorized("authentication required").to_response(
          trace_id=ctx.trace_id(),
        ),
      )
    }
  }
}

///|
/// Permission Guard: requires the active `TokenSessionRecord` to grant `perm`
/// (supports exact match and segment wildcards such as `"*"`, `"*:*:*"`, `"sys:*"`).
pub fn require_permission(perm : String) -> @core.EarlyHook {
  ctx => {
    let sess = match ctx.get(token_session_key) {
      Some(s) => s
      None =>
        return Some(
          @core.HttpError::unauthorized("authentication required").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    if has_permission(sess.permissions, perm) {
      None
    } else {
      Some(
        @core.HttpError::forbidden("missing required permission: \{perm}").to_response(
          trace_id=ctx.trace_id(),
        ),
      )
    }
  }
}

///|
/// Permission Guard: requires the active `TokenSessionRecord` to grant at least one of `perms`.
pub fn require_any_permission(perms : Array[String]) -> @core.EarlyHook {
  let allowed = perms.copy()
  ctx => {
    let sess = match ctx.get(token_session_key) {
      Some(s) => s
      None =>
        return Some(
          @core.HttpError::unauthorized("authentication required").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    for req_perm in allowed {
      if has_permission(sess.permissions, req_perm) {
        return None
      }
    }
    Some(
      @core.HttpError::forbidden("insufficient permissions").to_response(
        trace_id=ctx.trace_id(),
      ),
    )
  }
}

///|
/// Permission Guard: requires the active `TokenSessionRecord` to grant ALL permissions in `perms`.
pub fn require_all_permissions(perms : Array[String]) -> @core.EarlyHook {
  let required = perms.copy()
  ctx => {
    let sess = match ctx.get(token_session_key) {
      Some(s) => s
      None =>
        return Some(
          @core.HttpError::unauthorized("authentication required").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    for req_perm in required {
      if !has_permission(sess.permissions, req_perm) {
        return Some(
          @core.HttpError::forbidden("missing required permission: \{req_perm}").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
      }
    }
    None
  }
}

///|
/// SafeAuth Guard: requires and atomically consumes a one-time secondary authentication grant
/// for `(session.token_id, scope)`. Returns `401` if unauthenticated, or a `403` RFC 9457
/// `ProblemDetails` with `code: "SAFE_AUTH_REQUIRED"` and `scope` extension if not granted.
pub fn require_safe_once(
  scope~ : String,
  manager? : TokenSessionManager,
) -> @core.EarlyHook {
  ctx => {
    let sess = match ctx.get(token_session_key) {
      Some(s) => s
      None =>
        return Some(
          @core.HttpError::unauthorized("authentication required").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    let mgr = match manager {
      Some(m) => m
      None =>
        match ctx.get_state(token_session_manager_key) {
          Some(m) => m
          None =>
            return Some(
              @core.HttpError::internal(
                "TokenSessionBundle is not installed (missing token_session_manager_key provider)",
              ).to_response(trace_id=ctx.trace_id()),
            )
        }
    }
    let consumed = mgr.consume_safe_token(sess.token_id[:], scope~) catch {
      _ => false
    }
    if consumed {
      None
    } else {
      let ext : Map[String, @json.Json] = Map([
        ("scope", @json.Json::string(scope)),
      ])
      Some(
        @core.HttpError::custom(
          status=403,
          code="SAFE_AUTH_REQUIRED",
          message="secondary authentication required for scope: \{scope}",
          extensions=ext,
        ).to_response(trace_id=ctx.trace_id(), instance=ctx.request().url.path),
      )
    }
  }
}
