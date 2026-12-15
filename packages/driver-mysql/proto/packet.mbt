///|
/// MySQL 5.7 / 8.0 Wire Protocol framing, handshake, text/binary resultset & prepared statement codec.
/// 4-target pure synchronous core (`native` / `js` / `wasm` / `wasm-gc`).

///|
pub let cap_long_password : UInt32 = 0x00000001U

///|
pub let cap_found_rows : UInt32 = 0x00000002U

///|
pub let cap_long_flag : UInt32 = 0x00000004U

///|
pub let cap_connect_with_db : UInt32 = 0x00000008U

///|
pub let cap_protocol_41 : UInt32 = 0x00000200U

///|
pub let cap_ssl : UInt32 = 0x00000800U

///|
pub let cap_transactions : UInt32 = 0x00002000U

///|
pub let cap_secure_connection : UInt32 = 0x00008000U

///|
pub let cap_plugin_auth : UInt32 = 0x00080000U

///|
pub let cap_plugin_auth_lenenc_client_data : UInt32 = 0x00200000U

///|
pub let cap_deprecate_eof : UInt32 = 0x01000000U

///|
/// Default safe client capabilities (explicitly omits CLIENT_MULTI_STATEMENTS to prevent stacked SQLi).
pub let default_client_capabilities : UInt32 = cap_long_password |
  cap_found_rows |
  cap_long_flag |
  cap_protocol_41 |
  cap_transactions |
  cap_secure_connection |
  cap_plugin_auth |
  cap_plugin_auth_lenenc_client_data |
  cap_deprecate_eof

///|
pub let charset_utf8mb4_general_ci : Byte = b'\x2d' // 45 (compatible with both MySQL 5.7 and 8.0)

///|
pub let com_quit : Byte = b'\x01'

///|
pub let com_query : Byte = b'\x03'

///|
pub let com_ping : Byte = b'\x0e'

///|
pub let com_stmt_prepare : Byte = b'\x16'

///|
pub let com_stmt_execute : Byte = b'\x17'

///|
pub let com_stmt_close : Byte = b'\x19'

///|
pub let field_type_decimal : Byte = b'\x00'

///|
pub let field_type_tiny : Byte = b'\x01'

///|
pub let field_type_short : Byte = b'\x02'

///|
pub let field_type_long : Byte = b'\x03'

///|
pub let field_type_float : Byte = b'\x04'

///|
pub let field_type_double : Byte = b'\x05'

///|
pub let field_type_null : Byte = b'\x06'

///|
pub let field_type_timestamp : Byte = b'\x07'

///|
pub let field_type_longlong : Byte = b'\x08'

///|
pub let field_type_int24 : Byte = b'\x09'

///|
pub let field_type_date : Byte = b'\x0a'

///|
pub let field_type_time : Byte = b'\x0b'

///|
pub let field_type_datetime : Byte = b'\x0c'

///|
pub let field_type_year : Byte = b'\x0d'

///|
pub let field_type_varchar : Byte = b'\x0f'

///|
pub let field_type_bit : Byte = b'\x10'

///|
pub let field_type_json : Byte = b'\xf5'

///|
pub let field_type_newdecimal : Byte = b'\xf6'

///|
pub let field_type_tiny_blob : Byte = b'\xf9'

///|
pub let field_type_medium_blob : Byte = b'\xfa'

///|
pub let field_type_long_blob : Byte = b'\xfb'

///|
pub let field_type_blob : Byte = b'\xfc'

///|
pub let field_type_var_string : Byte = b'\xfd'

///|
pub let field_type_string : Byte = b'\xfe'

///|
pub let col_flag_unsigned : UInt32 = 0x0020U

///|
pub let col_flag_binary : UInt32 = 0x0080U

///|
pub let max_packet_payload : Int32 = 0xFFFFFF // 16,777,215 bytes

///|
fn write_u16_le(buf : Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xFFU).to_byte())
  buf.write_byte(((v >> 8) & 0xFFU).to_byte())
}

///|
fn write_u24_le(buf : Buffer, v : Int32) -> Unit {
  buf.write_byte((v & 0xFF).to_byte())
  buf.write_byte(((v >> 8) & 0xFF).to_byte())
  buf.write_byte(((v >> 16) & 0xFF).to_byte())
}

///|
fn write_u32_le(buf : Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xFFU).to_byte())
  buf.write_byte(((v >> 8) & 0xFFU).to_byte())
  buf.write_byte(((v >> 16) & 0xFFU).to_byte())
  buf.write_byte(((v >> 24) & 0xFFU).to_byte())
}

///|
fn write_u64_le(buf : Buffer, v : UInt64) -> Unit {
  for i in 0..<8 {
    buf.write_byte(((v >> (i * 8)) & 0xFFUL).to_byte())
  }
}

///|
fn write_lenenc_int(buf : Buffer, v : UInt64) -> Unit {
  if v < 251UL {
    buf.write_byte(v.to_byte())
  } else if v < 0x10000UL {
    buf.write_byte(b'\xfc')
    write_u16_le(buf, v.to_uint())
  } else if v < 0x1000000UL {
    buf.write_byte(b'\xfd')
    write_u24_le(buf, v.to_int())
  } else {
    buf.write_byte(b'\xfe')
    write_u64_le(buf, v)
  }
}

///|
fn write_lenenc_bytes(buf : Buffer, data : BytesView) -> Unit {
  write_lenenc_int(buf, data.length().to_uint64())
  buf.write_bytesview(data)
}

///|
fn read_u16_le(b : Bytes, pos : Int32) -> UInt32 raise @codec.DataError {
  if pos + 2 > b.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL uint16")
  }
  b[pos].to_uint() | (b[pos + 1].to_uint() << 8)
}

///|
fn read_u24_le(b : Bytes, pos : Int32) -> Int32 raise @codec.DataError {
  if pos + 3 > b.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL uint24")
  }
  b[pos].to_int() | (b[pos + 1].to_int() << 8) | (b[pos + 2].to_int() << 16)
}

///|
fn read_u32_le(b : Bytes, pos : Int32) -> UInt32 raise @codec.DataError {
  if pos + 4 > b.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL uint32")
  }
  b[pos].to_uint() |
  (b[pos + 1].to_uint() << 8) |
  (b[pos + 2].to_uint() << 16) |
  (b[pos + 3].to_uint() << 24)
}

///|
fn read_u64_le(b : Bytes, pos : Int32) -> UInt64 raise @codec.DataError {
  if pos + 8 > b.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL uint64")
  }
  let mut acc = 0UL
  for i in 0..<8 {
    acc = acc | (b[pos + i].to_uint64() << (i * 8))
  }
  acc
}

///|
fn read_lenenc_int(
  b : Bytes,
  pos : Int32,
) -> (UInt64, Int32) raise @codec.DataError {
  if pos >= b.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL lenenc int")
  }
  let first = b[pos].to_int()
  if first < 0xFB {
    (first.to_uint64(), pos + 1)
  } else if first == 0xFC {
    (read_u16_le(b, pos + 1).to_uint64(), pos + 3)
  } else if first == 0xFD {
    (read_u24_le(b, pos + 1).to_uint64(), pos + 4)
  } else if first == 0xFE {
    (read_u64_le(b, pos + 1), pos + 9)
  } else {
    raise @codec.DataError::ProtocolError(
      "unexpected MySQL lenenc prefix 0x\{first}",
    )
  }
}

///|
fn read_lenenc_bytes(
  b : Bytes,
  pos : Int32,
) -> (Bytes, Int32) raise @codec.DataError {
  let (len64, next_pos) = read_lenenc_int(b, pos)
  let remaining = (b.length() - next_pos).to_uint64()
  if len64 > remaining {
    raise @codec.DataError::ProtocolError("truncated MySQL lenenc string")
  }
  let len = len64.to_int()
  (b[next_pos:next_pos + len].to_owned(), next_pos + len)
}

///|
fn read_nul_string(
  b : Bytes,
  pos : Int32,
) -> (String, Int32) raise @codec.DataError {
  let mut end = pos
  while end < b.length() && b[end] != b'\x00' {
    end += 1
  }
  if end >= b.length() {
    raise @codec.DataError::ProtocolError("unterminated MySQL NUL string")
  }
  let text = @utf8.decode_lossy(b[pos:end])
  (text, end + 1)
}

///|
fn read_eof_string(b : Bytes, pos : Int32) -> String {
  if pos >= b.length() {
    ""
  } else {
    @utf8.decode_lossy(b[pos:b.length()])
  }
}

///|
/// Wraps a logical MySQL payload into one or more wire packets (automatically splitting >= 16MiB-1 payloads).
/// Returns `(encoded_wire_bytes, next_seq_id)`.
pub fn encode_packet(payload : Bytes, seq_id : Byte) -> (Bytes, Byte) {
  let total = payload.length()
  let out = Buffer(capacity=total + 8)
  let mut seq = seq_id.to_int()
  let mut offset = 0
  if total == 0 {
    write_u24_le(out, 0)
    out.write_byte((seq & 0xFF).to_byte())
    seq = (seq + 1) & 0xFF
    return (out.to_bytes(), seq.to_byte())
  }
  while offset < total {
    let remaining = total - offset
    let chunk_len = if remaining > max_packet_payload {
      max_packet_payload
    } else {
      remaining
    }
    write_u24_le(out, chunk_len)
    out.write_byte((seq & 0xFF).to_byte())
    seq = (seq + 1) & 0xFF
    out.write_bytesview(payload[offset:offset + chunk_len])
    offset += chunk_len
    if chunk_len == max_packet_payload && offset == total {
      // Exact multiple of 0xFFFFFF requires a terminating zero-length packet
      write_u24_le(out, 0)
      out.write_byte((seq & 0xFF).to_byte())
      seq = (seq + 1) & 0xFF
    }
  }
  (out.to_bytes(), seq.to_byte())
}

///|
/// Default upper bound for multi-packet reassembly (64 MiB).
pub let default_max_assembled_packet_bytes : Int32 = 64 * 1024 * 1024

///|
/// Streaming MySQL wire packet decoder supporting fragmented reads and >16MiB multi-packet reassembly.
pub struct MysqlPacketDecoder {
  priv mut buf : Bytes
  priv mut read_pos : Int32
  priv assembled : Buffer
  priv mut assembling : Bool
  priv max_assembled_bytes : Int32
}

///|
pub fn MysqlPacketDecoder::MysqlPacketDecoder(
  max_assembled_bytes~ : Int32 = default_max_assembled_packet_bytes,
) -> MysqlPacketDecoder {
  {
    buf: b"",
    read_pos: 0,
    assembled: Buffer(),
    assembling: false,
    max_assembled_bytes,
  }
}

///|
pub fn MysqlPacketDecoder::feed(
  self : MysqlPacketDecoder,
  chunk : BytesView,
) -> Unit {
  if chunk.is_empty() {
    return
  }
  let unread = self.buf.length() - self.read_pos
  let next = Buffer(capacity=unread + chunk.length())
  if unread > 0 {
    next.write_bytesview(self.buf[self.read_pos:self.buf.length()])
  }
  next.write_bytesview(chunk)
  self.buf = next.to_bytes()
  self.read_pos = 0
}

///|
/// Returns the next complete logical `(payload, last_sequence_id)` packet if available.
pub fn MysqlPacketDecoder::next_packet(
  self : MysqlPacketDecoder,
) -> (Bytes, Byte)? raise @codec.DataError {
  for ;; {
    let available = self.buf.length() - self.read_pos
    if available < 4 {
      return None
    }
    let p = self.read_pos
    let pkt_len = self.buf[p].to_int() |
      (self.buf[p + 1].to_int() << 8) |
      (self.buf[p + 2].to_int() << 16)
    let seq = self.buf[p + 3]
    if available < 4 + pkt_len {
      return None
    }
    let body_start = p + 4
    let body_end = body_start + pkt_len
    let body = self.buf[body_start:body_end].to_owned()
    self.read_pos = body_end
    if self.read_pos == self.buf.length() {
      self.buf = b""
      self.read_pos = 0
    } else if self.read_pos > 65536 {
      self.buf = self.buf[self.read_pos:self.buf.length()].to_owned()
      self.read_pos = 0
    }
    if pkt_len == max_packet_payload {
      let projected = self.assembled.length().to_int64() + pkt_len.to_int64()
      if self.max_assembled_bytes > 0 &&
        projected > self.max_assembled_bytes.to_int64() {
        self.assembled.reset()
        self.assembling = false
        raise @codec.DataError::ProtocolError(
          "MySQL reassembled packet exceeds maximum allowed size (\{self.max_assembled_bytes} bytes)",
        )
      }
      self.assembling = true
      self.assembled.write_bytesview(body[:])
      continue
    }
    if self.assembling {
      let projected = self.assembled.length().to_int64() + pkt_len.to_int64()
      if self.max_assembled_bytes > 0 &&
        projected > self.max_assembled_bytes.to_int64() {
        self.assembled.reset()
        self.assembling = false
        raise @codec.DataError::ProtocolError(
          "MySQL reassembled packet exceeds maximum allowed size (\{self.max_assembled_bytes} bytes)",
        )
      }
      self.assembled.write_bytesview(body[:])
      let full = self.assembled.to_bytes()
      self.assembled.reset()
      self.assembling = false
      return Some((full, seq))
    }
    return Some((body, seq))
  }
}

///|
/// Parsed MySQL Initial Handshake Packet (protocol v10).
#derive(Debug, Eq)
pub(all) struct HandshakeV10 {
  protocol_version : Byte
  server_version : String
  connection_id : UInt32
  scramble : Bytes
  capability_flags : UInt32
  character_set : Byte
  status_flags : UInt32
  auth_plugin_name : String
}

///|
pub fn parse_handshake_v10(
  payload : Bytes,
) -> HandshakeV10 raise @codec.DataError {
  if payload.is_empty() {
    raise @codec.DataError::ProtocolError("empty MySQL handshake packet")
  }
  if payload[0] == b'\xff' {
    let err = parse_err_packet(payload)
    raise map_mysql_error(err)
  }
  let protocol_version = payload[0]
  if protocol_version != b'\x0a' {
    raise @codec.DataError::ProtocolError(
      "unsupported MySQL handshake protocol version \{protocol_version.to_int()}",
    )
  }
  let (server_version, pos1) = read_nul_string(payload, 1)
  let connection_id = read_u32_le(payload, pos1)
  let pos2 = pos1 + 4
  if pos2 + 8 + 1 + 2 > payload.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL handshake v10")
  }
  let scramble_buf = Buffer(capacity=20)
  scramble_buf.write_bytesview(payload[pos2:pos2 + 8])
  // Skip filler byte (0x00) at pos2 + 8
  let cap_low = read_u16_le(payload, pos2 + 9)
  let mut pos = pos2 + 11
  let mut character_set = charset_utf8mb4_general_ci
  let mut status_flags = 0U
  let mut cap_high = 0U
  let mut auth_data_len = 0
  let mut auth_plugin_name = "mysql_native_password"
  if pos < payload.length() {
    if pos + 16 > payload.length() {
      raise @codec.DataError::ProtocolError(
        "truncated MySQL extended handshake v10",
      )
    }
    character_set = payload[pos]
    status_flags = read_u16_le(payload, pos + 1)
    cap_high = read_u16_le(payload, pos + 3)
    auth_data_len = payload[pos + 5].to_int()
    pos += 16 // charset(1) + status(2) + cap_high(2) + auth_len(1) + reserved(10)
    let caps = cap_low | (cap_high << 16)
    if (caps & cap_secure_connection) != 0U {
      let part2_len = if auth_data_len > 8 {
        let n = auth_data_len - 8
        if n > 13 {
          n
        } else {
          13
        }
      } else {
        13
      }
      let avail = payload.length() - pos
      let take = if part2_len < avail { part2_len } else { avail }
      // Strip trailing NUL byte from auth-plugin-data-part-2 if present
      let data_take = if take > 0 && payload[pos + take - 1] == b'\x00' {
        take - 1
      } else {
        take
      }
      if data_take > 0 {
        scramble_buf.write_bytesview(payload[pos:pos + data_take])
      }
      pos += take
    }
    if (caps & cap_plugin_auth) != 0U && pos < payload.length() {
      let mut end = pos
      while end < payload.length() && payload[end] != b'\x00' {
        end += 1
      }
      auth_plugin_name = @utf8.decode_lossy(payload[pos:end])
    }
  }
  {
    protocol_version,
    server_version,
    connection_id,
    scramble: scramble_buf.to_bytes(),
    capability_flags: cap_low | (cap_high << 16),
    character_set,
    status_flags,
    auth_plugin_name,
  }
}

///|
/// Encodes the 32-byte MySQL `SSLRequest` packet sent before upgrading TCP to TLS.
pub fn encode_ssl_request(
  capabilities~ : UInt32 = default_client_capabilities | cap_ssl,
  max_packet_size~ : UInt32 = 0x01000000U,
  charset~ : Byte = charset_utf8mb4_general_ci,
) -> Bytes {
  let buf = Buffer(capacity=32)
  write_u32_le(buf, capabilities | cap_ssl)
  write_u32_le(buf, max_packet_size)
  buf.write_byte(charset)
  for _ in 0..<23 {
    buf.write_byte(b'\x00')
  }
  buf.to_bytes()
}

///|
/// Encodes MySQL `HandshakeResponse41` payload.
pub fn encode_handshake_response41(
  user~ : String,
  auth_response~ : Bytes,
  database~ : String = "",
  auth_plugin~ : String = "mysql_native_password",
  capabilities~ : UInt32 = default_client_capabilities,
  max_packet_size~ : UInt32 = 0x01000000U,
  charset~ : Byte = charset_utf8mb4_general_ci,
) -> Bytes {
  let mut caps = capabilities
  if !database.is_empty() {
    caps = caps | cap_connect_with_db
  } else {
    caps = caps & cap_connect_with_db.lnot()
  }
  let buf = Buffer(capacity=128)
  write_u32_le(buf, caps)
  write_u32_le(buf, max_packet_size)
  buf.write_byte(charset)
  for _ in 0..<23 {
    buf.write_byte(b'\x00')
  }
  buf.write_bytesview(@utf8.encode(user)[:])
  buf.write_byte(b'\x00')
  if (caps & cap_plugin_auth_lenenc_client_data) != 0U {
    write_lenenc_bytes(buf, auth_response[:])
  } else if (caps & cap_secure_connection) != 0U {
    buf.write_byte((auth_response.length() & 0xFF).to_byte())
    buf.write_bytesview(auth_response[:])
  } else {
    buf.write_bytesview(auth_response[:])
    buf.write_byte(b'\x00')
  }
  if (caps & cap_connect_with_db) != 0U {
    buf.write_bytesview(@utf8.encode(database)[:])
    buf.write_byte(b'\x00')
  }
  if (caps & cap_plugin_auth) != 0U && !auth_plugin.is_empty() {
    buf.write_bytesview(@utf8.encode(auth_plugin)[:])
    buf.write_byte(b'\x00')
  }
  buf.to_bytes()
}

///|
#derive(Debug, Eq)
pub(all) struct OkPacket {
  affected_rows : UInt64
  last_insert_id : UInt64
  status_flags : UInt32
  warnings : UInt32
  info : String
}

///|
#derive(Debug, Eq)
pub(all) struct ErrPacket {
  error_code : UInt32
  sql_state : String
  message : String
}

///|
#derive(Debug, Eq)
pub(all) struct EofPacket {
  warnings : UInt32
  status_flags : UInt32
}

///|
pub fn parse_ok_packet(payload : Bytes) -> OkPacket raise @codec.DataError {
  if payload.length() < 7 || (payload[0] != b'\x00' && payload[0] != b'\xfe') {
    raise @codec.DataError::ProtocolError("invalid MySQL OK packet")
  }
  let (affected_rows, pos1) = read_lenenc_int(payload, 1)
  let (last_insert_id, pos2) = read_lenenc_int(payload, pos1)
  let status_flags = read_u16_le(payload, pos2)
  let warnings = read_u16_le(payload, pos2 + 2)
  let info = read_eof_string(payload, pos2 + 4)
  { affected_rows, last_insert_id, status_flags, warnings, info, }
}

///|
pub fn parse_err_packet(payload : Bytes) -> ErrPacket raise @codec.DataError {
  if payload.length() < 3 || payload[0] != b'\xff' {
    raise @codec.DataError::ProtocolError("invalid MySQL ERR packet")
  }
  let error_code = read_u16_le(payload, 1)
  let (sql_state, msg_pos) = if payload.length() >= 9 && payload[3] == b'#' {
    (@utf8.decode_lossy(payload[4:9]), 9)
  } else {
    ("HY000", 3)
  }
  let message = read_eof_string(payload, msg_pos)
  { error_code, sql_state, message, }
}

///|
pub fn parse_eof_packet(payload : Bytes) -> EofPacket raise @codec.DataError {
  if payload.length() < 5 || payload[0] != b'\xfe' {
    raise @codec.DataError::ProtocolError("invalid MySQL EOF packet")
  }
  let warnings = read_u16_le(payload, 1)
  let status_flags = read_u16_le(payload, 3)
  { warnings, status_flags, }
}

///|
pub fn is_eof_packet(payload : Bytes) -> Bool {
  payload.length() >= 5 && payload.length() < 9 && payload[0] == b'\xfe'
}

///|
/// Determines whether a resultset row packet is an EOF / `CLIENT_DEPRECATE_EOF` OK terminator.
/// - Binary rows always begin with `0x00`, so any `0xFE` packet terminates the resultset.
/// - Text rows starting with `0xFE` represent an 8-byte lenenc string >= 16 MiB (`>= 0x1000009` bytes),
///   so when `deprecate_eof` is active, any `0xFE` packet shorter than `0xFFFFFF` bytes is a terminator
///   (supporting MySQL 8.0 / RDS / ProxySQL `info` and `SERVER_SESSION_STATE_CHANGED` tracking payloads).
pub fn is_resultset_terminator(
  payload : Bytes,
  deprecate_eof~ : Bool = true,
  is_binary~ : Bool = false,
) -> Bool {
  if payload.is_empty() || payload[0] != b'\xfe' {
    return false
  }
  if is_binary {
    payload.length() >= 5
  } else if deprecate_eof {
    payload.length() >= 5 && payload.length() < max_packet_payload
  } else {
    payload.length() >= 5 && payload.length() < 9
  }
}

///|
/// Maps common MySQL charset names to single-byte wire collation IDs.
pub fn charset_id_for_name(name : String) -> Byte {
  match name.to_lower() {
    "utf8mb4" | "utf8mb4_general_ci" => b'\x2d' // 45
    "utf8mb4_0900_ai_ci" => b'\xff' // 255
    "utf8mb4_unicode_ci" => b'\xe0' // 224
    "utf8mb4_bin" => b'\x2e' // 46
    "utf8" | "utf8mb3" | "utf8_general_ci" => b'\x21' // 33
    "utf8_bin" | "utf8mb3_bin" => b'\x53' // 83
    "latin1" | "latin1_swedish_ci" => b'\x08' // 8
    "ascii" | "ascii_general_ci" => b'\x0b' // 11
    "binary" => b'\x3f' // 63
    _ => charset_utf8mb4_general_ci
  }
}

///|
/// Maps MySQL server error numbers & SQLSTATEs to canonical `@codec.DataError` variants.
pub fn map_mysql_error(err : ErrPacket) -> @codec.DataError {
  let code = err.error_code
  let detail = "[\{err.sql_state}/\{code}] \{err.message}"
  if code == 1062U {
    @codec.DataError::UniqueViolation(constraint="mysql_unique", detail~)
  } else if code == 1451U || code == 1452U {
    @codec.DataError::ForeignKeyViolation(constraint="mysql_fk", detail~)
  } else if code == 1213U || code == 1205U {
    @codec.DataError::SerializationFailure(detail~)
  } else if code == 1048U ||
    code == 1406U ||
    code == 1264U ||
    code == 1364U ||
    code == 3819U {
    @codec.DataError::ConstraintViolation(
      constraint="mysql_constraint",
      detail~,
    )
  } else if code == 1045U || code == 1044U || code == 1698U {
    @codec.DataError::AuthFailed(detail)
  } else {
    @codec.DataError::BackendError(code="MYSQL_\{code}", message=detail)
  }
}

///|
/// Parsed MySQL `ColumnDefinition41` packet.
#derive(Debug, Eq)
pub(all) struct ColumnDefPacket {
  schema : String
  table : String
  org_table : String
  name : String
  org_name : String
  charset : UInt32
  column_length : UInt32
  column_type : Byte
  flags : UInt32
  decimals : Byte
}

///|
pub fn parse_column_def(
  payload : Bytes,
) -> ColumnDefPacket raise @codec.DataError {
  let (_, p1) = read_lenenc_bytes(payload, 0) // catalog ("def")
  let (schema_b, p2) = read_lenenc_bytes(payload, p1)
  let (table_b, p3) = read_lenenc_bytes(payload, p2)
  let (org_table_b, p4) = read_lenenc_bytes(payload, p3)
  let (name_b, p5) = read_lenenc_bytes(payload, p4)
  let (org_name_b, p6) = read_lenenc_bytes(payload, p5)
  let (fixed_len, p7) = read_lenenc_int(payload, p6)
  if fixed_len < 12UL || p7 + 12 > payload.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL ColumnDefinition41")
  }
  let charset = read_u16_le(payload, p7)
  let column_length = read_u32_le(payload, p7 + 2)
  let column_type = payload[p7 + 6]
  let flags = read_u16_le(payload, p7 + 7)
  let decimals = payload[p7 + 9]
  {
    schema: @utf8.decode_lossy(schema_b[:]),
    table: @utf8.decode_lossy(table_b[:]),
    org_table: @utf8.decode_lossy(org_table_b[:]),
    name: @utf8.decode_lossy(name_b[:]),
    org_name: @utf8.decode_lossy(org_name_b[:]),
    charset,
    column_length,
    column_type,
    flags,
    decimals,
  }
}

///|
/// Encodes `COM_QUERY` payload.
pub fn encode_com_query(sql : String) -> Bytes {
  let sql_bytes = @utf8.encode(sql)
  let buf = Buffer(capacity=1 + sql_bytes.length())
  buf.write_byte(com_query)
  buf.write_bytesview(sql_bytes[:])
  buf.to_bytes()
}

///|
/// Encodes `COM_PING` payload.
pub fn encode_com_ping() -> Bytes {
  b"\x0e"
}

///|
/// Encodes `COM_QUIT` payload.
pub fn encode_com_quit() -> Bytes {
  b"\x01"
}

///|
/// Encodes `COM_STMT_PREPARE` payload.
pub fn encode_com_stmt_prepare(sql : String) -> Bytes {
  let sql_bytes = @utf8.encode(sql)
  let buf = Buffer(capacity=1 + sql_bytes.length())
  buf.write_byte(com_stmt_prepare)
  buf.write_bytesview(sql_bytes[:])
  buf.to_bytes()
}

///|
/// Encodes `COM_STMT_CLOSE` payload (server sends no response).
pub fn encode_com_stmt_close(stmt_id : UInt32) -> Bytes {
  let buf = Buffer(capacity=5)
  buf.write_byte(com_stmt_close)
  write_u32_le(buf, stmt_id)
  buf.to_bytes()
}

///|
#derive(Debug, Eq)
pub(all) struct StmtPrepareOk {
  stmt_id : UInt32
  num_columns : Int32
  num_params : Int32
  warning_count : Int32
}

///|
pub fn parse_stmt_prepare_ok(
  payload : Bytes,
) -> StmtPrepareOk raise @codec.DataError {
  if payload.length() < 12 || payload[0] != b'\x00' {
    raise @codec.DataError::ProtocolError("invalid COM_STMT_PREPARE_OK packet")
  }
  let stmt_id = read_u32_le(payload, 1)
  let num_columns = read_u16_le(payload, 5).reinterpret_as_int()
  let num_params = read_u16_le(payload, 7).reinterpret_as_int()
  // byte 9 is reserved filler (0x00)
  let warning_count = read_u16_le(payload, 10).reinterpret_as_int()
  { stmt_id, num_columns, num_params, warning_count, }
}

///|
/// Encodes `COM_STMT_EXECUTE` payload with binary parameter binding.
pub fn encode_com_stmt_execute(
  stmt_id : UInt32,
  params : Array[@orm_schema.SqlValue],
) -> Bytes {
  let buf = Buffer(capacity=32 + params.length() * 12)
  buf.write_byte(com_stmt_execute)
  write_u32_le(buf, stmt_id)
  buf.write_byte(b'\x00') // flags: CURSOR_TYPE_NO_CURSOR
  write_u32_le(buf, 1U) // iteration_count = 1
  if !params.is_empty() {
    let bitmap_len = (params.length() + 7) / 8
    let bitmap : FixedArray[Byte] = FixedArray::make(bitmap_len, b'\x00')
    for i in 0..<params.length() {
      match params[i] {
        @orm_schema.SqlValue::Null => {
          let byte_pos = i / 8
          let bit_pos = i % 8
          bitmap[byte_pos] = (bitmap[byte_pos].to_int() | (1 << bit_pos)).to_byte()
        }
        _ => ()
      }
    }
    for i in 0..<bitmap_len {
      buf.write_byte(bitmap[i])
    }
    buf.write_byte(b'\x01') // new_params_bound_flag = 1
    // Parameter types (2 bytes each: field_type + unsigned_flag)
    for p in params {
      match p {
        @orm_schema.SqlValue::Null => {
          buf.write_byte(field_type_null)
          buf.write_byte(b'\x00')
        }
        @orm_schema.SqlValue::Bool(_) => {
          buf.write_byte(field_type_tiny)
          buf.write_byte(b'\x00')
        }
        @orm_schema.SqlValue::Int32(_) => {
          buf.write_byte(field_type_long)
          buf.write_byte(b'\x00')
        }
        @orm_schema.SqlValue::Int64(_) => {
          buf.write_byte(field_type_longlong)
          buf.write_byte(b'\x00')
        }
        @orm_schema.SqlValue::Double(_) => {
          buf.write_byte(field_type_double)
          buf.write_byte(b'\x00')
        }
        @orm_schema.SqlValue::Text(_) | @orm_schema.SqlValue::Json(_) => {
          buf.write_byte(field_type_var_string)
          buf.write_byte(b'\x00')
        }
        @orm_schema.SqlValue::Bytes(_) => {
          buf.write_byte(field_type_blob)
          buf.write_byte(b'\x00')
        }
      }
    }
    // Parameter values (skipping NULL entries)
    for p in params {
      match p {
        @orm_schema.SqlValue::Null => ()
        @orm_schema.SqlValue::Bool(v) =>
          buf.write_byte(if v { b'\x01' } else { b'\x00' })
        @orm_schema.SqlValue::Int32(v) =>
          write_u32_le(buf, v.reinterpret_as_uint())
        @orm_schema.SqlValue::Int64(v) =>
          write_u64_le(buf, v.reinterpret_as_uint64())
        @orm_schema.SqlValue::Double(v) =>
          write_u64_le(buf, v.reinterpret_as_uint64())
        @orm_schema.SqlValue::Text(s) =>
          write_lenenc_bytes(buf, @utf8.encode(s)[:])
        @orm_schema.SqlValue::Json(j) =>
          write_lenenc_bytes(buf, @utf8.encode(j.stringify())[:])
        @orm_schema.SqlValue::Bytes(b) => write_lenenc_bytes(buf, b[:])
      }
    }
  }
  buf.to_bytes()
}

///|
fn is_binary_blob_col(col : ColumnDefPacket) -> Bool {
  col.charset == 63U &&
  (
    col.column_type == field_type_tiny_blob ||
    col.column_type == field_type_medium_blob ||
    col.column_type == field_type_long_blob ||
    col.column_type == field_type_blob ||
    col.column_type == field_type_var_string ||
    col.column_type == field_type_string ||
    col.column_type == field_type_bit
  )
}

///|
fn decode_text_cell(raw : Bytes, col : ColumnDefPacket) -> @orm_schema.SqlValue {
  if is_binary_blob_col(col) {
    return @orm_schema.SqlValue::Bytes(raw)
  }
  let s = @utf8.decode_lossy(raw[:])
  let t = col.column_type
  if t == field_type_tiny && col.column_length == 1U {
    if s == "1" {
      @orm_schema.SqlValue::Bool(true)
    } else if s == "0" {
      @orm_schema.SqlValue::Bool(false)
    } else {
      match (Some(@string.parse_int(s)) catch { _ => None }) {
        Some(v) => @orm_schema.SqlValue::Int32(v)
        None => @orm_schema.SqlValue::Text(s)
      }
    }
  } else if t == field_type_tiny ||
    t == field_type_short ||
    t == field_type_int24 ||
    t == field_type_year {
    match (Some(@string.parse_int(s)) catch { _ => None }) {
      Some(v) => @orm_schema.SqlValue::Int32(v)
      None => @orm_schema.SqlValue::Text(s)
    }
  } else if t == field_type_long {
    if (col.flags & col_flag_unsigned) != 0U {
      match (Some(@string.parse_int64(s)) catch { _ => None }) {
        Some(v) => @orm_schema.SqlValue::Int64(v)
        None => @orm_schema.SqlValue::Text(s)
      }
    } else {
      match (Some(@string.parse_int(s)) catch { _ => None }) {
        Some(v) => @orm_schema.SqlValue::Int32(v)
        None => @orm_schema.SqlValue::Text(s)
      }
    }
  } else if t == field_type_longlong {
    match (Some(@string.parse_int64(s)) catch { _ => None }) {
      Some(v) => @orm_schema.SqlValue::Int64(v)
      None => @orm_schema.SqlValue::Text(s)
    }
  } else if t == field_type_float || t == field_type_double {
    match (Some(@string.parse_double(s)) catch { _ => None }) {
      Some(v) => @orm_schema.SqlValue::Double(v)
      None => @orm_schema.SqlValue::Text(s)
    }
  } else if t == field_type_json {
    match (Some(@json.parse(s)) catch { _ => None }) {
      Some(j) => @orm_schema.SqlValue::Json(j)
      None => @orm_schema.SqlValue::Text(s)
    }
  } else {
    @orm_schema.SqlValue::Text(s)
  }
}

///|
/// Decodes a MySQL text protocol resultset row (`COM_QUERY`).
pub fn decode_text_row(
  payload : Bytes,
  cols : Array[ColumnDefPacket],
) -> Array[@orm_schema.SqlValue] raise @codec.DataError {
  let out : Array[@orm_schema.SqlValue] = Array(capacity=cols.length())
  let mut pos = 0
  for col in cols {
    if pos >= payload.length() {
      raise @codec.DataError::ProtocolError("truncated MySQL text row")
    }
    if payload[pos] == b'\xfb' {
      out.push(@orm_schema.SqlValue::Null)
      pos += 1
    } else {
      let (cell, next_pos) = read_lenenc_bytes(payload, pos)
      out.push(decode_text_cell(cell, col))
      pos = next_pos
    }
  }
  out
}

///|
fn pad2(n : Int32) -> String {
  if n < 10 {
    "0\{n}"
  } else {
    n.to_string()
  }
}

///|
fn pad4(n : Int32) -> String {
  if n < 10 {
    "000\{n}"
  } else if n < 100 {
    "00\{n}"
  } else if n < 1000 {
    "0\{n}"
  } else {
    n.to_string()
  }
}

///|
fn pad6(n : Int32) -> String {
  let s = n.to_string()
  let sb = StringBuilder(capacity=6)
  for _ in 0..<(6 - s.length()) {
    sb.write_char('0')
  }
  sb.write_string(s)
  sb.to_string()
}

///|
fn decode_binary_datetime(
  b : Bytes,
  pos : Int32,
  is_date~ : Bool = false,
) -> (String, Int32) raise @codec.DataError {
  if pos >= b.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL binary datetime")
  }
  let len = b[pos].to_int()
  let p = pos + 1
  if p + len > b.length() {
    raise @codec.DataError::ProtocolError(
      "truncated MySQL binary datetime body",
    )
  }
  if len == 0 {
    return (if is_date { "0000-00-00" } else { "0000-00-00 00:00:00" }, p)
  }
  if len != 4 && len != 7 && len != 11 {
    raise @codec.DataError::ProtocolError(
      "invalid MySQL binary datetime length: \{len}",
    )
  }
  let year = read_u16_le(b, p).reinterpret_as_int()
  let month = b[p + 2].to_int()
  let day = b[p + 3].to_int()
  if len == 4 {
    return (
      if is_date {
        "\{pad4(year)}-\{pad2(month)}-\{pad2(day)}"
      } else {
        "\{pad4(year)}-\{pad2(month)}-\{pad2(day)} 00:00:00"
      },
      p + 4,
    )
  }
  let hour = b[p + 4].to_int()
  let minute = b[p + 5].to_int()
  let second = b[p + 6].to_int()
  if len == 7 {
    return (
      "\{pad4(year)}-\{pad2(month)}-\{pad2(day)} \{pad2(hour)}:\{pad2(minute)}:\{pad2(second)}",
      p + 7,
    )
  }
  let micro = read_u32_le(b, p + 7).reinterpret_as_int()
  (
    "\{pad4(year)}-\{pad2(month)}-\{pad2(day)} \{pad2(hour)}:\{pad2(minute)}:\{pad2(second)}.\{pad6(micro)}",
    p + 11,
  )
}

///|
fn decode_binary_time(
  b : Bytes,
  pos : Int32,
) -> (String, Int32) raise @codec.DataError {
  if pos >= b.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL binary time")
  }
  let len = b[pos].to_int()
  let p = pos + 1
  if p + len > b.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL binary time body")
  }
  if len == 0 {
    return ("00:00:00", p)
  }
  if len != 8 && len != 12 {
    raise @codec.DataError::ProtocolError(
      "invalid MySQL binary time length: \{len}",
    )
  }
  let is_neg = b[p] != b'\x00'
  let days = read_u32_le(b, p + 1).reinterpret_as_int()
  let hours = days * 24 + b[p + 5].to_int()
  let mins = b[p + 6].to_int()
  let secs = b[p + 7].to_int()
  let sign = if is_neg { "-" } else { "" }
  if len == 8 {
    ("\{sign}\{pad2(hours)}:\{pad2(mins)}:\{pad2(secs)}", p + 8)
  } else {
    let micro = read_u32_le(b, p + 8).reinterpret_as_int()
    ("\{sign}\{pad2(hours)}:\{pad2(mins)}:\{pad2(secs)}.\{pad6(micro)}", p + 12)
  }
}

///|
/// Decodes a MySQL binary protocol resultset row (`COM_STMT_EXECUTE`).
pub fn decode_binary_row(
  payload : Bytes,
  cols : Array[ColumnDefPacket],
) -> Array[@orm_schema.SqlValue] raise @codec.DataError {
  if payload.is_empty() || payload[0] != b'\x00' {
    raise @codec.DataError::ProtocolError("invalid MySQL binary row header")
  }
  let bitmap_len = (cols.length() + 7 + 2) / 8
  if 1 + bitmap_len > payload.length() {
    raise @codec.DataError::ProtocolError("truncated MySQL binary row bitmap")
  }
  let mut pos = 1 + bitmap_len
  let out : Array[@orm_schema.SqlValue] = Array(capacity=cols.length())
  for i in 0..<cols.length() {
    let bit_idx = i + 2
    let is_null = (payload[1 + bit_idx / 8].to_int() & (1 << (bit_idx % 8))) !=
      0
    if is_null {
      out.push(@orm_schema.SqlValue::Null)
      continue
    }
    let col = cols[i]
    let t = col.column_type
    let is_unsigned = (col.flags & col_flag_unsigned) != 0U
    if t == field_type_tiny {
      if pos + 1 > payload.length() {
        raise @codec.DataError::ProtocolError("truncated MySQL TINY")
      }
      let raw = payload[pos].to_int()
      pos += 1
      if col.column_length == 1U && (raw == 0 || raw == 1) {
        out.push(@orm_schema.SqlValue::Bool(raw == 1))
      } else if is_unsigned {
        out.push(@orm_schema.SqlValue::Int32(raw))
      } else {
        let signed = if raw >= 128 { raw - 256 } else { raw }
        out.push(@orm_schema.SqlValue::Int32(signed))
      }
    } else if t == field_type_short || t == field_type_year {
      let u = read_u16_le(payload, pos).reinterpret_as_int()
      pos += 2
      if is_unsigned || t == field_type_year {
        out.push(@orm_schema.SqlValue::Int32(u))
      } else {
        let signed = if u >= 32768 { u - 65536 } else { u }
        out.push(@orm_schema.SqlValue::Int32(signed))
      }
    } else if t == field_type_long || t == field_type_int24 {
      let u = read_u32_le(payload, pos)
      pos += 4
      if is_unsigned && t == field_type_long {
        out.push(
          @orm_schema.SqlValue::Int64(u.to_uint64().reinterpret_as_int64()),
        )
      } else {
        out.push(@orm_schema.SqlValue::Int32(u.reinterpret_as_int()))
      }
    } else if t == field_type_longlong {
      let u = read_u64_le(payload, pos)
      pos += 8
      if is_unsigned && u > 9223372036854775807UL {
        out.push(@orm_schema.SqlValue::Text(u.to_string()))
      } else {
        out.push(@orm_schema.SqlValue::Int64(u.reinterpret_as_int64()))
      }
    } else if t == field_type_float {
      let bits = read_u32_le(payload, pos)
      pos += 4
      let f = Float::reinterpret_from_uint(bits)
      out.push(@orm_schema.SqlValue::Double(f.to_double()))
    } else if t == field_type_double {
      let bits = read_u64_le(payload, pos)
      pos += 8
      out.push(@orm_schema.SqlValue::Double(bits.reinterpret_as_double()))
    } else if t == field_type_date ||
      t == field_type_datetime ||
      t == field_type_timestamp {
      let (ts, next_pos) = decode_binary_datetime(
        payload,
        pos,
        is_date=t == field_type_date,
      )
      pos = next_pos
      out.push(@orm_schema.SqlValue::Text(ts))
    } else if t == field_type_time {
      let (ts, next_pos) = decode_binary_time(payload, pos)
      pos = next_pos
      out.push(@orm_schema.SqlValue::Text(ts))
    } else {
      let (cell, next_pos) = read_lenenc_bytes(payload, pos)
      pos = next_pos
      if t == field_type_json {
        let s = @utf8.decode_lossy(cell[:])
        match (Some(@json.parse(s)) catch { _ => None }) {
          Some(j) => out.push(@orm_schema.SqlValue::Json(j))
          None => out.push(@orm_schema.SqlValue::Text(s))
        }
      } else if is_binary_blob_col(col) {
        out.push(@orm_schema.SqlValue::Bytes(cell))
      } else {
        out.push(@orm_schema.SqlValue::Text(@utf8.decode_lossy(cell[:])))
      }
    }
  }
  out
}

///|
/// Decodes a UTF-8 byte slice lossily (helper for auth plugin names).
pub fn decode_utf8_lossy(b : BytesView) -> String {
  @utf8.decode_lossy(b)
}

///|
/// Encodes a UTF-8 string with a trailing NUL byte (used for TLS plaintext auth).
pub fn encode_utf8_nul(s : String) -> Bytes {
  let raw = @utf8.encode(s)
  let buf = Buffer(capacity=raw.length() + 1)
  buf.write_bytesview(raw[:])
  buf.write_byte(b'\x00')
  buf.to_bytes()
}

///|
/// Decodes the column count header of a resultset.
pub fn parse_resultset_column_count(
  payload : Bytes,
) -> Int32 raise @codec.DataError {
  let (count64, _) = read_lenenc_int(payload, 0)
  if count64 == 0UL || count64 > 65536UL {
    raise @codec.DataError::ProtocolError(
      "invalid MySQL resultset column count: \{count64}",
    )
  }
  count64.to_int()
}
