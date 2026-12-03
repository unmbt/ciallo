///|
/// RFC 5802 / RFC 7677 SCRAM-SHA-256 authentication client state machine.
/// Reuses `unmbt/webstd/crypto` (`pbkdf2_hmac_sha256`, `hmac_sha256`, `sha256`, `constant_time_equal`).

///|
fn xor_bytes(a : BytesView, b : BytesView) -> Bytes {
  let n = a.length()
  let out : Array[Byte] = Array::make(n, b'\x00')
  for i in 0..<n {
    out[i] = (a[i].to_int() ^ b[i].to_int()).to_byte()
  }
  Bytes::from_array(out)
}

///|
/// Escapes SASL username per RFC 5802 section 5.1 (`=` -> `=3D`, `,` -> `=2C`).
fn sasl_escape_username(user : StringView) -> String {
  let sb = StringBuilder()
  for ch in user {
    if ch == '=' {
      sb.write_string("=3D")
    } else if ch == ',' {
      sb.write_string("=2C")
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
/// Client-side SCRAM-SHA-256 authentication state machine.
pub struct ScramClient {
  priv password : String
  priv client_nonce : String
  priv client_first_bare : String
  priv mut server_signature : Bytes?
}

///|
/// Creates a SCRAM-SHA-256 state machine with caller-supplied nonce (allowing deterministic unit tests
/// and CSPRNG nonces in production connections).
pub fn ScramClient::ScramClient(
  user~ : String,
  password~ : String,
  client_nonce~ : String,
) -> ScramClient {
  let escaped = sasl_escape_username(user)
  let bare = "n=\{escaped},r=\{client_nonce}"
  { password, client_nonce, client_first_bare: bare, server_signature: None, }
}

///|
/// Produces the `client-first-message` (`n,,n=<user>,r=<nonce>`).
pub fn ScramClient::client_first_message(self : ScramClient) -> Bytes {
  @utf8.encode("n,,\{self.client_first_bare}")
}

///|
/// Processes `server-first-message` (`r=<nonce>,s=<salt-b64>,i=<iterations>`)
/// and produces `client-final-message` (`c=biws,r=<nonce>,p=<proof-b64>`).
pub fn ScramClient::process_server_first(
  self : ScramClient,
  server_first_bytes : BytesView,
) -> Bytes raise @codec.DataError {
  let server_first = @utf8.decode(server_first_bytes) catch {
    _ =>
      raise @codec.DataError::AuthFailed(
        "SCRAM server-first-message is not valid UTF-8",
      )
  }
  let mut server_nonce = ""
  let mut salt_b64 = ""
  let mut iterations = 0
  for part in server_first.split(",") {
    let s = part.to_owned()
    if s.has_prefix("r=") {
      server_nonce = s[2:].to_owned()
    } else if s.has_prefix("s=") {
      salt_b64 = s[2:].to_owned()
    } else if s.has_prefix("i=") {
      iterations = @string.parse_int(s[2:]) catch {
        _ =>
          raise @codec.DataError::AuthFailed(
            "invalid SCRAM iteration count in server-first-message",
          )
      }
    }
  }
  if !server_nonce.has_prefix(self.client_nonce) ||
    server_nonce.length() <= self.client_nonce.length() {
    raise @codec.DataError::AuthFailed(
      "SCRAM server nonce does not extend client nonce",
    )
  }
  if salt_b64.is_empty() || iterations < 1 || iterations > 1_000_000 {
    raise @codec.DataError::AuthFailed(
      "invalid SCRAM salt or iteration count (\{iterations})",
    )
  }
  let salt = @base64.decode(salt_b64[:]) catch {
    _ => raise @codec.DataError::AuthFailed("invalid base64 salt in SCRAM")
  }
  let pw_bytes = @utf8.encode(self.password)
  let salted_password = @crypto.pbkdf2_hmac_sha256(
    password=pw_bytes[:],
    salt=salt[:],
    iterations~,
    dk_len=32,
  ) catch {
    err =>
      raise @codec.DataError::AuthFailed("SCRAM PBKDF2 failed: \{Repr(err)}")
  }
  let client_key = @crypto.hmac_sha256(
    key=salted_password[:],
    data=@utf8.encode("Client Key")[:],
  )
  let stored_key = @crypto.sha256(client_key[:])
  let server_key = @crypto.hmac_sha256(
    key=salted_password[:],
    data=@utf8.encode("Server Key")[:],
  )
  // Channel binding header "n,," base64-encoded is "biws"
  let client_final_without_proof = "c=biws,r=\{server_nonce}"
  let auth_message = "\{self.client_first_bare},\{server_first},\{client_final_without_proof}"
  let auth_msg_bytes = @utf8.encode(auth_message)
  let client_signature = @crypto.hmac_sha256(
    key=stored_key[:],
    data=auth_msg_bytes[:],
  )
  let client_proof = xor_bytes(client_key[:], client_signature[:])
  let expected_server_sig = @crypto.hmac_sha256(
    key=server_key[:],
    data=auth_msg_bytes[:],
  )
  self.server_signature = Some(expected_server_sig)
  let proof_b64 = @base64.encode(client_proof[:])
  @utf8.encode("\{client_final_without_proof},p=\{proof_b64}")
}

///|
/// Verifies `server-final-message` (`v=<server-signature-b64>`) in constant time.
pub fn ScramClient::verify_server_final(
  self : ScramClient,
  server_final_bytes : BytesView,
) -> Unit raise @codec.DataError {
  let expected = match self.server_signature {
    Some(sig) => sig
    None =>
      raise @codec.DataError::AuthFailed(
        "SCRAM server-final received before server-first",
      )
  }
  let server_final = @utf8.decode(server_final_bytes) catch {
    _ =>
      raise @codec.DataError::AuthFailed(
        "SCRAM server-final-message is not valid UTF-8",
      )
  }
  let mut verifier_b64 = ""
  for part in server_final.split(",") {
    let s = part.to_owned()
    if s.has_prefix("e=") {
      raise @codec.DataError::AuthFailed(
        "SCRAM server returned error: \{s[2:].to_owned()}",
      )
    } else if s.has_prefix("v=") {
      verifier_b64 = s[2:].to_owned()
    }
  }
  if verifier_b64.is_empty() {
    raise @codec.DataError::AuthFailed(
      "SCRAM server-final-message missing verifier",
    )
  }
  let actual = @base64.decode(verifier_b64[:]) catch {
    _ => raise @codec.DataError::AuthFailed("invalid base64 verifier in SCRAM")
  }
  if !@crypto.constant_time_equal(expected[:], actual[:]) {
    raise @codec.DataError::AuthFailed("SCRAM server signature mismatch")
  }
}
