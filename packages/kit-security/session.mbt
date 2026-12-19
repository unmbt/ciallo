///|
/// Validates that a cryptographic secret meets minimum production strength requirements:
/// non-empty, length >= `min_bytes` (default 32), not all-zero / single-repeated byte,
/// and sufficient distinct-byte variety (>= 8 distinct bytes when `min_bytes >= 16`).
pub fn validate_secret_strength(
  raw : BytesView,
  min_bytes~ : Int32 = 32,
  label~ : String = "secret",
) -> Unit raise SecurityError {
  if raw.length() == 0 {
    raise SecurityError::CryptoFailure("\{label} must not be empty")
  }
  if raw.length() < min_bytes {
    raise SecurityError::CryptoFailure(
      "\{label} must be at least \{min_bytes} bytes (got \{raw.length()})",
    )
  }
  let seen : FixedArray[Bool] = FixedArray::make(256, false)
  let mut distinct = 0
  let mut all_zero = true
  for i in 0..<raw.length() {
    let b = raw[i].to_int()
    if b != 0 {
      all_zero = false
    }
    if !seen[b] {
      seen[b] = true
      distinct += 1
    }
  }
  if all_zero {
    raise SecurityError::CryptoFailure("\{label} must not be all-zero bytes")
  }
  let min_distinct = if min_bytes >= 16 {
    8
  } else if min_bytes >= 4 {
    2
  } else {
    1
  }
  if distinct < min_distinct {
    raise SecurityError::CryptoFailure(
      "\{label} has insufficient entropy (only \{distinct} distinct byte values; need at least \{min_distinct})",
    )
  }
}

///|
/// Normalizes an arbitrary-length secret byte slice into a 32-byte `Secret[Bytes]`
/// suitable for `SessionOptions.keys` (passes through 32-byte keys unchanged; hashes
/// any other length with SHA-256).
/// Security note: callers MUST validate that the configured secret is non-empty and
/// high-entropy before calling `derive_session_key` (passing empty `b""` derives the
/// well-known constant `SHA256("")`). Prefer `derive_session_key_checked` in production.
pub fn derive_session_key(raw : BytesView) -> @config.Secret[Bytes] {
  if raw.length() == 32 {
    @config.Secret::Secret(raw.to_owned())
  } else {
    @config.Secret::Secret(@crypto.sha256(raw))
  }
}

///|
/// Validates secret strength via `validate_secret_strength` and derives a 32-byte `Secret[Bytes]`.
pub fn derive_session_key_checked(
  raw : BytesView,
  min_bytes~ : Int32 = 32,
  label~ : String = "session_secret",
) -> @config.Secret[Bytes] raise SecurityError {
  validate_secret_strength(raw, min_bytes~, label~)
  derive_session_key(raw)
}

///|
/// Applies the RFC 6265bis `__Host-` cookie prefix when `secure=true` (case-insensitively
/// idempotent if `base` already carries a `__Host-` prefix), or returns `base` unchanged
/// when `secure=false`.
pub fn host_cookie_name(base : String, secure~ : Bool) -> String {
  if !secure || base.to_lower().has_prefix("__host-") {
    base
  } else {
    "__Host-\{base}"
  }
}

///|
/// Stateless ChaCha20-Poly1305 AEAD encrypted cookie session (`__Host-session`)
/// supporting multi-key rotation (`keys[0]` encrypts, all `keys` decrypt).

///|
fn default_session_nonce() -> Bytes raise SecurityError {
  security_random_bytes(12)
}

///|
pub struct SessionOptions {
  /// Ordered list of 32-byte encryption keys wrapped in `Secret[Bytes]`.
  /// `keys[0]` encrypts new/updated cookies; older keys remain accepted for decryption during rotation.
  keys : Array[@config.Secret[Bytes]]
  cookie_name : String
  max_age_secs : Int64
  cookie_options : @http.CookieOptions
  clock : &@runtime.Clock
  /// Optional custom 12-byte CSPRNG nonce generator for AEAD cookie encryption
  /// (required on `--target wasm`; defaults to OS / Web Crypto CSPRNG on Native & JS).
  nonce_generator : (() -> Bytes)?
  /// Optional custom CSPRNG generator for internal session IDs (`_sid`), kept separate from
  /// `nonce_generator` so deterministic counter nonces never produce predictable session IDs.
  id_generator : (() -> Bytes)?
}

///|
pub fn SessionOptions::SessionOptions(
  keys~ : Array[@config.Secret[Bytes]],
  cookie_name~ : String = "__Host-session",
  max_age_secs~ : Int64 = 86400L,
  cookie_options~ : @http.CookieOptions = @http.CookieOptions::CookieOptions(
    path="/",
    http_only=true,
    secure=true,
    same_site=@http.SameSite::Lax,
  ),
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
  nonce_generator? : () -> Bytes,
  id_generator? : () -> Bytes,
) -> SessionOptions {
  {
    keys: keys.copy(),
    cookie_name,
    max_age_secs,
    cookie_options,
    clock,
    nonce_generator,
    id_generator,
  }
}

///|
const SESSION_ID_FIELD : String = "_sid"

///|
fn generate_session_id(nonce_gen : (() -> Bytes)?) -> String {
  let raw : Bytes = match nonce_gen {
    Some(gen) => gen()
    None => security_random_bytes(16) catch { _ => b"" }
  }
  if raw.is_empty() {
    ""
  } else {
    @crypto.base64url_encode(raw[:])
  }
}

///|
/// Request-scoped mutable session bag stored on `Context` under `session_key`.
/// Maintains a stable internal `_sid` identifier across normal `set()` updates so CSRF tokens
/// bound to the session do not break when AEAD cookie ciphertexts rotate; call `regenerate()`
/// on login / privilege changes to rotate `_sid` and defeat session fixation.
pub struct Session {
  priv data : Map[String, Json]
  priv mut dirty : Bool
  priv mut destroyed : Bool
  priv id_gen : (() -> Bytes)?
}

///|
pub fn Session::Session(
  data~ : Map[String, Json] = Map([]),
  id_generator? : () -> Bytes,
) -> Session {
  let copied : Map[String, Json] = Map([])
  data.each((k, v) => copied[k] = v)
  { data: copied, dirty: false, destroyed: false, id_gen: id_generator, }
}

///|
/// Read-only inspection of the internal session identifier (`_sid`) without minting a new ID
/// or marking the session dirty (safe to call from CSRF / auth guards on unauthenticated requests).
pub fn Session::peek_id(self : Session) -> String? {
  if self.destroyed {
    return None
  }
  match self.data.get(SESSION_ID_FIELD) {
    Some(String(s)) if !s.is_empty() => Some(s)
    _ => None
  }
}

///|
/// Returns the stable internal session identifier (`_sid`), lazily minting one if absent.
pub fn Session::id(self : Session) -> String {
  if self.destroyed {
    return ""
  }
  match self.data.get(SESSION_ID_FIELD) {
    Some(String(s)) if !s.is_empty() => s
    _ => {
      let sid = generate_session_id(self.id_gen)
      if !sid.is_empty() {
        self.data[SESSION_ID_FIELD] = Json::string(sid)
        self.dirty = true
      }
      sid
    }
  }
}

///|
/// Rotates the internal session identifier (`_sid`) to defeat session fixation on login
/// or privilege elevation, marking the session dirty so the updated cookie is emitted.
pub fn Session::regenerate(self : Session, new_id? : String) -> String {
  self.destroyed = false
  let sid = match new_id {
    Some(s) if !s.is_empty() => s
    _ => generate_session_id(self.id_gen)
  }
  if !sid.is_empty() {
    self.data[SESSION_ID_FIELD] = Json::string(sid)
  }
  self.dirty = true
  sid
}

///|
pub fn Session::get(self : Session, key : String) -> Json? {
  if self.destroyed {
    None
  } else {
    self.data.get(key)
  }
}

///|
pub fn Session::get_string(self : Session, key : String) -> String? {
  match self.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
pub fn Session::set(self : Session, key : String, value : Json) -> Unit {
  self.destroyed = false
  if !self.data.contains(SESSION_ID_FIELD) && key != SESSION_ID_FIELD {
    let sid = generate_session_id(self.id_gen)
    if !sid.is_empty() {
      self.data[SESSION_ID_FIELD] = Json::string(sid)
    }
  }
  self.data[key] = value
  self.dirty = true
}

///|
pub fn Session::set_string(
  self : Session,
  key : String,
  value : String,
) -> Unit {
  self.set(key, Json::string(value))
}

///|
pub fn Session::remove(self : Session, key : String) -> Unit {
  if self.data.contains(key) {
    self.data.remove(key)
    self.dirty = true
  }
}

///|
pub fn Session::clear(self : Session) -> Unit {
  self.data.clear()
  self.dirty = true
}

///|
pub fn Session::destroy(self : Session) -> Unit {
  self.data.clear()
  self.destroyed = true
  self.dirty = true
}

///|
pub fn Session::is_dirty(self : Session) -> Bool {
  self.dirty
}

///|
pub fn Session::is_destroyed(self : Session) -> Bool {
  self.destroyed
}

///|
pub fn Session::entries(self : Session) -> Map[String, Json] {
  let copied : Map[String, Json] = Map([])
  if !self.destroyed {
    self.data.each((k, v) => copied[k] = v)
  }
  copied
}

///|
pub let session_key : @runtime.ContextKey[Session] = @runtime.ContextKey::ContextKey(
  "ciallo.security.session",
  missing_status=500,
  missing_detail="SessionBundle is not installed",
)

///|
/// Encrypts session entries with ChaCha20-Poly1305 AEAD (`v1.<b64url(nonce || ct || tag)>`),
/// binding `cookie_name` as AAD and embedding `exp` inside the authenticated JSON envelope.
pub fn encrypt_session_cookie(
  data : Map[String, Json],
  key~ : @config.Secret[Bytes],
  cookie_name~ : String = "__Host-session",
  exp_secs~ : Int64,
  nonce~ : BytesView,
) -> String raise SecurityError {
  let key_bytes = key.expose()
  if key_bytes.length() != 32 {
    raise SecurityError::CryptoFailure("session AEAD key must be 32 bytes")
  }
  if nonce.length() != 12 {
    raise SecurityError::CryptoFailure("session AEAD nonce must be 12 bytes")
  }
  let envelope = Json::object(
    Map([
      ("exp", Json::number(exp_secs.to_double())),
      ("data", Json::object(data)),
    ]),
  ).stringify()
  let ct_tag = @crypto.chacha20_poly1305_encrypt(
    key=key_bytes[:],
    nonce~,
    aad=@utf8.encode("v1:\{cookie_name}")[:],
    plaintext=@utf8.encode(envelope)[:],
  ) catch {
    err => raise SecurityError::CryptoFailure("\{Repr(err)}")
  }
  let raw = Buffer(capacity=12 + ct_tag.length())
  raw.write_bytesview(nonce)
  raw.write_bytesview(ct_tag[:])
  let b64 = @crypto.base64url_encode(raw.to_bytes()[:])
  "v1.\{b64}"
}

///|
/// Decrypts and verifies a `v1.*` session cookie across rotated `keys`, enforcing AAD and `exp`.
pub fn decrypt_session_cookie(
  cookie_value : StringView,
  keys~ : Array[@config.Secret[Bytes]],
  cookie_name~ : String = "__Host-session",
  now_secs~ : Int64,
) -> Map[String, Json] raise SecurityError {
  let s = cookie_value.to_owned()
  if !s.has_prefix("v1.") {
    raise SecurityError::MalformedToken("unsupported session cookie version")
  }
  let raw = @crypto.base64url_decode(s[3:]) catch {
    _ => raise SecurityError::MalformedToken("invalid session cookie encoding")
  }
  if raw.length() < 28 {
    raise SecurityError::MalformedToken("session cookie payload too short")
  }
  let nonce = raw[:12]
  let ct_tag = raw[12:]
  let aad = @utf8.encode("v1:\{cookie_name}")
  let mut plain_opt : Bytes? = None
  for k in keys {
    let kb = k.expose()
    if kb.length() != 32 {
      continue
    }
    let opened : Bytes? = Some(
      @crypto.chacha20_poly1305_decrypt(
        key=kb[:],
        nonce~,
        aad=aad[:],
        ciphertext_and_tag=ct_tag,
      ),
    ) catch {
      _ => None
    }
    match opened {
      Some(p) => {
        plain_opt = Some(p)
        break
      }
      None => ()
    }
  }
  let plain = match plain_opt {
    Some(p) => p
    None => raise SecurityError::InvalidSignature
  }
  let text = @utf8.decode(plain[:]) catch {
    _ => raise SecurityError::MalformedToken("session payload is not UTF-8")
  }
  let parsed = @json.parse(text) catch {
    _ =>
      raise SecurityError::MalformedToken("session payload is not valid JSON")
  }
  match parsed {
    Object(env) => {
      match extract_safe_jwt_i64(env, "exp") {
        Some(exp) =>
          if now_secs >= exp {
            raise SecurityError::TokenExpired(exp~, now=now_secs)
          }
        None =>
          raise SecurityError::MalformedToken("session payload missing 'exp'")
      }
      match env.get("data") {
        Some(Object(data)) => data
        _ =>
          raise SecurityError::MalformedToken("session payload missing 'data'")
      }
    }
    _ => raise SecurityError::MalformedToken("session envelope must be object")
  }
}

///|
/// Stateless ChaCha20-Poly1305 encrypted cookie `CapabilityBundle` with key rotation.
pub struct SessionBundle {
  options : SessionOptions
}

///|
pub fn SessionBundle::SessionBundle(options~ : SessionOptions) -> SessionBundle {
  { options, }
}

///|
pub impl @core.CapabilityBundle for SessionBundle with fn meta(_self) -> @core.PluginMeta {
  @core.PluginMeta::PluginMeta(name="ciallo-security-session")
}

///|
pub impl @core.CapabilityBundle for SessionBundle with fn install(self, app) -> Unit raise @core.AppBuildError {
  if self.options.keys.is_empty() {
    raise @core.AppBuildError::InvalidGuardConfig(
      reason="SessionBundle requires at least one 32-byte encryption key",
      loc=None,
    )
  }
  for k in self.options.keys {
    if k.expose().length() != 32 {
      raise @core.AppBuildError::InvalidGuardConfig(
        reason="SessionBundle encryption keys must be exactly 32 bytes",
        loc=None,
      )
    }
  }
  // Fail-fast RFC 6265bis cookie prefix compliance check at build time
  let probe_cookie = @http.Cookie::Cookie(
    self.options.cookie_name,
    "probe",
    options=self.options.cookie_options,
  )
  if probe_cookie.to_set_cookie_header().is_empty() {
    raise @core.AppBuildError::InvalidGuardConfig(
      reason="SessionBundle cookie_name '\{self.options.cookie_name}' violates RFC 6265bis cookie prefix/attribute rules",
      loc=None,
    )
  }
  let opts = self.options
  // Load session in Stage 3 (Transform) so `session_key` is always populated before
  // Stage 4 (`BeforeHandle`) guards like `CsrfBundle(bind_session=true)` regardless of
  // bundle registration order.
  ignore(
    app.on_transform(scope=@core.Scope::Global, ctx => {
      let now_secs = opts.clock.now_ms() / 1000L
      let sess = match ctx.cookie(opts.cookie_name[:]) {
        Some(raw_val) => {
          let data = decrypt_session_cookie(
            raw_val[:],
            keys=opts.keys,
            cookie_name=opts.cookie_name,
            now_secs~,
          ) catch {
            _ => Map([])
          }
          Session::Session(data~, id_generator?=opts.id_generator)
        }
        None => Session::Session(id_generator?=opts.id_generator)
      }
      ctx.set(session_key, sess)
    }),
  )
  ignore(
    app.on_map_response(scope=@core.Scope::Global, (ctx, resp) => {
      match ctx.get(session_key) {
        None => resp
        Some(sess) => {
          if !sess.is_dirty() {
            return resp
          }
          if sess.is_destroyed() {
            let clear_opts = @http.CookieOptions::CookieOptions(
              path?=opts.cookie_options.path,
              domain?=opts.cookie_options.domain,
              max_age=0L,
              expires="Thu, 01 Jan 1970 00:00:00 GMT",
              http_only=opts.cookie_options.http_only,
              secure=opts.cookie_options.secure,
              same_site?=opts.cookie_options.same_site,
              partitioned=opts.cookie_options.partitioned,
            )
            return resp.with_cookie(opts.cookie_name[:], "", options=clear_opts)
          }
          let now_secs = opts.clock.now_ms() / 1000L
          let exp_secs = now_secs + opts.max_age_secs
          let encrypted = try {
            let nonce = match opts.nonce_generator {
              Some(gen) => gen()
              None => default_session_nonce()
            }
            encrypt_session_cookie(
              sess.entries(),
              key=opts.keys[0],
              cookie_name=opts.cookie_name,
              exp_secs~,
              nonce=nonce[:],
            )
          } catch {
            _ =>
              return @core.HttpError::InternalError(
                "failed to encrypt session cookie",
                loc=None,
              ).to_response(trace_id=ctx.trace_id())
          }
          let set_opts = @http.CookieOptions::CookieOptions(
            path?=opts.cookie_options.path,
            domain?=opts.cookie_options.domain,
            max_age=opts.max_age_secs,
            http_only=opts.cookie_options.http_only,
            secure=opts.cookie_options.secure,
            same_site?=opts.cookie_options.same_site,
            partitioned=opts.cookie_options.partitioned,
          )
          resp.with_cookie(opts.cookie_name[:], encrypted[:], options=set_opts)
        }
      }
    }),
  )
}
