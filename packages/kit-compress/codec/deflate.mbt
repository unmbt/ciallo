///|
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror CompressError {
  InvalidHeader(String)
  CorruptStream(String)
  ChecksumMismatch(expected~ : UInt32, actual~ : UInt32)
  OutputLimitExceeded(limit~ : Int32)
}

///|
let len_base : FixedArray[Int32] = [
  3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83,
  99, 115, 131, 163, 195, 227, 258,
]

///|
let len_extra : FixedArray[Int32] = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5,
  5, 0,
]

///|
let dist_base : FixedArray[Int32] = [
  1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769,
  1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577,
]

///|
let dist_extra : FixedArray[Int32] = [
  0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11,
  12, 12, 13, 13,
]

///|
fn make_crc32_table() -> FixedArray[UInt32] {
  let table : FixedArray[UInt32] = FixedArray::make(256, 0U)
  for i in 0..<256 {
    let mut c = i.reinterpret_as_uint()
    for _j in 0..<8 {
      if (c & 1U) != 0U {
        c = 0xEDB88320U ^ (c >> 1)
      } else {
        c = c >> 1
      }
    }
    table[i] = c
  }
  table
}

///|
let crc32_table : FixedArray[UInt32] = make_crc32_table()

///|
/// Updates a running IEEE 802.3 CRC-32 checksum (pass `crc=0U` initially).
pub fn crc32_update(crc : UInt32, data : BytesView) -> UInt32 {
  let mut c = crc ^ 0xFFFFFFFFU
  for b in data {
    let idx = ((c ^ b.to_uint()) & 0xFFU).reinterpret_as_int()
    c = crc32_table[idx] ^ (c >> 8)
  }
  c ^ 0xFFFFFFFFU
}

///|
/// Computes IEEE 802.3 CRC-32 checksum (used by Gzip RFC 1952).
pub fn crc32(data : BytesView) -> UInt32 {
  crc32_update(0U, data)
}

///|
/// Updates a running RFC 1950 Adler-32 checksum (pass `adler=1U` initially).
pub fn adler32_update(adler : UInt32, data : BytesView) -> UInt32 {
  let mut s1 = adler & 0xFFFFU
  let mut s2 = (adler >> 16) & 0xFFFFU
  for b in data {
    s1 = (s1 + b.to_uint()) % 65521U
    s2 = (s2 + s1) % 65521U
  }
  (s2 << 16) | s1
}

///|
/// Computes RFC 1950 Adler-32 checksum (used by Zlib `deflate`).
pub fn adler32(data : BytesView) -> UInt32 {
  adler32_update(1U, data)
}

///|
priv struct BitWriter {
  buf : Buffer
  mut bit_buf : UInt32
  mut bit_count : Int32
}

///|
fn BitWriter::new(capacity~ : Int32 = 256) -> BitWriter {
  { buf: Buffer(capacity~), bit_buf: 0U, bit_count: 0, }
}

///|
fn BitWriter::write_bits(
  self : BitWriter,
  value : UInt32,
  count : Int32,
) -> Unit {
  self.bit_buf = self.bit_buf | (value << self.bit_count)
  self.bit_count = self.bit_count + count
  while self.bit_count >= 8 {
    self.buf.write_byte((self.bit_buf & 0xFFU).to_byte())
    self.bit_buf = self.bit_buf >> 8
    self.bit_count = self.bit_count - 8
  }
}

///|
fn reverse_bits(code : UInt32, bits : Int32) -> UInt32 {
  let mut x = code
  let mut out = 0U
  for _i in 0..<bits {
    out = (out << 1) | (x & 1U)
    x = x >> 1
  }
  out
}

///|
fn BitWriter::write_huff_msb(
  self : BitWriter,
  code : UInt32,
  bits : Int32,
) -> Unit {
  self.write_bits(reverse_bits(code, bits), bits)
}

///|
fn BitWriter::align_to_byte(self : BitWriter) -> Unit {
  if self.bit_count > 0 {
    self.buf.write_byte((self.bit_buf & 0xFFU).to_byte())
    self.bit_buf = 0U
    self.bit_count = 0
  }
}

///|
fn BitWriter::write_fixed_lit(self : BitWriter, sym : Int32) -> Unit {
  if sym <= 143 {
    self.write_huff_msb((48 + sym).reinterpret_as_uint(), 8)
  } else if sym <= 255 {
    self.write_huff_msb((400 + (sym - 144)).reinterpret_as_uint(), 9)
  } else if sym <= 279 {
    self.write_huff_msb((sym - 256).reinterpret_as_uint(), 7)
  } else {
    self.write_huff_msb((192 + (sym - 280)).reinterpret_as_uint(), 8)
  }
}

///|
fn BitWriter::write_fixed_match(
  self : BitWriter,
  length : Int32,
  dist : Int32,
) -> Unit {
  // Find length code (257..285)
  let mut l_idx = 0
  for i in 0..<29 {
    if i == 28 || length < len_base[i + 1] {
      l_idx = i
      break
    }
  }
  self.write_fixed_lit(257 + l_idx)
  let lextra = len_extra[l_idx]
  if lextra > 0 {
    self.write_bits((length - len_base[l_idx]).reinterpret_as_uint(), lextra)
  }
  // Find distance code (0..29)
  let mut d_idx = 0
  for i in 0..<30 {
    if i == 29 || dist < dist_base[i + 1] {
      d_idx = i
      break
    }
  }
  self.write_huff_msb(d_idx.reinterpret_as_uint(), 5)
  let dextra = dist_extra[d_idx]
  if dextra > 0 {
    self.write_bits((dist - dist_base[d_idx]).reinterpret_as_uint(), dextra)
  }
}

///|
fn BitWriter::take_bytes(self : BitWriter) -> Bytes {
  let out = self.buf.to_bytes()
  self.buf.reset()
  out
}

///|
const DEFLATE_WINDOW_SIZE : Int32 = 32768

///|
const DEFLATE_BUFFER_SIZE : Int32 = 65536

///|
fn hash3(data : BytesView, pos : Int32) -> Int32 {
  let b0 = data[pos].to_int()
  let b1 = data[pos + 1].to_int()
  let b2 = data[pos + 2].to_int()
  ((b0 << 10) ^ (b1 << 5) ^ b2) & 0x7FFF
}

///|
fn hash3_fixed(window : FixedArray[Byte], pos : Int32) -> Int32 {
  let b0 = window[pos].to_int()
  let b1 = window[pos + 1].to_int()
  let b2 = window[pos + 2].to_int()
  ((b0 << 10) ^ (b1 << 5) ^ b2) & 0x7FFF
}

///|
/// Reusable LZ77 sliding-window + hash-table state owned by streaming encoders.
/// Allocates the 64 KiB sliding window and 128 KiB hash table ONCE per stream
/// instead of per-chunk, preserving cross-chunk LZ77 dictionary matches.
priv struct DeflateStreamState {
  window : FixedArray[Byte]
  head : FixedArray[Int32]
  mut window_len : Int32
}

///|
fn DeflateStreamState::new() -> DeflateStreamState {
  {
    window: FixedArray::make(DEFLATE_BUFFER_SIZE, b'\x00'),
    head: FixedArray::make(DEFLATE_WINDOW_SIZE, -1),
    window_len: 0,
  }
}

///|
fn DeflateStreamState::slide_window(self : DeflateStreamState) -> Unit {
  if self.window_len <= DEFLATE_WINDOW_SIZE {
    return
  }
  let shift = self.window_len - DEFLATE_WINDOW_SIZE
  for i in 0..<DEFLATE_WINDOW_SIZE {
    self.window[i] = self.window[shift + i]
  }
  self.window_len = DEFLATE_WINDOW_SIZE
  for h in 0..<DEFLATE_WINDOW_SIZE {
    let prev = self.head[h]
    if prev >= shift {
      self.head[h] = prev - shift
    } else {
      self.head[h] = -1
    }
  }
}

///|
fn DeflateStreamState::write_fixed_blocks(
  self : DeflateStreamState,
  bw : BitWriter,
  chunk : BytesView,
  is_final : Bool,
) -> Unit {
  let total_len = chunk.length()
  if total_len == 0 {
    bw.write_bits(if is_final { 1U } else { 0U }, 1)
    bw.write_bits(1U, 2)
    bw.write_fixed_lit(256)
    return
  }
  let mut off = 0
  while off < total_len {
    let rem = total_len - off
    let slice_len = if rem > DEFLATE_WINDOW_SIZE {
      DEFLATE_WINDOW_SIZE
    } else {
      rem
    }
    if self.window_len + slice_len > DEFLATE_BUFFER_SIZE {
      self.slide_window()
    }
    let start = self.window_len
    let end = start + slice_len
    for i in 0..<slice_len {
      self.window[start + i] = chunk[off + i]
    }
    let block_final = is_final && off + slice_len == total_len
    bw.write_bits(if block_final { 1U } else { 0U }, 1)
    bw.write_bits(1U, 2)
    let mut pos = start
    while pos < end {
      let mut best_len = 0
      let mut best_dist = 0
      if pos + 3 <= end {
        let h = hash3_fixed(self.window, pos)
        let prev = self.head[h]
        self.head[h] = pos
        if prev >= 0 {
          let dist = pos - prev
          if dist > 0 && dist <= DEFLATE_WINDOW_SIZE {
            let max_l = if end - pos < 258 { end - pos } else { 258 }
            let mut m = 0
            while m < max_l && self.window[prev + m] == self.window[pos + m] {
              m = m + 1
            }
            if m >= 3 {
              best_len = m
              best_dist = dist
            }
          }
        }
      }
      if best_len >= 3 {
        bw.write_fixed_match(best_len, best_dist)
        let limit = if best_len < 4 { best_len } else { 4 }
        for k in 1..<limit {
          if pos + k + 3 <= end {
            self.head[hash3_fixed(self.window, pos + k)] = pos + k
          }
        }
        pos = pos + best_len
      } else {
        bw.write_fixed_lit(self.window[pos].to_int())
        pos = pos + 1
      }
    }
    bw.write_fixed_lit(256)
    self.window_len = end
    off = off + slice_len
  }
}

///|
/// Encodes a single DEFLATE fixed-Huffman block with LZ77 match finding.
fn write_deflate_fixed_block(
  bw : BitWriter,
  data : BytesView,
  is_final : Bool,
) -> Unit {
  let len = data.length()
  // Header: BFINAL (1 bit) + BTYPE=01 (2 bits: fixed Huffman)
  bw.write_bits(if is_final { 1U } else { 0U }, 1)
  bw.write_bits(1U, 2)
  if len > 0 {
    if len < 3 {
      for pos in 0..<len {
        bw.write_fixed_lit(data[pos].to_int())
      }
    } else {
      let head : FixedArray[Int32] = FixedArray::make(32768, -1)
      let mut pos = 0
      while pos < len {
        let mut best_len = 0
        let mut best_dist = 0
        if pos + 3 <= len {
          let h = hash3(data, pos)
          let prev = head[h]
          head[h] = pos
          if prev >= 0 {
            let dist = pos - prev
            if dist > 0 && dist <= 32768 {
              let max_l = if len - pos < 258 { len - pos } else { 258 }
              let mut m = 0
              while m < max_l && data[prev + m] == data[pos + m] {
                m = m + 1
              }
              if m >= 3 {
                best_len = m
                best_dist = dist
              }
            }
          }
        }
        if best_len >= 3 {
          bw.write_fixed_match(best_len, best_dist)
          // Update hash table for skipped positions (up to 4 for speed)
          let limit = if best_len < 4 { best_len } else { 4 }
          for k in 1..<limit {
            if pos + k + 3 <= len {
              head[hash3(data, pos + k)] = pos + k
            }
          }
          pos = pos + best_len
        } else {
          bw.write_fixed_lit(data[pos].to_int())
          pos = pos + 1
        }
      }
    }
  }
  // End-of-block symbol 256
  bw.write_fixed_lit(256)
}

///|
fn write_empty_stored_block(bw : BitWriter, is_final : Bool) -> Unit {
  bw.write_bits(if is_final { 1U } else { 0U }, 1)
  bw.write_bits(0U, 2) // BTYPE = 00 (stored)
  bw.align_to_byte()
  bw.buf.write_byte(b'\x00')
  bw.buf.write_byte(b'\x00')
  bw.buf.write_byte(b'\xFF')
  bw.buf.write_byte(b'\xFF')
}

///|
/// Compresses `data` into raw RFC 1951 DEFLATE bytes.
pub fn deflate_raw(data : BytesView) -> Bytes {
  let bw = BitWriter::new(capacity=data.length() / 2 + 16)
  write_deflate_fixed_block(bw, data, true)
  bw.align_to_byte()
  bw.take_bytes()
}

///|
fn write_le32_buf(buf : Buffer, v : UInt32) -> Unit {
  buf.write_byte((v & 0xFFU).to_byte())
  buf.write_byte(((v >> 8) & 0xFFU).to_byte())
  buf.write_byte(((v >> 16) & 0xFFU).to_byte())
  buf.write_byte(((v >> 24) & 0xFFU).to_byte())
}

///|
fn write_be32_buf(buf : Buffer, v : UInt32) -> Unit {
  buf.write_byte(((v >> 24) & 0xFFU).to_byte())
  buf.write_byte(((v >> 16) & 0xFFU).to_byte())
  buf.write_byte(((v >> 8) & 0xFFU).to_byte())
  buf.write_byte((v & 0xFFU).to_byte())
}

///|
/// Compresses `data` into RFC 1952 Gzip format (`Content-Encoding: gzip`).
pub fn gzip_compress(data : BytesView) -> Bytes {
  let deflated = deflate_raw(data)
  let out = Buffer(capacity=deflated.length() + 18)
  // RFC 1952 10-byte Gzip header
  out.write_bytesview(b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff"[:])
  out.write_bytesview(deflated[:])
  write_le32_buf(out, crc32(data))
  write_le32_buf(out, data.length().reinterpret_as_uint())
  out.to_bytes()
}

///|
/// Compresses `data` into RFC 1950 Zlib format (`Content-Encoding: deflate`).
pub fn zlib_compress(data : BytesView) -> Bytes {
  let deflated = deflate_raw(data)
  let out = Buffer(capacity=deflated.length() + 6)
  // CMF=0x78 (DEFLATE, 32K window), FLG=0x9C (default compression, FCHECK valid: 0x789C % 31 == 0)
  out.write_byte(b'\x78')
  out.write_byte(b'\x9c')
  out.write_bytesview(deflated[:])
  write_be32_buf(out, adler32(data))
  out.to_bytes()
}

///|
/// Streaming RFC 1952 Gzip encoder supporting incremental `Z_SYNC_FLUSH` per chunk
/// with a reused LZ77 sliding window and hash table across chunks.
pub struct GzipStreamEncoder {
  priv bw : BitWriter
  priv lz : DeflateStreamState
  priv mut header_written : Bool
  priv mut finished : Bool
  priv mut running_crc : UInt32
  priv mut total_in : UInt32
}

///|
pub fn GzipStreamEncoder::GzipStreamEncoder() -> GzipStreamEncoder {
  {
    bw: BitWriter::new(),
    lz: DeflateStreamState::new(),
    header_written: false,
    finished: false,
    running_crc: 0U,
    total_in: 0U,
  }
}

///|
/// Compresses one chunk and emits a byte-aligned sync-flushed Gzip fragment immediately.
pub fn GzipStreamEncoder::push(
  self : GzipStreamEncoder,
  chunk : BytesView,
) -> Bytes {
  if self.finished {
    return b""
  }
  if !self.header_written {
    self.bw.buf.write_bytesview(b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff"[:])
    self.header_written = true
  }
  if !chunk.is_empty() {
    self.running_crc = crc32_update(self.running_crc, chunk)
    self.total_in = self.total_in + chunk.length().reinterpret_as_uint()
    self.lz.write_fixed_blocks(self.bw, chunk, false)
    // Z_SYNC_FLUSH so downstream decoders receive the chunk immediately without waiting for EOF
    write_empty_stored_block(self.bw, false)
  }
  self.bw.take_bytes()
}

///|
/// Finalizes the Gzip stream with the terminating block, CRC-32, and ISIZE trailer.
pub fn GzipStreamEncoder::finish(self : GzipStreamEncoder) -> Bytes {
  if self.finished {
    return b""
  }
  self.finished = true
  if !self.header_written {
    self.bw.buf.write_bytesview(b"\x1f\x8b\x08\x00\x00\x00\x00\x00\x00\xff"[:])
    self.header_written = true
  }
  write_empty_stored_block(self.bw, true)
  write_le32_buf(self.bw.buf, self.running_crc)
  write_le32_buf(self.bw.buf, self.total_in)
  self.bw.take_bytes()
}

///|
/// Streaming RFC 1950 Zlib (`deflate`) encoder supporting incremental `Z_SYNC_FLUSH` per chunk
/// with a reused LZ77 sliding window and hash table across chunks.
pub struct ZlibStreamEncoder {
  priv bw : BitWriter
  priv lz : DeflateStreamState
  priv mut header_written : Bool
  priv mut finished : Bool
  priv mut running_adler : UInt32
}

///|
pub fn ZlibStreamEncoder::ZlibStreamEncoder() -> ZlibStreamEncoder {
  {
    bw: BitWriter::new(),
    lz: DeflateStreamState::new(),
    header_written: false,
    finished: false,
    running_adler: 1U,
  }
}

///|
pub fn ZlibStreamEncoder::push(
  self : ZlibStreamEncoder,
  chunk : BytesView,
) -> Bytes {
  if self.finished {
    return b""
  }
  if !self.header_written {
    self.bw.buf.write_byte(b'\x78')
    self.bw.buf.write_byte(b'\x9c')
    self.header_written = true
  }
  if !chunk.is_empty() {
    self.running_adler = adler32_update(self.running_adler, chunk)
    self.lz.write_fixed_blocks(self.bw, chunk, false)
    write_empty_stored_block(self.bw, false)
  }
  self.bw.take_bytes()
}

///|
pub fn ZlibStreamEncoder::finish(self : ZlibStreamEncoder) -> Bytes {
  if self.finished {
    return b""
  }
  self.finished = true
  if !self.header_written {
    self.bw.buf.write_byte(b'\x78')
    self.bw.buf.write_byte(b'\x9c')
    self.header_written = true
  }
  write_empty_stored_block(self.bw, true)
  write_be32_buf(self.bw.buf, self.running_adler)
  self.bw.take_bytes()
}
