///|
/// JSON Web Key (RFC 7517) representation supporting `EdDSA` (Ed25519),
/// `ES256` (P-256), `RS256` (RSA), and `HS256` (`oct`).
#derive(Debug, Eq)
pub(all) struct Jwk {
  kid : String?
  kty : String
  use_ : String?
  key_ops : Array[String]
  alg : String?
  crv : String?
  x : Bytes?
  y : Bytes?
  n : Bytes?
  e : Bytes?
  k : Bytes?
}

///|
pub fn Jwk::ed25519(kid? : String, x~ : Bytes) -> Jwk {
  {
    kid,
    kty: "OKP",
    use_: Some("sig"),
    key_ops: [],
    alg: Some("EdDSA"),
    crv: Some("Ed25519"),
    x: Some(x),
    y: None,
    n: None,
    e: None,
    k: None,
  }
}

///|
pub fn Jwk::es256(kid? : String, x~ : Bytes, y~ : Bytes) -> Jwk {
  {
    kid,
    kty: "EC",
    use_: Some("sig"),
    key_ops: [],
    alg: Some("ES256"),
    crv: Some("P-256"),
    x: Some(x),
    y: Some(y),
    n: None,
    e: None,
    k: None,
  }
}

///|
pub fn Jwk::rs256(kid? : String, n~ : Bytes, e~ : Bytes) -> Jwk {
  {
    kid,
    kty: "RSA",
    use_: Some("sig"),
    key_ops: [],
    alg: Some("RS256"),
    crv: None,
    x: None,
    y: None,
    n: Some(n),
    e: Some(e),
    k: None,
  }
}

///|
fn jwk_opt_str(map : Map[String, Json], key : String) -> String? {
  match map.get(key) {
    Some(String(s)) => Some(s)
    _ => None
  }
}

///|
fn jwk_opt_b64url(
  map : Map[String, Json],
  key : String,
) -> Bytes? raise SecurityError {
  match map.get(key) {
    None | Some(Null) => None
    Some(String(s)) => {
      let decoded = @crypto.base64url_decode(s[:]) catch {
        _ =>
          raise SecurityError::MalformedToken(
            "invalid base64url in JWK field '\{key}'",
          )
      }
      Some(decoded)
    }
    Some(_) =>
      raise SecurityError::MalformedToken(
        "JWK field '\{key}' must be a base64url string",
      )
  }
}

///|
pub fn Jwk::from_json_value(json : Json) -> Jwk raise SecurityError {
  match json {
    Object(map) => {
      let kty = match jwk_opt_str(map, "kty") {
        Some(v) => v
        None => raise SecurityError::MalformedToken("JWK missing 'kty'")
      }
      let key_ops : Array[String] = []
      match map.get("key_ops") {
        Some(Array(arr)) =>
          for item in arr {
            match item {
              String(op) => key_ops.push(op)
              _ => ()
            }
          }
        _ => ()
      }
      {
        kid: jwk_opt_str(map, "kid"),
        kty,
        use_: jwk_opt_str(map, "use"),
        key_ops,
        alg: jwk_opt_str(map, "alg"),
        crv: jwk_opt_str(map, "crv"),
        x: jwk_opt_b64url(map, "x"),
        y: jwk_opt_b64url(map, "y"),
        n: jwk_opt_b64url(map, "n"),
        e: jwk_opt_b64url(map, "e"),
        k: jwk_opt_b64url(map, "k"),
      }
    }
    _ => raise SecurityError::MalformedToken("JWK must be a JSON object")
  }
}

///|
pub fn Jwk::to_json(self : Jwk) -> Json {
  let obj : Map[String, Json] = Map([("kty", Json::string(self.kty))])
  match self.kid {
    Some(v) => obj["kid"] = Json::string(v)
    None => ()
  }
  match self.use_ {
    Some(v) => obj["use"] = Json::string(v)
    None => ()
  }
  if !self.key_ops.is_empty() {
    obj["key_ops"] = Json::array(self.key_ops.map(op => Json::string(op)))
  }
  match self.alg {
    Some(v) => obj["alg"] = Json::string(v)
    None => ()
  }
  match self.crv {
    Some(v) => obj["crv"] = Json::string(v)
    None => ()
  }
  match self.x {
    Some(v) => obj["x"] = Json::string(@crypto.base64url_encode(v[:]))
    None => ()
  }
  match self.y {
    Some(v) => obj["y"] = Json::string(@crypto.base64url_encode(v[:]))
    None => ()
  }
  match self.n {
    Some(v) => obj["n"] = Json::string(@crypto.base64url_encode(v[:]))
    None => ()
  }
  match self.e {
    Some(v) => obj["e"] = Json::string(@crypto.base64url_encode(v[:]))
    None => ()
  }
  match self.k {
    Some(v) => obj["k"] = Json::string(@crypto.base64url_encode(v[:]))
    None => ()
  }
  Json::object(obj)
}

///|
/// JSON Web Key Set (`{"keys": [...]}`).
#derive(Debug, Eq)
pub(all) struct JwkSet {
  keys : Array[Jwk]
}

///|
pub fn JwkSet::JwkSet(keys~ : Array[Jwk] = []) -> JwkSet {
  { keys: keys.copy(), }
}

///|
pub fn JwkSet::from_json_value(json : Json) -> JwkSet raise SecurityError {
  match json {
    Object(map) =>
      match map.get("keys") {
        Some(Array(arr)) => {
          let keys : Array[Jwk] = []
          for item in arr {
            keys.push(Jwk::from_json_value(item))
          }
          { keys, }
        }
        _ => raise SecurityError::MalformedToken("JWKS missing 'keys' array")
      }
    _ => raise SecurityError::MalformedToken("JWKS must be a JSON object")
  }
}

///|
pub fn JwkSet::to_json(self : JwkSet) -> Json {
  Json::object(Map([("keys", Json::array(self.keys.map(k => k.to_json())))]))
}

///|
pub fn JwkSet::find_by_kid(self : JwkSet, kid : String) -> Jwk? {
  for k in self.keys {
    if k.kid == Some(kid) {
      return Some(k)
    }
  }
  None
}

///|
fn encode_jwt_header(alg : String, kid : String?) -> String {
  let m : Map[String, Json] = Map([
    ("alg", Json::string(alg)),
    ("typ", Json::string("JWT")),
  ])
  match kid {
    Some(k) => m["kid"] = Json::string(k)
    None => ()
  }
  @crypto.base64url_encode(@utf8.encode(Json::object(m).stringify())[:])
}

///|
/// Signs a JWT using Ed25519 (`alg: "EdDSA"`).
pub fn sign_jwt_eddsa(
  claims : JwtClaims,
  seed~ : BytesView,
  kid? : String,
) -> String raise SecurityError {
  let h_b64 = encode_jwt_header("EdDSA", kid)
  let p_b64 = @crypto.base64url_encode(
    @utf8.encode(claims.to_json().stringify())[:],
  )
  let signing_input = "\{h_b64}.\{p_b64}"
  let sig = ed25519_sign(seed~, message=@utf8.encode(signing_input)[:])
  let s_b64 = @crypto.base64url_encode(sig[:])
  "\{signing_input}.\{s_b64}"
}

///|
/// Signs a JWT using ECDSA P-256 (`alg: "ES256"`).
pub fn sign_jwt_es256(
  claims : JwtClaims,
  priv_d~ : BytesView,
  nonce_k~ : BytesView,
  kid? : String,
) -> String raise SecurityError {
  let h_b64 = encode_jwt_header("ES256", kid)
  let p_b64 = @crypto.base64url_encode(
    @utf8.encode(claims.to_json().stringify())[:],
  )
  let signing_input = "\{h_b64}.\{p_b64}"
  let sig = es256_sign(
    priv_d~,
    message=@utf8.encode(signing_input)[:],
    nonce_k~,
  )
  let s_b64 = @crypto.base64url_encode(sig[:])
  "\{signing_input}.\{s_b64}"
}

///|
/// Signs a JWT using RSA PKCS#1 v1.5 SHA-256 (`alg: "RS256"`).
pub fn sign_jwt_rs256(
  claims : JwtClaims,
  modulus_n~ : BytesView,
  private_d~ : BytesView,
  kid? : String,
) -> String raise SecurityError {
  let h_b64 = encode_jwt_header("RS256", kid)
  let p_b64 = @crypto.base64url_encode(
    @utf8.encode(claims.to_json().stringify())[:],
  )
  let signing_input = "\{h_b64}.\{p_b64}"
  let sig = rs256_sign(
    modulus_n~,
    private_d~,
    message=@utf8.encode(signing_input)[:],
  )
  let s_b64 = @crypto.base64url_encode(sig[:])
  "\{signing_input}.\{s_b64}"
}

///|
fn jwk_allows_verify(jwk : Jwk) -> Bool {
  match jwk.use_ {
    Some(u) if u != "sig" => return false
    _ => ()
  }
  if !jwk.key_ops.is_empty() && !jwk.key_ops.contains("verify") {
    return false
  }
  true
}

///|
/// Verifies a JWT against a single `Jwk` (`EdDSA`, `ES256`, `RS256`, or `HS256`).
/// Strictly enforces header `alg` consistency with JWK `use`/`key_ops`/`kty`/`crv`/`alg` to prevent
/// `alg: none`, encryption-key misuse, and asymmetric-to-symmetric key-confusion attacks.
pub fn verify_jwt_with_jwk(
  token : StringView,
  jwk~ : Jwk,
  now_secs? : Int64,
  issuer? : String,
  audience? : String,
  leeway_secs~ : Int64 = 0L,
) -> JwtClaims raise SecurityError {
  if !jwk_allows_verify(jwk) {
    raise SecurityError::MalformedToken(
      "JWK is not permitted for signature verification (use/key_ops)",
    )
  }
  let (header_map, h_b64, p_b64, sig_bytes) = parse_jwt_parts(token)
  let alg = match header_map.get("alg") {
    Some(String(a)) => a
    _ => raise SecurityError::MalformedToken("missing JWT 'alg' header")
  }
  match jwk.alg {
    Some(jwk_alg) if jwk_alg != alg =>
      raise SecurityError::MalformedToken(
        "JWT alg '\{alg}' does not match JWK alg '\{jwk_alg}'",
      )
    _ => ()
  }
  let signing_input_bytes = @utf8.encode("\{h_b64}.\{p_b64}")
  let verified = match alg {
    "EdDSA" =>
      if jwk.kty != "OKP" || jwk.crv != Some("Ed25519") {
        raise SecurityError::MalformedToken("EdDSA requires OKP Ed25519 JWK")
      } else {
        match jwk.x {
          Some(pub_x) =>
            ed25519_verify(
              public_key=pub_x[:],
              message=signing_input_bytes[:],
              signature=sig_bytes[:],
            )
          None => raise SecurityError::MalformedToken("Ed25519 JWK missing 'x'")
        }
      }
    "ES256" =>
      if jwk.kty != "EC" || jwk.crv != Some("P-256") {
        raise SecurityError::MalformedToken("ES256 requires EC P-256 JWK")
      } else {
        match (jwk.x, jwk.y) {
          (Some(px), Some(py)) =>
            es256_verify(
              pub_x=px[:],
              pub_y=py[:],
              message=signing_input_bytes[:],
              signature=sig_bytes[:],
            )
          _ =>
            raise SecurityError::MalformedToken("EC P-256 JWK missing 'x'/'y'")
        }
      }
    "RS256" =>
      if jwk.kty != "RSA" {
        raise SecurityError::MalformedToken("RS256 requires RSA JWK")
      } else {
        match (jwk.n, jwk.e) {
          (Some(n_bytes), Some(e_bytes)) =>
            rs256_verify(
              modulus_n=n_bytes[:],
              exponent_e=e_bytes[:],
              message=signing_input_bytes[:],
              signature=sig_bytes[:],
            )
          _ => raise SecurityError::MalformedToken("RSA JWK missing 'n'/'e'")
        }
      }
    "HS256" =>
      if jwk.kty != "oct" {
        raise SecurityError::MalformedToken("HS256 requires oct JWK")
      } else {
        match jwk.k {
          Some(secret) => {
            let expected = @crypto.hmac_sha256(
              key=secret[:],
              data=signing_input_bytes[:],
            )
            @crypto.constant_time_equal(sig_bytes[:], expected[:])
          }
          None => raise SecurityError::MalformedToken("oct JWK missing 'k'")
        }
      }
    _ => raise SecurityError::MalformedToken("unsupported JWT alg '\{alg}'")
  }
  if !verified {
    raise SecurityError::InvalidSignature
  }
  let claims = decode_jwt_payload(p_b64)
  validate_jwt_claims(claims, now_secs, issuer, audience, leeway_secs)
}

///|
/// Remote OIDC JWKS verifier with `SingleFlight` deduplication, TTL cache,
/// algorithm allowlist (asymmetric only by default), and cooldown-protected automatic key rotation.
pub struct JwksVerifier {
  jwks_url : String
  http_client : &@runtime.HttpClient
  clock : &@runtime.Clock
  cache_ttl_ms : Int64
  min_refresh_interval_ms : Int64
  allowed_algs : Array[String]
  priv singleflight : @telemetry.SingleFlight[JwkSet]
  priv mut cached : JwkSet?
  priv mut last_fetched_ms : Int64
  priv mut last_refresh_attempt_ms : Int64
}

///|
pub fn JwksVerifier::JwksVerifier(
  jwks_url~ : String,
  http_client~ : &@runtime.HttpClient,
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
  cache_ttl_ms~ : Int64 = 300_000L,
  min_refresh_interval_ms~ : Int64 = 30_000L,
  allowed_algs~ : Array[String] = ["EdDSA", "ES256", "RS256"],
) -> JwksVerifier {
  {
    jwks_url,
    http_client,
    clock,
    cache_ttl_ms,
    min_refresh_interval_ms,
    allowed_algs: allowed_algs.copy(),
    singleflight: @telemetry.SingleFlight::SingleFlight(),
    cached: None,
    last_fetched_ms: -9223372036854775807L,
    last_refresh_attempt_ms: -9223372036854775807L,
  }
}

///|
async fn JwksVerifier::fetch_jwks(
  self : JwksVerifier,
) -> JwkSet raise SecurityError {
  self.singleflight.do_once(self.jwks_url[:], () => {
    self.last_refresh_attempt_ms = self.clock.now_ms()
    let req = @http.Request::Request(
      meth=@http.Method::Get,
      url=self.jwks_url,
      headers=@http.Headers::Headers(entries=[("accept", "application/json")]),
    ) catch {
      err =>
        raise SecurityError::JwksFetchFailed("invalid JWKS URL: \{Repr(err)}")
    }
    let resp = self.http_client.send(req) catch {
      err =>
        raise SecurityError::JwksFetchFailed(
          "JWKS HTTP request failed: \{Repr(err)}",
        )
    }
    if resp.status < 200 || resp.status >= 300 {
      raise SecurityError::JwksFetchFailed(
        "JWKS endpoint returned HTTP \{resp.status}",
      )
    }
    let text = resp.body.read_all_text(max_bytes=1_048_576L) catch {
      err =>
        raise SecurityError::JwksFetchFailed(
          "failed reading JWKS response body: \{err}",
        )
    }
    let json = @json.parse(text) catch {
      err => raise SecurityError::JwksFetchFailed("invalid JWKS JSON: \{err}")
    }
    let set = JwkSet::from_json_value(json)
    let now = self.clock.now_ms()
    self.cached = Some(set)
    self.last_fetched_ms = now
    self.last_refresh_attempt_ms = now
    set
  }) catch {
    SecurityError::MalformedToken(m) => raise SecurityError::MalformedToken(m)
    SecurityError::JwksFetchFailed(m) => raise SecurityError::JwksFetchFailed(m)
    other => raise SecurityError::JwksFetchFailed("\{other}")
  }
}

///|
async fn JwksVerifier::get_jwks(
  self : JwksVerifier,
  force_refresh~ : Bool = false,
) -> JwkSet raise SecurityError {
  let now = self.clock.now_ms()
  if !force_refresh {
    match self.cached {
      Some(set) if now - self.last_fetched_ms < self.cache_ttl_ms => return set
      _ => ()
    }
  } else {
    match self.cached {
      Some(set) if now - self.last_refresh_attempt_ms <
        self.min_refresh_interval_ms => return set
      _ => ()
    }
  }
  self.fetch_jwks()
}

///|
fn jwk_matches_alg(k : Jwk, alg : String) -> Bool {
  if !jwk_allows_verify(k) {
    return false
  }
  match k.alg {
    Some(ka) if ka != alg => return false
    _ => ()
  }
  match alg {
    "EdDSA" => k.kty == "OKP" && k.crv == Some("Ed25519")
    "ES256" => k.kty == "EC" && k.crv == Some("P-256")
    "RS256" => k.kty == "RSA"
    "HS256" => k.kty == "oct"
    _ => false
  }
}

///|
fn pick_matching_jwk(jwks : JwkSet, kid : String?, alg : String) -> Jwk? {
  match kid {
    Some(target_kid) => {
      for k in jwks.keys {
        if k.kid == Some(target_kid) && jwk_matches_alg(k, alg) {
          return Some(k)
        }
      }
      None
    }
    None => {
      // If token omits kid, match the unique compatible key in the set
      let mut found : Jwk? = None
      for k in jwks.keys {
        if jwk_matches_alg(k, alg) {
          if found is Some(_) {
            return None // ambiguous without kid
          }
          found = Some(k)
        }
      }
      found
    }
  }
}

///|
/// Verifies an OIDC JWT using cached JWKS, enforcing `allowed_algs` and automatically
/// refreshing (with cooldown) on unknown `kid`.
pub async fn JwksVerifier::verify(
  self : JwksVerifier,
  token : StringView,
  issuer? : String,
  audience? : String,
  leeway_secs~ : Int64 = 0L,
) -> JwtClaims raise SecurityError {
  let (header_map, _h, _p, _s) = parse_jwt_parts(token)
  let alg = match header_map.get("alg") {
    Some(String(a)) => a
    _ => raise SecurityError::MalformedToken("missing JWT 'alg' header")
  }
  if !self.allowed_algs.contains(alg) {
    raise SecurityError::MalformedToken(
      "JWT alg '\{alg}' is not in JwksVerifier allowed_algs",
    )
  }
  let kid : String? = match header_map.get("kid") {
    Some(String(k)) => Some(k)
    _ => None
  }
  let mut jwks = self.get_jwks(force_refresh=false)
  let mut key_opt = pick_matching_jwk(jwks, kid, alg)
  if key_opt is None {
    jwks = self.get_jwks(force_refresh=true)
    key_opt = pick_matching_jwk(jwks, kid, alg)
  }
  let jwk = match key_opt {
    Some(k) => k
    None => raise SecurityError::UnknownKeyId(kid.unwrap_or("<missing-kid>"))
  }
  let now_secs = self.clock.now_ms() / 1000L
  verify_jwt_with_jwk(token, jwk~, now_secs~, issuer?, audience?, leeway_secs~)
}

///|
/// Creates an `EarlyHook` verifying `Authorization: Bearer <jwt>` against a remote `JwksVerifier`
/// and populating `principal_key` on `Context`.
pub fn jwks_auth_guard(
  verifier~ : JwksVerifier,
  issuer? : String,
  audience? : String,
  leeway_secs~ : Int64 = 0L,
) -> @core.EarlyHook {
  ctx => {
    let auth = match ctx.header("authorization") {
      Some(v) => v
      None =>
        return Some(
          @core.HttpError::unauthorized("missing Authorization header").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    let token = match extract_bearer_token(auth) {
      Some(t) => t
      None =>
        return Some(
          @core.HttpError::unauthorized("expected Bearer token").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    let claims = verifier.verify(token, issuer?, audience?, leeway_secs~) catch {
      SecurityError::TokenExpired(..) =>
        return Some(
          @core.HttpError::unauthorized("JWT expired").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
      _ =>
        return Some(
          @core.HttpError::unauthorized("invalid JWT").to_response(
            trace_id=ctx.trace_id(),
          ),
        )
    }
    let subject = match claims.sub {
      Some(s) => s
      None => ""
    }
    ctx.set(principal_key, { subject, roles: claims.roles.copy(), claims, })
    None
  }
}
