///|
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror SecurityError {
  MalformedToken(String)
  InvalidSignature
  TokenExpired(exp~ : Int64, now~ : Int64)
  TokenNotYetValid(nbf~ : Int64, now~ : Int64)
  InvalidClaim(claim~ : String, message~ : String)
  InvalidPasswordHash(String)
  CryptoFailure(String)
  JwksFetchFailed(String)
  UnknownKeyId(String)
  StorageFailure(String)
}

///|
#derive(Debug, Eq)
pub(all) struct JwtClaims {
  sub : String?
  iss : String?
  aud : String?
  audiences : Array[String]
  exp : Int64?
  nbf : Int64?
  iat : Int64?
  jti : String?
  roles : Array[String]
  extra : Map[String, Json]
}

///|
pub fn JwtClaims::JwtClaims(
  sub? : String,
  iss? : String,
  aud? : String,
  audiences~ : Array[String] = [],
  exp? : Int64,
  nbf? : Int64,
  iat? : Int64,
  jti? : String,
  roles~ : Array[String] = [],
  extra~ : Map[String, Json] = Map([]),
) -> JwtClaims {
  let eff_audiences = if !audiences.is_empty() {
    audiences.copy()
  } else {
    match aud {
      Some(a) => [a]
      None => []
    }
  }
  let eff_aud = match aud {
    Some(a) => Some(a)
    None => if eff_audiences.is_empty() { None } else { Some(eff_audiences[0]) }
  }
  {
    sub,
    iss,
    aud: eff_aud,
    audiences: eff_audiences,
    exp,
    nbf,
    iat,
    jti,
    roles,
    extra,
  }
}

///|
/// Checks whether `expected` matches `aud` or any entry in the `audiences` array (RFC 7519 §4.1.3).
pub fn JwtClaims::has_audience(self : JwtClaims, expected : String) -> Bool {
  if self.aud == Some(expected) {
    return true
  }
  for a in self.audiences {
    if a == expected {
      return true
    }
  }
  false
}

///|
pub fn JwtClaims::to_json(self : JwtClaims) -> Json {
  let obj : Map[String, Json] = Map([])
  self.extra.each((k, v) => obj[k] = v)
  match self.sub {
    Some(v) => obj["sub"] = Json::string(v)
    None => ()
  }
  match self.iss {
    Some(v) => obj["iss"] = Json::string(v)
    None => ()
  }
  if self.audiences.length() > 1 {
    obj["aud"] = Json::array(self.audiences.map(a => Json::string(a)))
  } else {
    match self.aud {
      Some(v) => obj["aud"] = Json::string(v)
      None =>
        if self.audiences.length() == 1 {
          obj["aud"] = Json::string(self.audiences[0])
        }
    }
  }
  match self.exp {
    Some(v) => obj["exp"] = Json::number(v.to_double())
    None => ()
  }
  match self.nbf {
    Some(v) => obj["nbf"] = Json::number(v.to_double())
    None => ()
  }
  match self.iat {
    Some(v) => obj["iat"] = Json::number(v.to_double())
    None => ()
  }
  match self.jti {
    Some(v) => obj["jti"] = Json::string(v)
    None => ()
  }
  if !self.roles.is_empty() {
    obj["roles"] = Json::array(self.roles.map(r => Json::string(r)))
  }
  Json::object(obj)
}

///|
fn extract_safe_jwt_i64(
  map : Map[String, Json],
  key : String,
) -> Int64? raise SecurityError {
  match map.get(key) {
    None | Some(Null) => None
    Some(Number(n, ..)) => {
      if n.is_nan() ||
        n.is_inf() ||
        n >= 9223372036854775808.0 ||
        n < -9223372036854775808.0 ||
        n.abs() > 9007199254740991.0 {
        raise SecurityError::MalformedToken(
          "JWT numeric date claim '\{key}' out of safe integer range",
        )
      }
      let i = n.to_int64()
      if i.to_double() != n {
        raise SecurityError::MalformedToken(
          "JWT numeric date claim '\{key}' must be an integer",
        )
      }
      Some(i)
    }
    Some(_) =>
      raise SecurityError::MalformedToken(
        "JWT numeric date claim '\{key}' must be a number",
      )
  }
}

///|
pub fn JwtClaims::from_json_value(json : Json) -> JwtClaims raise SecurityError {
  match json {
    Object(map) => {
      let get_str = (k : String) => {
        match map.get(k) {
          Some(String(s)) => Some(s)
          _ => None
        }
      }
      let audiences : Array[String] = []
      let aud : String? = match map.get("aud") {
        None | Some(Null) => None
        Some(String(s)) => {
          audiences.push(s)
          Some(s)
        }
        Some(Array(arr)) => {
          for item in arr {
            match item {
              String(a) => audiences.push(a)
              _ =>
                raise SecurityError::MalformedToken(
                  "JWT 'aud' array must contain only strings",
                )
            }
          }
          if audiences.is_empty() {
            None
          } else {
            Some(audiences[0])
          }
        }
        Some(_) =>
          raise SecurityError::MalformedToken(
            "JWT 'aud' claim must be a string or array of strings",
          )
      }
      let exp = extract_safe_jwt_i64(map, "exp")
      let nbf = extract_safe_jwt_i64(map, "nbf")
      let iat = extract_safe_jwt_i64(map, "iat")
      let roles : Array[String] = []
      match map.get("roles") {
        Some(Array(arr)) =>
          for item in arr {
            match item {
              String(r) => roles.push(r)
              _ => ()
            }
          }
        _ => ()
      }
      let extra : Map[String, Json] = Map([])
      map.each((k, v) => {
        if k != "sub" &&
          k != "iss" &&
          k != "aud" &&
          k != "exp" &&
          k != "nbf" &&
          k != "iat" &&
          k != "jti" &&
          k != "roles" {
          extra[k] = v
        }
      })
      {
        sub: get_str("sub"),
        iss: get_str("iss"),
        aud,
        audiences,
        exp,
        nbf,
        iat,
        jti: get_str("jti"),
        roles,
        extra,
      }
    }
    _ => raise SecurityError::MalformedToken("JWT payload is not a JSON object")
  }
}

///|
fn validate_jwt_claims(
  claims : JwtClaims,
  now_secs : Int64?,
  issuer : String?,
  audience : String?,
  leeway_secs : Int64,
) -> JwtClaims raise SecurityError {
  let eff_leeway = if leeway_secs < 0L { 0L } else { leeway_secs }
  match now_secs {
    Some(now) => {
      match claims.exp {
        Some(exp) =>
          // RFC 7519 §4.1.4: current time MUST be strictly before exp (unsigned diff avoids Int64 wraparound)
          if now >= exp &&
            now.reinterpret_as_uint64() - exp.reinterpret_as_uint64() >=
            eff_leeway.reinterpret_as_uint64() {
            raise SecurityError::TokenExpired(exp~, now~)
          }
        None => ()
      }
      match claims.nbf {
        Some(nbf) =>
          if now < nbf &&
            nbf.reinterpret_as_uint64() - now.reinterpret_as_uint64() >
            eff_leeway.reinterpret_as_uint64() {
            raise SecurityError::TokenNotYetValid(nbf~, now~)
          }
        None => ()
      }
    }
    None => ()
  }
  match issuer {
    Some(expected_iss) =>
      if claims.iss != Some(expected_iss) {
        raise SecurityError::InvalidClaim(
          claim="iss",
          message="issuer mismatch",
        )
      }
    None => ()
  }
  match audience {
    Some(expected_aud) =>
      if !claims.has_audience(expected_aud) {
        raise SecurityError::InvalidClaim(
          claim="aud",
          message="audience mismatch",
        )
      }
    None => ()
  }
  claims
}

///|
fn parse_jwt_parts(
  token : StringView,
) -> (Map[String, Json], String, String, Bytes) raise SecurityError {
  let parts : Array[String] = []
  for part in token.split(".") {
    parts.push(part.to_owned())
  }
  if parts.length() != 3 {
    raise SecurityError::MalformedToken("JWT must have 3 dot-separated parts")
  }
  let header_bytes = @crypto.base64url_decode(parts[0]) catch {
    _ => raise SecurityError::MalformedToken("invalid JWT header encoding")
  }
  let header_str = @utf8.decode(header_bytes[:]) catch {
    _ => raise SecurityError::MalformedToken("invalid JWT header UTF-8")
  }
  let header_json = @json.parse(header_str) catch {
    _ => raise SecurityError::MalformedToken("invalid JWT header JSON")
  }
  let header_map = match header_json {
    Object(m) => m
    _ => raise SecurityError::MalformedToken("JWT header must be an object")
  }
  let sig_bytes = @crypto.base64url_decode(parts[2]) catch {
    _ => raise SecurityError::MalformedToken("invalid JWT signature encoding")
  }
  (header_map, parts[0], parts[1], sig_bytes)
}

///|
fn decode_jwt_payload(payload_b64 : String) -> JwtClaims raise SecurityError {
  let payload_bytes = @crypto.base64url_decode(payload_b64) catch {
    _ => raise SecurityError::MalformedToken("invalid JWT payload encoding")
  }
  let payload_str = @utf8.decode(payload_bytes[:]) catch {
    _ => raise SecurityError::MalformedToken("invalid JWT payload UTF-8")
  }
  let payload_json = @json.parse(payload_str) catch {
    _ => raise SecurityError::MalformedToken("invalid JWT payload JSON")
  }
  JwtClaims::from_json_value(payload_json)
}

///|
/// Signs a JWT using RFC 7519 HS256 (HMAC-SHA256).
pub fn sign_jwt_hs256(
  claims : JwtClaims,
  secret~ : BytesView,
  kid? : String,
) -> String {
  let hdr_map : Map[String, Json] = Map([
    ("alg", Json::string("HS256")),
    ("typ", Json::string("JWT")),
  ])
  match kid {
    Some(k) => hdr_map["kid"] = Json::string(k)
    None => ()
  }
  let header_json = Json::object(hdr_map).stringify()
  let payload_json = claims.to_json().stringify()
  let h_b64 = @crypto.base64url_encode(@utf8.encode(header_json)[:])
  let p_b64 = @crypto.base64url_encode(@utf8.encode(payload_json)[:])
  let signing_input = "\{h_b64}.\{p_b64}"
  let sig = @crypto.hmac_sha256(key=secret, data=@utf8.encode(signing_input)[:])
  let s_b64 = @crypto.base64url_encode(sig[:])
  "\{signing_input}.\{s_b64}"
}

///|
/// Verifies an HS256 JWT signature and standard temporal/issuer/audience claims.
pub fn verify_jwt_hs256(
  token : StringView,
  secret~ : BytesView,
  now_secs? : Int64,
  issuer? : String,
  audience? : String,
  leeway_secs~ : Int64 = 0L,
) -> JwtClaims raise SecurityError {
  let (header_map, h_b64, p_b64, sig_bytes) = parse_jwt_parts(token)
  match header_map.get("alg") {
    Some(String("HS256")) => ()
    _ => raise SecurityError::MalformedToken("unsupported JWT alg")
  }
  let signing_input = "\{h_b64}.\{p_b64}"
  let expected_sig = @crypto.hmac_sha256(
    key=secret,
    data=@utf8.encode(signing_input)[:],
  )
  if !@crypto.constant_time_equal(sig_bytes[:], expected_sig[:]) {
    raise SecurityError::InvalidSignature
  }
  let claims = decode_jwt_payload(p_b64)
  validate_jwt_claims(claims, now_secs, issuer, audience, leeway_secs)
}
