///|
/// Multi-key AEAD encryption keyring built on `webstd/crypto` ChaCha20-Poly1305
/// with 96-bit CSPRNG nonces, AAD binding, and self-describing versioned envelopes
/// (`v1:<key_id>:<b64url_nonce>:<b64url_ct_tag>`).
/// All key material is wrapped in `@config.Secret[Bytes]` to prevent plaintext leakage.
pub struct AeadKeyRing {
  priv primary_key_id : String
  priv keys : Map[String, @config.Secret[Bytes]]
  priv nonce_generator : (() -> Bytes)?
}

///|
fn validate_aead_key_id(key_id : String) -> Unit raise SecurityError {
  if key_id.is_empty() {
    raise SecurityError::CryptoFailure("AEAD key_id must not be empty")
  }
  for ch in key_id {
    let c = ch.to_int()
    if ch == ':' || c <= 32 || c == 127 {
      raise SecurityError::CryptoFailure(
        "AEAD key_id '\{key_id}' contains forbidden character (colon, whitespace, or control byte)",
      )
    }
  }
}

///|
fn validate_aead_key_bytes(
  key_id : String,
  key : @config.Secret[Bytes],
) -> Unit raise SecurityError {
  if key.expose().length() != 32 {
    raise SecurityError::CryptoFailure(
      "AEAD key '\{key_id}' must be exactly 32 bytes",
    )
  }
}

///|
fn build_aead_aad(key_id : String, aad : BytesView) -> Bytes {
  let prefix = @utf8.encode("v1:\{key_id}")
  let buf = Buffer(capacity=prefix.length() + 1 + aad.length())
  buf.write_bytesview(prefix[:])
  buf.write_byte(b'\x00')
  buf.write_bytesview(aad)
  buf.to_bytes()
}

///|
fn split_aead_envelope(
  envelope : StringView,
) -> (String, String, String, String) raise SecurityError {
  let s = envelope.to_owned()
  let parts : Array[String] = []
  for part in s.split(":") {
    parts.push(part.to_owned())
  }
  if parts.length() != 4 {
    raise SecurityError::MalformedToken(
      "AEAD envelope must have format v1:<key_id>:<nonce>:<ct_tag>",
    )
  }
  if parts[0] != "v1" {
    raise SecurityError::MalformedToken(
      "unsupported AEAD envelope version '\{parts[0]}'",
    )
  }
  if parts[1].is_empty() || parts[2].is_empty() || parts[3].is_empty() {
    raise SecurityError::MalformedToken("AEAD envelope contains empty segment")
  }
  (parts[0], parts[1], parts[2], parts[3])
}

///|
/// Creates an `AeadKeyRing` with an explicit primary encryption key and optional historical
/// decryption keys for zero-downtime key rotation.
pub fn AeadKeyRing::AeadKeyRing(
  primary_key_id~ : String,
  primary_key~ : @config.Secret[Bytes],
  legacy_keys~ : Map[String, @config.Secret[Bytes]] = Map([]),
  nonce_generator? : () -> Bytes,
) -> AeadKeyRing raise SecurityError {
  validate_aead_key_id(primary_key_id)
  validate_aead_key_bytes(primary_key_id, primary_key)
  let all_keys : Map[String, @config.Secret[Bytes]] = Map([])
  for entry in legacy_keys {
    let (kid, secret_key) = entry
    if kid == primary_key_id {
      raise SecurityError::CryptoFailure(
        "legacy_keys must not duplicate primary_key_id '\{primary_key_id}'",
      )
    }
    validate_aead_key_id(kid)
    validate_aead_key_bytes(kid, secret_key)
    all_keys[kid] = secret_key
  }
  all_keys[primary_key_id] = primary_key
  { primary_key_id, keys: all_keys, nonce_generator, }
}

///|
/// Creates an `AeadKeyRing` from a combined key map (`keys` must contain `primary_key_id`).
pub fn AeadKeyRing::from_keys(
  primary_key_id~ : String,
  keys~ : Map[String, @config.Secret[Bytes]],
  nonce_generator? : () -> Bytes,
) -> AeadKeyRing raise SecurityError {
  validate_aead_key_id(primary_key_id)
  if !keys.contains(primary_key_id) {
    raise SecurityError::UnknownKeyId(primary_key_id)
  }
  let copied : Map[String, @config.Secret[Bytes]] = Map([])
  for entry in keys {
    let (kid, secret_key) = entry
    validate_aead_key_id(kid)
    validate_aead_key_bytes(kid, secret_key)
    copied[kid] = secret_key
  }
  { primary_key_id, keys: copied, nonce_generator, }
}

///|
/// Returns the active primary `key_id` used for new encryptions.
pub fn AeadKeyRing::primary_key_id(self : AeadKeyRing) -> String {
  self.primary_key_id
}

///|
/// Returns all registered key IDs (primary + historical decryption keys).
pub fn AeadKeyRing::key_ids(self : AeadKeyRing) -> Array[String] {
  let ids : Array[String] = []
  self.keys.each((k, _) => ids.push(k))
  ids
}

///|
/// Returns a new `AeadKeyRing` with `new_key_id` promoted as the primary encryption key,
/// retaining all existing keys (including the previous primary) for decrypting older envelopes.
pub fn AeadKeyRing::rotate(
  self : AeadKeyRing,
  new_key_id~ : String,
  new_key~ : @config.Secret[Bytes],
) -> AeadKeyRing raise SecurityError {
  validate_aead_key_id(new_key_id)
  validate_aead_key_bytes(new_key_id, new_key)
  let next_keys : Map[String, @config.Secret[Bytes]] = Map([])
  self.keys.each((k, v) => next_keys[k] = v)
  next_keys[new_key_id] = new_key
  {
    primary_key_id: new_key_id,
    keys: next_keys,
    nonce_generator: self.nonce_generator,
  }
}

///|
/// Extracts the `key_id` from a `v1:<key_id>:<b64url_nonce>:<b64url_ct_tag>` envelope.
pub fn AeadKeyRing::envelope_key_id(
  envelope : StringView,
) -> String raise SecurityError {
  let (_, kid, _, _) = split_aead_envelope(envelope)
  kid
}

///|
/// Returns `true` if the envelope was encrypted with a historical key rather than `primary_key_id`.
pub fn AeadKeyRing::needs_reencrypt(
  self : AeadKeyRing,
  envelope : StringView,
) -> Bool raise SecurityError {
  let (_, kid, _, _) = split_aead_envelope(envelope)
  kid != self.primary_key_id
}

///|
/// Encrypts `plaintext` with the primary key using ChaCha20-Poly1305 and a 96-bit CSPRNG nonce,
/// binding both the envelope header (`v1:<key_id>`) and caller `aad`.
/// Outputs `v1:<key_id>:<b64url_nonce>:<b64url_ct_tag>`.
pub fn AeadKeyRing::encrypt(
  self : AeadKeyRing,
  plaintext : BytesView,
  aad~ : BytesView = b""[:],
  nonce? : BytesView,
) -> String raise SecurityError {
  let primary_key = match self.keys.get(self.primary_key_id) {
    Some(k) => k
    None => raise SecurityError::UnknownKeyId(self.primary_key_id)
  }
  let raw_nonce : Bytes = match nonce {
    Some(n) => n.to_owned()
    None =>
      match self.nonce_generator {
        Some(gen) => gen()
        None => security_random_bytes(12)
      }
  }
  if raw_nonce.length() != 12 {
    raise SecurityError::CryptoFailure(
      "AEAD nonce must be 12 bytes, got \{raw_nonce.length()}",
    )
  }
  let full_aad = build_aead_aad(self.primary_key_id, aad)
  let ct_tag = @crypto.chacha20_poly1305_encrypt(
    key=primary_key.expose()[:],
    nonce=raw_nonce[:],
    aad=full_aad[:],
    plaintext~,
  ) catch {
    err => raise SecurityError::CryptoFailure("\{Repr(err)}")
  }
  let nonce_b64 = @crypto.base64url_encode(raw_nonce[:])
  let ct_b64 = @crypto.base64url_encode(ct_tag[:])
  "v1:\{self.primary_key_id}:\{nonce_b64}:\{ct_b64}"
}

///|
/// Decrypts and authenticates a `v1:<key_id>:<b64url_nonce>:<b64url_ct_tag>` envelope using
/// the key matching `key_id` (primary or historical) and verifying `aad`.
pub fn AeadKeyRing::decrypt(
  self : AeadKeyRing,
  envelope : StringView,
  aad~ : BytesView = b""[:],
) -> Bytes raise SecurityError {
  let (_, kid, nonce_b64, ct_b64) = split_aead_envelope(envelope)
  let secret_key = match self.keys.get(kid) {
    Some(k) => k
    None => raise SecurityError::UnknownKeyId(kid)
  }
  let raw_nonce = @crypto.base64url_decode(nonce_b64[:]) catch {
    _ => raise SecurityError::MalformedToken("invalid AEAD nonce encoding")
  }
  if raw_nonce.length() != 12 {
    raise SecurityError::MalformedToken("AEAD nonce must be 12 bytes")
  }
  let ct_tag = @crypto.base64url_decode(ct_b64[:]) catch {
    _ => raise SecurityError::MalformedToken("invalid AEAD ciphertext encoding")
  }
  if ct_tag.length() < 16 {
    raise SecurityError::MalformedToken("AEAD ciphertext missing Poly1305 tag")
  }
  let full_aad = build_aead_aad(kid, aad)
  @crypto.chacha20_poly1305_decrypt(
    key=secret_key.expose()[:],
    nonce=raw_nonce[:],
    aad=full_aad[:],
    ciphertext_and_tag=ct_tag[:],
  ) catch {
    @crypto.CryptoError::AuthenticationFailed =>
      raise SecurityError::InvalidSignature
    err => raise SecurityError::CryptoFailure("\{Repr(err)}")
  }
}

///|
/// UTF-8 convenience wrapper around `AeadKeyRing::encrypt`.
pub fn AeadKeyRing::encrypt_text(
  self : AeadKeyRing,
  plaintext : StringView,
  aad~ : StringView = "",
  nonce? : BytesView,
) -> String raise SecurityError {
  let pt_bytes = @utf8.encode(plaintext.to_owned())
  let aad_bytes = @utf8.encode(aad.to_owned())
  self.encrypt(pt_bytes[:], aad=aad_bytes[:], nonce?)
}

///|
/// UTF-8 convenience wrapper around `AeadKeyRing::decrypt`.
pub fn AeadKeyRing::decrypt_text(
  self : AeadKeyRing,
  envelope : StringView,
  aad~ : StringView = "",
) -> String raise SecurityError {
  let aad_bytes = @utf8.encode(aad.to_owned())
  let plain = self.decrypt(envelope, aad=aad_bytes[:])
  @utf8.decode(plain[:]) catch {
    _ => raise SecurityError::MalformedToken("decrypted payload is not UTF-8")
  }
}

///|
/// Decrypts `envelope` under its recorded `key_id` and re-encrypts it under `primary_key_id`
/// with a fresh 96-bit nonce and the same `aad`.
pub fn AeadKeyRing::reencrypt(
  self : AeadKeyRing,
  envelope : StringView,
  aad~ : BytesView = b""[:],
  nonce? : BytesView,
) -> String raise SecurityError {
  let plain = self.decrypt(envelope, aad~)
  self.encrypt(plain[:], aad~, nonce?)
}
