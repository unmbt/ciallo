///|
const EMPTY_SHA256_HEX : String = "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"

///|
const UNSIGNED_PAYLOAD : String = "UNSIGNED-PAYLOAD"

///|
/// Result of signing an HTTP request with AWS Signature Version 4 (`AWS4-HMAC-SHA256`).
#derive(Eq, Debug)
pub(all) struct SigV4Signature {
  authorization : String
  signature : String
  signed_headers : String
  canonical_request : String
  string_to_sign : String
  amz_date : String
  date_stamp : String
  payload_hash : String
}

///|
fn upper_hex_char(n : Int32) -> Char {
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
    10 => 'A'
    11 => 'B'
    12 => 'C'
    13 => 'D'
    14 => 'E'
    _ => 'F'
  }
}

///|
fn is_aws_unreserved(b : Byte) -> Bool {
  let c = b.to_int()
  (c >= 65 && c <= 90) || // A-Z
  (c >= 97 && c <= 122) || // a-z
  (c >= 48 && c <= 57) || // 0-9
  c == 45 || // -
  c == 95 || // _
  c == 46 || // .
  c == 126 // ~
}

///|
/// RFC 3986 URI-encoding required by AWS Signature Version 4 (UTF-8 bytes, uppercase `%XX`).
pub fn aws_uri_encode(
  input : StringView,
  encode_slash~ : Bool = true,
) -> String {
  let bytes = @utf8.encode(input)
  let sb = StringBuilder(capacity=bytes.length())
  for i in 0..<bytes.length() {
    let b = bytes[i]
    if is_aws_unreserved(b) || (!encode_slash && b == b'/') {
      sb.write_char(b.to_int().unsafe_to_char())
    } else {
      let v = b.to_int()
      sb.write_char('%')
      sb.write_char(upper_hex_char((v >> 4) & 0xF))
      sb.write_char(upper_hex_char(v & 0xF))
    }
  }
  sb.to_string()
}

///|
fn normalize_sigv4_header_value(raw : StringView) -> String {
  let trimmed = raw.trim()
  let sb = StringBuilder(capacity=trimmed.length())
  let mut in_space = false
  for ch in trimmed {
    if ch == ' ' || ch == '\t' {
      if !in_space {
        sb.write_char(' ')
        in_space = true
      }
    } else {
      sb.write_char(ch)
      in_space = false
    }
  }
  sb.to_string()
}

///|
fn compare_ascii_strings(a : String, b : String) -> Int32 {
  let la = a.length()
  let lb = b.length()
  let n = if la < lb { la } else { lb }
  for i in 0..<n {
    let ca = a.code_unit_at(i).to_int()
    let cb = b.code_unit_at(i).to_int()
    if ca != cb {
      return ca - cb
    }
  }
  la - lb
}

///|
fn pad_digits(v : Int32, width : Int32) -> String {
  let s = v.to_string()
  if s.length() >= width {
    return s
  }
  let sb = StringBuilder(capacity=width)
  for _ in 0..<(width - s.length()) {
    sb.write_char('0')
  }
  sb.write_string(s)
  sb.to_string()
}

///|
fn s3_floor_div64(a : Int64, b : Int64) -> Int64 {
  let q = a / b
  let r = a % b
  if r < 0L {
    q - 1L
  } else {
    q
  }
}

///|
fn s3_civil_from_days(z0 : Int64) -> (Int32, Int32, Int32) {
  let z = z0 + 719468L
  let era = if z >= 0L { z / 146097L } else { (z - 146096L) / 146097L }
  let doe = z - era * 146097L
  let yoe = (doe - doe / 1460L + doe / 36524L - doe / 146096L) / 365L
  let y = yoe + era * 400L
  let doy = doe - (365L * yoe + yoe / 4L - yoe / 100L)
  let mp = (5L * doy + 2L) / 153L
  let d = doy - (153L * mp + 2L) / 5L + 1L
  let m = if mp < 10L { mp + 3L } else { mp - 9L }
  let year = if m <= 2L { y + 1L } else { y }
  (year.to_int(), m.to_int(), d.to_int())
}

///|
fn s3_days_from_civil(y0 : Int32, m : Int32, d : Int32) -> Int64 {
  let y = (if m <= 2 { y0 - 1 } else { y0 }).to_int64()
  let era = if y >= 0L { y / 400L } else { (y - 399L) / 400L }
  let yoe = y - era * 400L
  let mp = (if m > 2 { m - 3 } else { m + 9 }).to_int64()
  let doy = (153L * mp + 2L) / 5L + d.to_int64() - 1L
  let doe = yoe * 365L + yoe / 4L - yoe / 100L + doy
  era * 146097L + doe - 719468L
}

///|
/// Formats UTC epoch milliseconds into `(amz_date, date_stamp)` e.g. `("20130524T000000Z", "20130524")`.
pub fn format_amz_date(epoch_ms : Int64) -> (String, String) {
  let total_sec = s3_floor_div64(epoch_ms, 1000L)
  let days = s3_floor_div64(total_sec, 86_400L)
  let sec_of_day = (total_sec - days * 86_400L).to_int()
  let (year, month, day) = s3_civil_from_days(days)
  let hour = sec_of_day / 3600
  let minute = sec_of_day % 3600 / 60
  let second = sec_of_day % 60
  let date_stamp = "\{pad_digits(year, 4)}\{pad_digits(month, 2)}\{pad_digits(day, 2)}"
  let amz_date = "\{date_stamp}T\{pad_digits(hour, 2)}\{pad_digits(minute, 2)}\{pad_digits(second, 2)}Z"
  (amz_date, date_stamp)
}

///|
fn parse_ascii_int64(s : StringView) -> Int64? {
  let trimmed = s.trim()
  if trimmed.is_empty() {
    return None
  }
  let mut val : Int64 = 0L
  for ch in trimmed {
    let c = ch.to_int()
    if c < 48 || c > 57 {
      return None
    }
    let digit = (c - 48).to_int64()
    if val > (9223372036854775807L - digit) / 10L {
      return None
    }
    val = val * 10L + digit
  }
  Some(val)
}

///|
fn parse_ascii_int32(s : StringView) -> Int32? {
  match parse_ascii_int64(s) {
    Some(v) if v <= 2147483647L => Some(v.to_int())
    _ => None
  }
}

///|
/// Parses an RFC 7231 IMF-fixdate (`"Fri, 24 May 2013 00:00:00 GMT"`) to UTC epoch milliseconds.
fn parse_http_date_ms(raw : StringView) -> Int64? {
  let s = raw.trim()
  let after_comma = match s.find(",") {
    Some(idx) => s[idx + 1:].trim()
    None => s
  }
  let parts : Array[String] = []
  for p in after_comma.split(" ") {
    let t = p.trim().to_owned()
    if !t.is_empty() {
      parts.push(t)
    }
  }
  // Expected: [DD, Mon, YYYY, HH:MM:SS, GMT]
  if parts.length() < 4 {
    return None
  }
  let day = match parse_ascii_int32(parts[0]) {
    Some(d) if d >= 1 && d <= 31 => d
    _ => return None
  }
  let month : Int32 = match parts[1].to_lower() {
    "jan" => 1
    "feb" => 2
    "mar" => 3
    "apr" => 4
    "may" => 5
    "jun" => 6
    "jul" => 7
    "aug" => 8
    "sep" => 9
    "oct" => 10
    "nov" => 11
    "dec" => 12
    _ => return None
  }
  let year = match parse_ascii_int32(parts[2]) {
    Some(y) if y >= 1970 && y <= 9999 => y
    _ => return None
  }
  let time_parts : Array[String] = []
  for tp in parts[3].split(":") {
    time_parts.push(tp.to_owned())
  }
  if time_parts.length() != 3 {
    return None
  }
  let hour = match parse_ascii_int32(time_parts[0]) {
    Some(h) if h >= 0 && h <= 23 => h
    _ => return None
  }
  let minute = match parse_ascii_int32(time_parts[1]) {
    Some(m) if m >= 0 && m <= 59 => m
    _ => return None
  }
  let second = match parse_ascii_int32(time_parts[2]) {
    Some(sec) if sec >= 0 && sec <= 60 => sec
    _ => return None
  }
  let days = s3_days_from_civil(year, month, day)
  let total_sec = days * 86_400L +
    hour.to_int64() * 3600L +
    minute.to_int64() * 60L +
    second.to_int64()
  Some(total_sec * 1000L)
}

///|
/// Pure MoonBit AWS Signature Version 4 (`AWS4-HMAC-SHA256`) request signer.
///
/// Works identically across Native, JS (Node/Bun/CF Workers), and Wasm using `unmbt/webstd/crypto`.
pub fn sign_aws_v4(
  meth~ : StringView,
  canonical_uri~ : StringView,
  query_params~ : Array[(String, String)] = [],
  headers~ : Array[(String, String)],
  payload_hash~ : StringView,
  access_key_id~ : StringView,
  secret_access_key~ : @config.Secret[String],
  region~ : StringView,
  service~ : StringView = "s3",
  amz_date~ : StringView,
) -> SigV4Signature {
  let uri = if canonical_uri.is_empty() {
    "/"
  } else {
    canonical_uri.to_owned()
  }
  let amz_date_str = amz_date.to_owned()
  let date_stamp = if amz_date_str.length() >= 8 {
    amz_date_str[:8].to_owned()
  } else {
    amz_date_str
  }

  // 1. Canonical query string (RFC 3986 encoded, sorted by key then value)
  let enc_query : Array[(String, String)] = Array(
    capacity=query_params.length(),
  )
  for pair in query_params {
    enc_query.push(
      (
        aws_uri_encode(pair.0, encode_slash=true),
        aws_uri_encode(pair.1, encode_slash=true),
      ),
    )
  }
  enc_query.sort_by((a, b) => {
    let c = compare_ascii_strings(a.0, b.0)
    if c != 0 {
      c
    } else {
      compare_ascii_strings(a.1, b.1)
    }
  })
  let qsb = StringBuilder()
  for i in 0..<enc_query.length() {
    if i > 0 {
      qsb.write_char('&')
    }
    qsb.write_string(enc_query[i].0)
    qsb.write_char('=')
    qsb.write_string(enc_query[i].1)
  }
  let canonical_query = qsb.to_string()

  // 2. Canonical headers & signed headers
  let grouped : Map[String, Array[String]] = Map([])
  let names : Array[String] = []
  for pair in headers {
    let name = pair.0.trim().to_owned().to_lower()
    if name.is_empty() {
      continue
    }
    let val = normalize_sigv4_header_value(pair.1)
    match grouped.get(name) {
      Some(vals) => vals.push(val)
      None => {
        grouped[name] = [val]
        names.push(name)
      }
    }
  }
  names.sort_by(compare_ascii_strings)
  let hsb = StringBuilder()
  let shb = StringBuilder()
  for i in 0..<names.length() {
    let name = names[i]
    if i > 0 {
      shb.write_char(';')
    }
    shb.write_string(name)
    hsb.write_string(name)
    hsb.write_char(':')
    match grouped.get(name) {
      Some(vals) =>
        for j in 0..<vals.length() {
          if j > 0 {
            hsb.write_char(',')
          }
          hsb.write_string(vals[j])
        }
      None => ()
    }
    hsb.write_char('\n')
  }
  let canonical_headers = hsb.to_string()
  let signed_headers = shb.to_string()
  let payload_hash_str = payload_hash.to_owned()

  // 3. Canonical request
  let canonical_request = "\{meth.to_owned().to_upper()}\n\{uri}\n\{canonical_query}\n\{canonical_headers}\n\{signed_headers}\n\{payload_hash_str}"
  let canonical_hash = @crypto.sha256_hex(@utf8.encode(canonical_request)[:])

  // 4. String to sign
  let region_str = region.to_owned()
  let service_str = service.to_owned()
  let scope = "\{date_stamp}/\{region_str}/\{service_str}/aws4_request"
  let string_to_sign = "AWS4-HMAC-SHA256\n\{amz_date_str}\n\{scope}\n\{canonical_hash}"

  // 5. Signing key derivation & HMAC signature
  let k_secret = @utf8.encode("AWS4\{secret_access_key.expose()}")
  let k_date = @crypto.hmac_sha256(
    key=k_secret[:],
    data=@utf8.encode(date_stamp)[:],
  )
  let k_region = @crypto.hmac_sha256(
    key=k_date[:],
    data=@utf8.encode(region_str)[:],
  )
  let k_service = @crypto.hmac_sha256(
    key=k_region[:],
    data=@utf8.encode(service_str)[:],
  )
  let k_signing = @crypto.hmac_sha256(
    key=k_service[:],
    data=@utf8.encode("aws4_request")[:],
  )
  let sig_bytes = @crypto.hmac_sha256(
    key=k_signing[:],
    data=@utf8.encode(string_to_sign)[:],
  )
  let signature = @crypto.bytes_to_hex(sig_bytes[:])
  let authorization = "AWS4-HMAC-SHA256 Credential=\{access_key_id.to_owned()}/\{scope}, SignedHeaders=\{signed_headers}, Signature=\{signature}"
  {
    authorization,
    signature,
    signed_headers,
    canonical_request,
    string_to_sign,
    amz_date: amz_date_str,
    date_stamp,
    payload_hash: payload_hash_str,
  }
}

///|
/// Configuration for `S3BlobStore` compatible with AWS S3, MinIO, Aliyun OSS, Tencent COS, and Cloudflare R2.
pub struct S3Config {
  endpoint : String
  region : String
  bucket : String
  access_key_id : String
  secret_access_key : @config.Secret[String]
  session_token : @config.Secret[String]?
  path_style : Bool
  key_prefix : String
  max_bytes : Int64?
}

///|
pub fn S3Config::S3Config(
  endpoint~ : String,
  region~ : String = "us-east-1",
  bucket~ : String,
  access_key_id~ : String,
  secret_access_key~ : @config.Secret[String],
  session_token? : @config.Secret[String],
  path_style~ : Bool = true,
  key_prefix~ : String = "",
  max_bytes? : Int64,
) -> S3Config {
  {
    endpoint,
    region,
    bucket,
    access_key_id,
    secret_access_key,
    session_token,
    path_style,
    key_prefix,
    max_bytes,
  }
}

///|
/// Pure MoonBit S3-compatible `BlobStore` powered by AWS SigV4 (`unmbt/webstd/crypto`)
/// and `@runtime.HttpClient` (`send_with_options`), working across Native, JS, and Wasm.
pub struct S3BlobStore {
  priv client : &@runtime.HttpClient
  priv config : S3Config
  priv clock : &@runtime.Clock
}

///|
pub fn S3BlobStore::S3BlobStore(
  client~ : &@runtime.HttpClient,
  endpoint~ : String,
  region~ : String = "us-east-1",
  bucket~ : String,
  access_key_id~ : String,
  secret_access_key~ : @config.Secret[String],
  session_token? : @config.Secret[String],
  path_style~ : Bool = true,
  key_prefix~ : String = "",
  max_bytes? : Int64,
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
) -> S3BlobStore {
  {
    client,
    config: S3Config::S3Config(
      endpoint~,
      region~,
      bucket~,
      access_key_id~,
      secret_access_key~,
      session_token?,
      path_style~,
      key_prefix~,
      max_bytes?,
    ),
    clock,
  }
}

///|
pub fn S3BlobStore::from_config(
  client~ : &@runtime.HttpClient,
  config~ : S3Config,
  clock~ : &@runtime.Clock = @runtime.SystemClock::SystemClock(),
) -> S3BlobStore {
  { client, config, clock, }
}

///|
fn S3BlobStore::resolve_object_target(
  self : S3BlobStore,
  key : String,
) -> (String, String, String) raise BlobError {
  if self.config.endpoint.trim().is_empty() {
    raise BlobError::StorageFailure("s3 endpoint must not be empty")
  }
  if self.config.bucket.trim().is_empty() {
    raise BlobError::StorageFailure("s3 bucket must not be empty")
  }
  let parsed = @url.Url::parse(self.config.endpoint.trim()) catch {
    err =>
      raise BlobError::StorageFailure(
        "invalid s3 endpoint URL: \{(err : Error).to_string()}",
      )
  }
  let prefix = self.config.key_prefix.trim(chars="/").to_owned()
  let full_key = if prefix.is_empty() { key } else { "\{prefix}/\{key}" }
  let encoded_key = aws_uri_encode(full_key, encode_slash=false)
  let base_path = parsed.path.trim_end(chars="/").to_owned()
  let (host, canonical_uri) = if self.config.path_style {
    let encoded_bucket = aws_uri_encode(
      self.config.bucket.trim(),
      encode_slash=true,
    )
    (parsed.host, "\{base_path}/\{encoded_bucket}/\{encoded_key}")
  } else {
    let vhost = "\{self.config.bucket.trim()}.\{parsed.host}"
    (vhost, "\{base_path}/\{encoded_key}")
  }
  let full_url = "\{parsed.scheme}://\{host}\{canonical_uri}"
  (full_url, host, canonical_uri)
}

///|
fn S3BlobStore::build_signed_request(
  self : S3BlobStore,
  meth : @http.Method,
  key : String,
  extra_headers : Array[(String, String)],
  payload_hash : String,
  body : @http.Body,
) -> @http.Request raise BlobError {
  let (full_url, host, canonical_uri) = self.resolve_object_target(key)
  let (amz_date, _) = format_amz_date(self.clock.now_ms())
  let headers_to_sign : Array[(String, String)] = [
    ("host", host),
    ("x-amz-content-sha256", payload_hash),
    ("x-amz-date", amz_date),
  ]
  match self.config.session_token {
    Some(tok) => headers_to_sign.push(("x-amz-security-token", tok.expose()))
    None => ()
  }
  for pair in extra_headers {
    headers_to_sign.push(pair)
  }
  let sig = sign_aws_v4(
    meth=meth.as_str(),
    canonical_uri~,
    headers=headers_to_sign,
    payload_hash~,
    access_key_id=self.config.access_key_id,
    secret_access_key=self.config.secret_access_key,
    region=self.config.region,
    service="s3",
    amz_date~,
  )
  let req_headers = @http.Headers::Headers()
  req_headers.set("host", host)
  req_headers.set("x-amz-content-sha256", payload_hash)
  req_headers.set("x-amz-date", amz_date)
  match self.config.session_token {
    Some(tok) => req_headers.set("x-amz-security-token", tok.expose())
    None => ()
  }
  for pair in extra_headers {
    req_headers.set(pair.0, pair.1)
  }
  req_headers.set("authorization", sig.authorization)
  @http.Request::Request(meth~, url=full_url, headers=req_headers, body~) catch {
    err =>
      raise BlobError::StorageFailure(
        "failed building s3 request: \{(err : Error).to_string()}",
      )
  }
}

///|
fn parse_s3_meta_from_headers(
  headers : @http.Headers,
  fallback_size : Int64,
) -> BlobMeta {
  let content_type = match headers.get("content-type") {
    Some(ct) => sanitize_read_content_type(ct)
    None => "application/octet-stream"
  }
  // For 206 Partial Content, prefer total size from `Content-Range: bytes start-end/<total>`.
  let mut size : Int64? = None
  match headers.get("content-range") {
    Some(cr) =>
      match cr.find("/") {
        Some(idx) => {
          let total_part = cr[idx + 1:].trim()
          if total_part != "*" {
            size = parse_ascii_int64(total_part)
          }
        }
        None => ()
      }
    None => ()
  }
  if size is None {
    match headers.get("content-length") {
      Some(cl) => size = parse_ascii_int64(cl)
      None => ()
    }
  }
  let etag = match headers.get("etag") {
    Some(e) => {
      let t = e.trim().to_owned()
      if t.is_empty() {
        None
      } else {
        Some(t)
      }
    }
    None => None
  }
  let last_modified_ms = match headers.get("last-modified") {
    Some(lm) => parse_http_date_ms(lm)
    None => None
  }
  { content_type, size: size.unwrap_or(fallback_size), etag, last_modified_ms, }
}

///|
fn cancel_response_body(resp : @http.Response, reason : String) -> Unit {
  match resp.body {
    @http.Body::Stream(s) => (s.cancel)(reason)
    _ => ()
  }
}

///|
pub impl BlobStore for S3BlobStore with fn put(
  self,
  key~ : String,
  content_type~ : String,
  data~ : Bytes,
) -> Unit raise BlobError {
  validate_blob_key(key)
  let ct = normalize_content_type(content_type)
  check_blob_size(data, self.config.max_bytes)
  let payload_hash = @crypto.sha256_hex(data[:])
  let req = self.build_signed_request(
    @http.Method::Put,
    key,
    [("content-type", ct), ("content-length", data.length().to_string())],
    payload_hash,
    @http.Body::Bytes(data),
  )
  let resp = self.client.send_with_options(
    req,
    @runtime.HttpSendOptions::HttpSendOptions(
      follow_redirects=false,
      stream_response=false,
    ),
  ) catch {
    err =>
      raise BlobError::StorageFailure(
        "s3 put request failed: \{(err : Error).to_string()}",
      )
  }
  cancel_response_body(resp, "s3 put complete")
  if resp.status < 200 || resp.status >= 300 {
    raise BlobError::StorageFailure("s3 put failed with HTTP \{resp.status}")
  }
}

///|
pub impl BlobStore for S3BlobStore with fn get(self, key~ : String) -> BlobObject? raise BlobError {
  validate_blob_key(key)
  let req = self.build_signed_request(
    @http.Method::Get,
    key,
    [],
    EMPTY_SHA256_HEX,
    @http.Body::Empty,
  )
  let resp = self.client.send_with_options(
    req,
    @runtime.HttpSendOptions::HttpSendOptions(
      follow_redirects=true,
      stream_response=false,
      max_response_bytes?=self.config.max_bytes,
      decompress=false,
    ),
  ) catch {
    err =>
      raise BlobError::StorageFailure(
        "s3 get request failed: \{(err : Error).to_string()}",
      )
  }
  if resp.status == 404 {
    cancel_response_body(resp, "s3 get 404")
    return None
  }
  if resp.status < 200 || resp.status >= 300 {
    cancel_response_body(resp, "s3 get error")
    raise BlobError::StorageFailure("s3 get failed with HTTP \{resp.status}")
  }
  let data = resp.body.read_all_bytes(max_bytes?=self.config.max_bytes) catch {
    @http.StreamError::PayloadTooLarge(n) => raise BlobError::TooLarge(n)
    err => raise BlobError::StorageFailure("s3 get read failed: \{err}")
  }
  let content_type = match resp.headers.get("content-type") {
    Some(ct) => sanitize_read_content_type(ct)
    None => "application/octet-stream"
  }
  Some({ content_type, data, })
}

///|
pub impl BlobStore for S3BlobStore with fn delete(self, key~ : String) -> Unit raise BlobError {
  validate_blob_key(key)
  let req = self.build_signed_request(
    @http.Method::Delete,
    key,
    [],
    EMPTY_SHA256_HEX,
    @http.Body::Empty,
  )
  let resp = self.client.send_with_options(
    req,
    @runtime.HttpSendOptions::HttpSendOptions(
      follow_redirects=false,
      stream_response=false,
    ),
  ) catch {
    err =>
      raise BlobError::StorageFailure(
        "s3 delete request failed: \{(err : Error).to_string()}",
      )
  }
  cancel_response_body(resp, "s3 delete complete")
  if resp.status != 404 && (resp.status < 200 || resp.status >= 300) {
    raise BlobError::StorageFailure("s3 delete failed with HTTP \{resp.status}")
  }
}

///|
pub impl BlobStore for S3BlobStore with fn head(self, key~ : String) -> BlobMeta? raise BlobError {
  validate_blob_key(key)
  let req = self.build_signed_request(
    @http.Method::Head,
    key,
    [],
    EMPTY_SHA256_HEX,
    @http.Body::Empty,
  )
  let resp = self.client.send_with_options(
    req,
    @runtime.HttpSendOptions::HttpSendOptions(
      follow_redirects=true,
      stream_response=false,
      decompress=false,
    ),
  ) catch {
    err =>
      raise BlobError::StorageFailure(
        "s3 head request failed: \{(err : Error).to_string()}",
      )
  }
  cancel_response_body(resp, "s3 head complete")
  if resp.status == 404 {
    return None
  }
  if resp.status < 200 || resp.status >= 300 {
    raise BlobError::StorageFailure("s3 head failed with HTTP \{resp.status}")
  }
  Some(parse_s3_meta_from_headers(resp.headers, 0L))
}

///|
pub impl BlobStore for S3BlobStore with fn put_stream(
  self,
  key~ : String,
  content_type~ : String,
  content_length? : Int64,
  stream~ : @http.ByteStream,
) -> BlobMeta raise BlobError {
  validate_blob_key(key)
  let ct = normalize_content_type(content_type)
  match content_length {
    Some(len) if len < 0L => {
      (stream.cancel)("negative content_length")
      raise BlobError::StorageFailure("content_length must not be negative")
    }
    Some(len) =>
      match self.config.max_bytes {
        Some(limit) if limit < 0L || len > limit => {
          (stream.cancel)("payload too large")
          raise BlobError::TooLarge(len)
        }
        _ => ()
      }
    None => ()
  }
  let bytes_sent : Ref[Int64] = { val: 0L, }
  let exceeded_size : Ref[Int64?] = { val: None, }
  let max_bytes = self.config.max_bytes
  let counted_stream = @http.ByteStream::ByteStream(
    next_chunk=() => {
      let chunk_opt = (stream.next_chunk)()
      match chunk_opt {
        None => None
        Some(chunk) => {
          bytes_sent.val = bytes_sent.val + chunk.length().to_int64()
          match max_bytes {
            Some(limit) if limit < 0L || bytes_sent.val > limit => {
              exceeded_size.val = Some(bytes_sent.val)
              (stream.cancel)("payload too large")
              raise @http.StreamError::PayloadTooLarge(bytes_sent.val)
            }
            _ => ()
          }
          Some(chunk)
        }
      }
    },
    cancel=reason => (stream.cancel)(reason),
  )
  let extra_headers : Array[(String, String)] = [("content-type", ct)]
  match content_length {
    Some(len) => extra_headers.push(("content-length", len.to_string()))
    None => ()
  }
  errdefer (stream.cancel)("s3 put_stream aborted")
  let req = self.build_signed_request(
    @http.Method::Put,
    key,
    extra_headers,
    UNSIGNED_PAYLOAD,
    @http.Body::Stream(counted_stream),
  )
  let resp = self.client.send_with_options(
    req,
    @runtime.HttpSendOptions::HttpSendOptions(
      follow_redirects=false,
      stream_response=false,
    ),
  ) catch {
    err =>
      match exceeded_size.val {
        Some(sz) => raise BlobError::TooLarge(sz)
        None =>
          raise BlobError::StorageFailure(
            "s3 put_stream request failed: \{(err : Error).to_string()}",
          )
      }
  }
  cancel_response_body(resp, "s3 put_stream complete")
  if resp.status < 200 || resp.status >= 300 {
    raise BlobError::StorageFailure(
      "s3 put_stream failed with HTTP \{resp.status}",
    )
  }
  let etag = match resp.headers.get("etag") {
    Some(e) => {
      let t = e.trim().to_owned()
      if t.is_empty() {
        None
      } else {
        Some(t)
      }
    }
    None => None
  }
  let final_size = if bytes_sent.val > 0L {
    bytes_sent.val
  } else {
    content_length.unwrap_or(0L)
  }
  BlobMeta::BlobMeta(content_type=ct, size=final_size, etag?)
}

///|
pub impl BlobStore for S3BlobStore with fn get_stream(
  self,
  key~ : String,
  range? : @http.ByteRange,
) -> (BlobMeta, @http.ByteStream)? raise BlobError {
  validate_blob_key(key)
  let extra_headers : Array[(String, String)] = []
  match range {
    Some(r) => extra_headers.push(("range", r.to_range_header()))
    None => ()
  }
  let req = self.build_signed_request(
    @http.Method::Get,
    key,
    extra_headers,
    EMPTY_SHA256_HEX,
    @http.Body::Empty,
  )
  let resp = self.client.send_with_options(
    req,
    @runtime.HttpSendOptions::HttpSendOptions(
      follow_redirects=true,
      stream_response=true,
      decompress=false,
    ),
  ) catch {
    err =>
      raise BlobError::StorageFailure(
        "s3 get_stream request failed: \{(err : Error).to_string()}",
      )
  }
  if resp.status == 404 {
    cancel_response_body(resp, "s3 get_stream 404")
    return None
  }
  if resp.status < 200 || resp.status >= 300 {
    cancel_response_body(resp, "s3 get_stream error")
    raise BlobError::StorageFailure(
      "s3 get_stream failed with HTTP \{resp.status}",
    )
  }
  match resp.body {
    @http.Body::Stream(stream) => {
      let meta = parse_s3_meta_from_headers(resp.headers, 0L)
      Some((meta, stream))
    }
    @http.Body::Bytes(data) => {
      let meta = parse_s3_meta_from_headers(
        resp.headers,
        data.length().to_int64(),
      )
      Some((meta, bytes_to_chunked_stream(data)))
    }
    @http.Body::Text(text) => {
      let data = @utf8.encode(text)
      let meta = parse_s3_meta_from_headers(
        resp.headers,
        data.length().to_int64(),
      )
      Some((meta, bytes_to_chunked_stream(data)))
    }
    @http.Body::Empty => {
      let meta = parse_s3_meta_from_headers(resp.headers, 0L)
      Some((meta, @http.ByteStream::from_chunks([])))
    }
  }
}

///|
pub extend S3BlobStore with BlobStore::{
  put,
  get,
  delete,
  head,
  put_stream,
  get_stream,
}
