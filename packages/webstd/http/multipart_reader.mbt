///|
/// Bounds for incremental streaming `MultipartReader` parsing.
#derive(Debug, Eq)
pub(all) struct MultipartLimits {
  max_parts : Int32
  max_part_headers_bytes : Int32
  max_part_bytes : Int64?
  max_preamble_bytes : Int32
  chunk_buffer_bytes : Int32
}

///|
pub fn MultipartLimits::MultipartLimits(
  max_parts~ : Int32 = 1024,
  max_part_headers_bytes~ : Int32 = 8192,
  max_part_bytes? : Int64,
  max_preamble_bytes~ : Int32 = 65536,
  chunk_buffer_bytes~ : Int32 = 65536,
) -> MultipartLimits {
  {
    max_parts,
    max_part_headers_bytes,
    max_part_bytes,
    max_preamble_bytes,
    chunk_buffer_bytes,
  }
}

///|
priv enum MultipartState {
  Preamble
  InPart
  Finished
  Closed
}

///|
/// Zero-full-buffering incremental `multipart/form-data` reader operating directly over `ByteStream`.
/// Maintains only a small rolling window (~64 KiB + boundary length) in memory regardless of total upload size.
pub struct MultipartReader {
  priv stream : ByteStream
  priv delim : Bytes
  priv limits : MultipartLimits
  priv mut buf : Array[Byte]
  priv mut pos : Int32
  priv mut eof : Bool
  priv mut state : MultipartState
  priv mut part_count : Int32
  priv mut active_part_id : Int32
  priv mut active_part_done : Bool
  priv mut active_part_bytes : Int64
  priv mut active_part_started : Bool
  priv mut upstream_cancelled : Bool
}

///|
/// A single streamed multipart field or file returned by `MultipartReader::next_part`.
pub struct MultipartPart {
  name : String
  filename : String?
  safe_filename : String?
  content_type : String
  headers : Headers
  priv reader : MultipartReader
  priv part_id : Int32
}

///|
pub fn MultipartReader::from_stream(
  content_type : StringView,
  stream : ByteStream,
  limits~ : MultipartLimits = MultipartLimits::MultipartLimits(),
) -> MultipartReader raise StreamError {
  let boundary = match extract_boundary(content_type) {
    Some(b) => b
    None => {
      (stream.cancel)("missing_multipart_boundary")
      raise StreamError::StreamReadError("missing multipart boundary")
    }
  }
  let delim = @utf8.encode("--\{boundary}")
  {
    stream,
    delim,
    limits,
    buf: [],
    pos: 0,
    eof: false,
    state: Preamble,
    part_count: 0,
    active_part_id: 0,
    active_part_done: true,
    active_part_bytes: 0L,
    active_part_started: false,
    upstream_cancelled: false,
  }
}

///|
pub fn MultipartReader::from_body(
  content_type : StringView,
  body : Body,
  limits~ : MultipartLimits = MultipartLimits::MultipartLimits(),
) -> MultipartReader raise StreamError {
  let stream = match body {
    Empty => ByteStream::from_chunks([])
    Bytes(b) => ByteStream::from_chunks([b])
    Text(s) => ByteStream::from_chunks([@utf8.encode(s)])
    Stream(s) => s
  }
  MultipartReader::from_stream(content_type, stream, limits~)
}

///|
fn MultipartReader::cancel_upstream(
  self : MultipartReader,
  reason : String,
) -> Unit {
  if !self.upstream_cancelled {
    self.upstream_cancelled = true
    (self.stream.cancel)(reason)
  }
}

///|
pub fn MultipartReader::close(
  self : MultipartReader,
  reason~ : String = "multipart_closed",
) -> Unit {
  if !(self.state is Closed) {
    self.state = Closed
    self.active_part_done = true
    self.buf.clear()
    self.pos = 0
    self.cancel_upstream(reason)
  }
}

///|
fn MultipartReader::avail(self : MultipartReader) -> Int32 {
  self.buf.length() - self.pos
}

///|
fn MultipartReader::compact(self : MultipartReader) -> Unit {
  if self.pos == 0 {
    return
  }
  let rem = self.buf.length() - self.pos
  if rem <= 0 {
    self.buf.clear()
    self.pos = 0
    return
  }
  let next : Array[Byte] = Array(capacity=rem)
  for i in self.pos..<self.buf.length() {
    next.push(self.buf[i])
  }
  self.buf = next
  self.pos = 0
}

///|
fn MultipartReader::take_bytes(self : MultipartReader, count : Int32) -> Bytes {
  let start = self.pos
  let out = Bytes::makei(count, i => self.buf[start + i])
  self.pos += count
  if self.pos >= 4096 && self.pos * 2 >= self.buf.length() {
    self.compact()
  }
  out
}

///|
fn MultipartReader::find_sub_in_buf(
  self : MultipartReader,
  needle : Bytes,
  from_rel : Int32,
) -> Int32? {
  let nlen = needle.length()
  let avail = self.avail()
  if nlen == 0 {
    return Some(from_rel)
  }
  if from_rel < 0 || from_rel + nlen > avail {
    return None
  }
  let base = self.pos
  let mut i = from_rel
  while i + nlen <= avail {
    let mut ok = true
    for j in 0..<nlen {
      if self.buf[base + i + j] != needle[j] {
        ok = false
        break
      }
    }
    if ok {
      return Some(i)
    }
    i += 1
  }
  None
}

///|
async fn MultipartReader::fill_more(self : MultipartReader) -> Bool {
  if self.eof {
    return false
  }
  if self.pos > 0 && self.pos * 2 >= self.buf.length() {
    self.compact()
  }
  errdefer self.close(reason="upstream_stream_error")
  for ;; {
    match (self.stream.next_chunk)() {
      Some(chunk) =>
        if !chunk.is_empty() {
          for b in chunk {
            self.buf.push(b)
          }
          return true
        }
      None => {
        self.eof = true
        return false
      }
    }
  }
}

///|
/// Checks whether bytes immediately following `--boundary` at relative offset `after`
/// constitute a valid RFC 2046 boundary line ending (`--`, `\r\n`, `\n`, or optional LWS + CRLF/LF).
/// Returns `Some(advance_to_body_or_end)` where negative means closing `--` reached,
/// or `None` if more bytes are needed or this is not a valid boundary line.
priv enum DelimOutcome {
  NextPart(Int32) // relative offset right after delimiter CRLF/LF
  EndStream(Int32) // relative offset right after `--`
  NotBoundary
  NeedMore
}

///|
fn MultipartReader::classify_after_delim(
  self : MultipartReader,
  after_rel : Int32,
) -> DelimOutcome {
  let avail = self.avail()
  let base = self.pos
  if after_rel >= avail {
    if self.eof {
      return NotBoundary
    } else {
      return NeedMore
    }
  }
  let b0 = self.buf[base + after_rel]
  if b0 == b'-' {
    if after_rel + 1 >= avail {
      return if self.eof { NotBoundary } else { NeedMore }
    }
    if self.buf[base + after_rel + 1] == b'-' {
      return EndStream(after_rel + 2)
    }
    return NotBoundary
  }
  // Skip optional horizontal whitespace (RFC 2046 transport padding), bounded to prevent DoS
  let max_lws = 64
  let mut idx = after_rel
  while idx < avail &&
        (self.buf[base + idx] == b' ' || self.buf[base + idx] == b'\t') {
    if idx - after_rel >= max_lws {
      return NotBoundary
    }
    idx += 1
  }
  if idx >= avail {
    return if self.eof { NotBoundary } else { NeedMore }
  }
  if self.buf[base + idx] == b'\r' {
    if idx + 1 >= avail {
      return if self.eof { NotBoundary } else { NeedMore }
    }
    if self.buf[base + idx + 1] == b'\n' {
      return NextPart(idx + 2)
    }
    return NotBoundary
  }
  if self.buf[base + idx] == b'\n' {
    return NextPart(idx + 1)
  }
  NotBoundary
}

///|
async fn MultipartReader::read_part_chunk_internal(
  self : MultipartReader,
  part_id : Int32,
) -> Bytes? {
  if self.state is Closed ||
    self.state is Finished ||
    self.active_part_id != part_id ||
    self.active_part_done {
    return None
  }
  let dlen = self.delim.length()
  let tail_guard = dlen + 4 // enough for "\r\n" + delim + "--"
  let target_buf = if self.limits.chunk_buffer_bytes > tail_guard + 1024 {
    self.limits.chunk_buffer_bytes
  } else {
    tail_guard + 4096
  }
  for ;; {
    // Scan current buffer for a valid boundary delimiter
    let mut scan = 0
    let mut need_more_for_boundary = false
    let avail = self.avail()
    let base = self.pos
    while scan + dlen <= avail {
      match self.find_sub_in_buf(self.delim, scan) {
        None => break
        Some(idx) => {
          // Verify preceding line break (or exact start of empty part body)
          let (emit_end, has_prefix) = if idx >= 2 &&
            self.buf[base + idx - 2] == b'\r' &&
            self.buf[base + idx - 1] == b'\n' {
            (idx - 2, true)
          } else if idx >= 1 && self.buf[base + idx - 1] == b'\n' {
            (idx - 1, true)
          } else if idx == 0 && !self.active_part_started {
            (0, true)
          } else {
            (0, false)
          }
          if !has_prefix {
            scan = idx + 1
            continue
          }
          match self.classify_after_delim(idx + dlen) {
            NextPart(after_line) => {
              let out = if emit_end > 0 {
                let chunk = self.take_bytes(emit_end)
                self.check_part_limit(chunk.length().to_int64())
                // Consume delimiter + line break (relative to new pos)
                self.pos += after_line - emit_end
                Some(chunk)
              } else {
                self.pos += after_line
                None
              }
              self.active_part_done = true
              self.active_part_started = true
              if self.pos >= 4096 && self.pos * 2 >= self.buf.length() {
                self.compact()
              }
              return out
            }
            EndStream(after_close) => {
              let out = if emit_end > 0 {
                let chunk = self.take_bytes(emit_end)
                self.check_part_limit(chunk.length().to_int64())
                self.pos += after_close - emit_end
                Some(chunk)
              } else {
                self.pos += after_close
                None
              }
              self.active_part_done = true
              self.active_part_started = true
              self.state = Finished
              self.cancel_upstream("multipart_finished")
              return out
            }
            NeedMore => {
              if emit_end > 0 {
                let chunk = self.take_bytes(emit_end)
                self.active_part_started = true
                self.check_part_limit(chunk.length().to_int64())
                return Some(chunk)
              }
              need_more_for_boundary = true
              break
            }
            NotBoundary => scan = idx + 1
          }
        }
      }
    }
    if !need_more_for_boundary && self.avail() > tail_guard {
      let safe_len = self.avail() - tail_guard
      let chunk = self.take_bytes(safe_len)
      self.active_part_started = true
      self.check_part_limit(chunk.length().to_int64())
      return Some(chunk)
    }
    if self.avail() < target_buf || need_more_for_boundary {
      if !self.fill_more() {
        self.close(reason="unterminated_multipart")
        raise StreamError::StreamReadError(
          "unterminated multipart stream before closing boundary",
        )
      }
    }
  }
}

///|
fn MultipartReader::check_part_limit(
  self : MultipartReader,
  added : Int64,
) -> Unit raise StreamError {
  self.active_part_bytes += added
  match self.limits.max_part_bytes {
    Some(limit) =>
      if self.active_part_bytes > limit {
        self.close(reason="part_too_large")
        raise StreamError::PayloadTooLarge(limit)
      }
    None => ()
  }
}

///|
/// Advances to and returns the next `MultipartPart`, automatically draining any unread
/// bytes of the previous part. Returns `None` once the closing `--boundary--` is reached.
pub async fn MultipartReader::next_part(
  self : MultipartReader,
) -> MultipartPart? {
  if self.state is Closed || self.state is Finished {
    return None
  }
  // Drain unread bytes of previous part if caller skipped reading it
  if self.state is InPart && !self.active_part_done {
    let prev_id = self.active_part_id
    while self.read_part_chunk_internal(prev_id) is Some(_) {
      ()
    }
    if self.state is Finished || self.state is Closed {
      return None
    }
  }

  // Preamble phase: locate the first boundary
  if self.state is Preamble {
    let mut discarded = 0
    let mut preamble_at_line_start = true
    let dlen = self.delim.length()
    for ;; {
      let mut scan = 0
      let avail = self.avail()
      let mut located = false
      let mut need_more = false
      while scan + dlen <= avail {
        match self.find_sub_in_buf(self.delim, scan) {
          None => break
          Some(idx) => {
            let valid_start = if idx == 0 {
              preamble_at_line_start
            } else {
              self.buf[self.pos + idx - 1] == b'\n'
            }
            if !valid_start {
              scan = idx + 1
              continue
            }
            match self.classify_after_delim(idx + dlen) {
              NextPart(after_line) => {
                if self.limits.max_preamble_bytes > 0 &&
                  discarded + idx > self.limits.max_preamble_bytes {
                  self.close(reason="preamble_too_large")
                  raise StreamError::PayloadTooLarge(
                    self.limits.max_preamble_bytes.to_int64(),
                  )
                }
                self.pos += after_line
                self.state = InPart
                located = true
                break
              }
              EndStream(after_close) => {
                if self.limits.max_preamble_bytes > 0 &&
                  discarded + idx > self.limits.max_preamble_bytes {
                  self.close(reason="preamble_too_large")
                  raise StreamError::PayloadTooLarge(
                    self.limits.max_preamble_bytes.to_int64(),
                  )
                }
                self.pos += after_close
                self.state = Finished
                self.cancel_upstream("multipart_finished")
                return None
              }
              NeedMore => {
                need_more = true
                break
              }
              NotBoundary => scan = idx + 1
            }
          }
        }
      }
      if located {
        break
      }
      if !need_more && self.avail() > dlen + 2 {
        let drop_n = self.avail() - (dlen + 2)
        preamble_at_line_start = self.buf[self.pos + drop_n - 1] == b'\n'
        self.pos += drop_n
        discarded += drop_n
        if self.limits.max_preamble_bytes > 0 &&
          discarded > self.limits.max_preamble_bytes {
          self.close(reason="preamble_too_large")
          raise StreamError::PayloadTooLarge(
            self.limits.max_preamble_bytes.to_int64(),
          )
        }
        self.compact()
      } else if self.limits.max_preamble_bytes > 0 &&
        discarded + self.avail() > self.limits.max_preamble_bytes + dlen + 70 {
        self.close(reason="preamble_too_large")
        raise StreamError::PayloadTooLarge(
          self.limits.max_preamble_bytes.to_int64(),
        )
      }
      if !self.fill_more() {
        self.close(reason="missing_opening_boundary")
        raise StreamError::StreamReadError(
          "multipart opening boundary not found",
        )
      }
    }
  }

  if self.state is Finished || self.state is Closed {
    return None
  }

  self.part_count += 1
  if self.limits.max_parts > 0 && self.part_count > self.limits.max_parts {
    self.close(reason="too_many_parts")
    raise StreamError::PayloadTooLarge(self.limits.max_parts.to_int64())
  }

  // Read part headers up to \r\n\r\n or \n\n (also allowing empty headers starting with \r\n or \n)
  let crlfcrlf = b"\r\n\r\n"
  let lflf = b"\n\n"
  let max_hdr = self.limits.max_part_headers_bytes
  let mut hdr_sep : Int32 = -1
  let mut hdr_sep_len : Int32 = 4
  for ;; {
    let avail = self.avail()
    if avail >= 1 && self.buf[self.pos] == b'\n' {
      hdr_sep = 0
      hdr_sep_len = 1
      break
    }
    if avail >= 2 &&
      self.buf[self.pos] == b'\r' &&
      self.buf[self.pos + 1] == b'\n' {
      hdr_sep = 0
      hdr_sep_len = 2
      break
    }
    let found = match
      (self.find_sub_in_buf(crlfcrlf, 0), self.find_sub_in_buf(lflf, 0)) {
      (Some(a), Some(b)) => if a <= b { Some((a, 4)) } else { Some((b, 2)) }
      (Some(a), None) => Some((a, 4))
      (None, Some(b)) => Some((b, 2))
      (None, None) => None
    }
    match found {
      Some((idx, slen)) => {
        if max_hdr > 0 && idx > max_hdr {
          self.close(reason="part_headers_too_large")
          raise StreamError::PayloadTooLarge(max_hdr.to_int64())
        }
        hdr_sep = idx
        hdr_sep_len = slen
        break
      }
      None => {
        if max_hdr > 0 && avail > max_hdr + 4 {
          self.close(reason="part_headers_too_large")
          raise StreamError::PayloadTooLarge(max_hdr.to_int64())
        }
        if !self.fill_more() {
          self.close(reason="missing_part_header_separator")
          raise StreamError::StreamReadError(
            "missing header separator in multipart part",
          )
        }
      }
    }
  }

  let hdr_bytes = self.take_bytes(hdr_sep)
  self.pos += hdr_sep_len
  let header_text = @utf8.decode(hdr_bytes) catch {
    _ => {
      self.close(reason="invalid_part_header_utf8")
      raise StreamError::StreamReadError("invalid utf-8 in multipart headers")
    }
  }
  let mut name = ""
  let mut filename : String? = None
  let mut part_ct = "application/octet-stream"
  let part_headers = Headers::Headers()
  for raw_line in header_text.split("\n") {
    let line = match raw_line.strip_suffix("\r") {
      Some(stripped) => stripped
      None => raw_line
    }
    match line.find(":") {
      Some(c_idx) => {
        let hk = line[:c_idx].trim().to_lower()
        let hv = line[c_idx + 1:].trim().to_owned()
        part_headers.append(hk, hv)
        if hk == "content-disposition" {
          match extract_disposition_param(hv, "name") {
            Some(n) => name = n
            None => ()
          }
          let ext_filename = match extract_disposition_param(hv, "filename*") {
            Some(raw_ext) => decode_rfc5987_value(raw_ext)
            None => None
          }
          filename = match ext_filename {
            Some(decoded) => Some(decoded)
            None => extract_disposition_param(hv, "filename")
          }
        } else if hk == "content-type" {
          part_ct = hv
        }
      }
      None => ()
    }
  }
  let safe_filename = filename.map(f => sanitize_filename(f))
  self.active_part_id += 1
  self.active_part_done = false
  self.active_part_bytes = 0L
  self.active_part_started = false
  Some({
    name,
    filename,
    safe_filename,
    content_type: part_ct,
    headers: part_headers,
    reader: self,
    part_id: self.active_part_id,
  })
}

///|
pub async fn MultipartPart::next_chunk(self : MultipartPart) -> Bytes? {
  self.reader.read_part_chunk_internal(self.part_id)
}

///|
pub async fn MultipartPart::drain(self : MultipartPart) -> Unit {
  while self.next_chunk() is Some(_) {
    ()
  }
}

///|
pub async fn MultipartPart::read_all_bytes(
  self : MultipartPart,
  max_bytes? : Int64,
) -> Bytes {
  let buf = @buffer.Buffer()
  let mut total = 0L
  for ;; {
    match self.next_chunk() {
      Some(chunk) => {
        total += chunk.length().to_int64()
        match max_bytes {
          Some(limit) =>
            if total > limit {
              self.reader.close(reason="part_too_large")
              raise StreamError::PayloadTooLarge(limit)
            }
          None => ()
        }
        buf.write_bytesview(chunk)
      }
      None => break
    }
  }
  buf.to_bytes()
}

///|
pub async fn MultipartPart::read_all_text(
  self : MultipartPart,
  max_bytes? : Int64,
) -> String {
  let raw = self.read_all_bytes(max_bytes?)
  @utf8.decode(raw) catch {
    _ => raise StreamError::StreamReadError("invalid UTF-8 in multipart part")
  }
}
