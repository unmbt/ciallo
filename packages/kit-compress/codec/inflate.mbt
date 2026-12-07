///|
priv struct BitReader {
  data : BytesView
  mut byte_pos : Int32
  mut bit_buf : UInt32
  mut bit_count : Int32
}

///|
fn BitReader::new(data : BytesView) -> BitReader {
  { data, byte_pos: 0, bit_buf: 0U, bit_count: 0, }
}

///|
fn BitReader::read_bits(
  self : BitReader,
  count : Int32,
) -> UInt32 raise CompressError {
  while self.bit_count < count {
    if self.byte_pos >= self.data.length() {
      raise CompressError::CorruptStream("unexpected EOF in deflate bitstream")
    }
    self.bit_buf = self.bit_buf |
      (self.data[self.byte_pos].to_uint() << self.bit_count)
    self.byte_pos = self.byte_pos + 1
    self.bit_count = self.bit_count + 8
  }
  let mask = (1U << count) - 1U
  let val = self.bit_buf & mask
  self.bit_buf = self.bit_buf >> count
  self.bit_count = self.bit_count - count
  val
}

///|
fn BitReader::align_to_byte(self : BitReader) -> Unit {
  let drop = self.bit_count % 8
  if drop > 0 {
    self.bit_buf = self.bit_buf >> drop
    self.bit_count = self.bit_count - drop
  }
}

///|
fn BitReader::read_byte_aligned(self : BitReader) -> Byte raise CompressError {
  self.read_bits(8).to_byte()
}

///|
priv struct HuffTable {
  counts : FixedArray[Int32]
  symbols : FixedArray[Int32]
  max_bits : Int32
}

///|
fn build_huff_table(
  lengths : FixedArray[Int32],
  num_syms : Int32,
) -> HuffTable raise CompressError {
  let counts : FixedArray[Int32] = FixedArray::make(16, 0)
  let mut max_bits = 0
  for i in 0..<num_syms {
    let l = lengths[i]
    if l < 0 || l > 15 {
      raise CompressError::CorruptStream("invalid Huffman code length")
    }
    if l > 0 {
      counts[l] = counts[l] + 1
      if l > max_bits {
        max_bits = l
      }
    }
  }
  let mut left = 1
  for bits in 1..<=15 {
    left = (left << 1) - counts[bits]
    if left < 0 {
      raise CompressError::CorruptStream("oversubscribed Huffman tree")
    }
  }
  let offsets : FixedArray[Int32] = FixedArray::make(16, 0)
  let mut sum = 0
  for bits in 1..<=15 {
    offsets[bits] = sum
    sum = sum + counts[bits]
  }
  let symbols : FixedArray[Int32] = FixedArray::make(sum, 0)
  for sym in 0..<num_syms {
    let l = lengths[sym]
    if l > 0 {
      symbols[offsets[l]] = sym
      offsets[l] = offsets[l] + 1
    }
  }
  { counts, symbols, max_bits, }
}

///|
fn decode_huff(br : BitReader, table : HuffTable) -> Int32 raise CompressError {
  let mut code = 0
  let mut first = 0
  let mut index = 0
  for len in 1..<=table.max_bits {
    code = (code << 1) | br.read_bits(1).reinterpret_as_int()
    let count = table.counts[len]
    if code - count < first {
      return table.symbols[index + (code - first)]
    }
    index = index + count
    first = (first + count) << 1
  }
  raise CompressError::CorruptStream("invalid Huffman code")
}

///|
fn make_fixed_lit_table() -> HuffTable {
  let lengths : FixedArray[Int32] = FixedArray::make(288, 0)
  for i in 0..<144 {
    lengths[i] = 8
  }
  for i in 144..<256 {
    lengths[i] = 9
  }
  for i in 256..<280 {
    lengths[i] = 7
  }
  for i in 280..<288 {
    lengths[i] = 8
  }
  try! build_huff_table(lengths, 288)
}

///|
fn make_fixed_dist_table() -> HuffTable {
  let lengths : FixedArray[Int32] = FixedArray::make(32, 5)
  try! build_huff_table(lengths, 32)
}

///|
let fixed_lit_table : HuffTable = make_fixed_lit_table()

///|
let fixed_dist_table : HuffTable = make_fixed_dist_table()

///|
let cl_order : FixedArray[Int32] = [
  16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15,
]

///|
fn read_dynamic_tables(
  br : BitReader,
) -> (HuffTable, HuffTable) raise CompressError {
  let hlit = br.read_bits(5).reinterpret_as_int() + 257
  let hdist = br.read_bits(5).reinterpret_as_int() + 1
  let hclen = br.read_bits(4).reinterpret_as_int() + 4
  if hlit > 286 || hdist > 32 {
    raise CompressError::CorruptStream("invalid dynamic Huffman header")
  }
  let cl_lens : FixedArray[Int32] = FixedArray::make(19, 0)
  for i in 0..<hclen {
    cl_lens[cl_order[i]] = br.read_bits(3).reinterpret_as_int()
  }
  let cl_table = build_huff_table(cl_lens, 19)
  let total = hlit + hdist
  let all_lens : FixedArray[Int32] = FixedArray::make(total, 0)
  let mut idx = 0
  while idx < total {
    let sym = decode_huff(br, cl_table)
    if sym < 16 {
      all_lens[idx] = sym
      idx = idx + 1
    } else if sym == 16 {
      if idx == 0 {
        raise CompressError::CorruptStream("repeat code at start")
      }
      let rep = br.read_bits(2).reinterpret_as_int() + 3
      let prev = all_lens[idx - 1]
      for _k in 0..<rep {
        if idx >= total {
          raise CompressError::CorruptStream("code length overflow")
        }
        all_lens[idx] = prev
        idx = idx + 1
      }
    } else if sym == 17 {
      let rep = br.read_bits(3).reinterpret_as_int() + 3
      for _k in 0..<rep {
        if idx >= total {
          raise CompressError::CorruptStream("code length overflow")
        }
        all_lens[idx] = 0
        idx = idx + 1
      }
    } else if sym == 18 {
      let rep = br.read_bits(7).reinterpret_as_int() + 11
      for _k in 0..<rep {
        if idx >= total {
          raise CompressError::CorruptStream("code length overflow")
        }
        all_lens[idx] = 0
        idx = idx + 1
      }
    } else {
      raise CompressError::CorruptStream("invalid code length symbol")
    }
  }
  let lit_lens : FixedArray[Int32] = FixedArray::make(hlit, 0)
  for i in 0..<hlit {
    lit_lens[i] = all_lens[i]
  }
  let dist_lens : FixedArray[Int32] = FixedArray::make(hdist, 0)
  for i in 0..<hdist {
    dist_lens[i] = all_lens[hlit + i]
  }
  (build_huff_table(lit_lens, hlit), build_huff_table(dist_lens, hdist))
}

///|
fn effective_inflate_limit(
  input_len : Int32,
  max_output_bytes : Int32,
  max_ratio : Int32,
) -> Int32 raise CompressError {
  if max_output_bytes < 0 {
    raise CompressError::CorruptStream("negative max_output_bytes")
  }
  if max_ratio < 0 {
    raise CompressError::CorruptStream("negative max_ratio")
  }
  if max_ratio == 0 {
    return max_output_bytes
  }
  let base_in : Int64 = if input_len <= 0 { 1L } else { input_len.to_int64() }
  let ratio_cap = base_in * max_ratio.to_int64()
  let max_out_i64 = max_output_bytes.to_int64()
  if ratio_cap < max_out_i64 {
    ratio_cap.to_int()
  } else {
    max_output_bytes
  }
}

///|
/// Decompresses raw RFC 1951 DEFLATE bytes (supports stored, fixed, and dynamic Huffman blocks).
/// Enforces both `max_output_bytes` and optional `max_ratio` (when > 0) to abort zip bombs early.
pub fn inflate_raw(
  data : BytesView,
  max_output_bytes~ : Int32 = 67_108_864,
  max_ratio~ : Int32 = 0,
) -> Bytes raise CompressError {
  let eff_limit = effective_inflate_limit(
    data.length(),
    max_output_bytes,
    max_ratio,
  )
  let br = BitReader::new(data)
  let out : Array[Byte] = []
  let mut is_final = false
  while !is_final {
    is_final = br.read_bits(1) == 1U
    let btype = br.read_bits(2)
    if btype == 0U {
      br.align_to_byte()
      let lo = br.read_byte_aligned().to_int()
      let hi = br.read_byte_aligned().to_int()
      let nlo = br.read_byte_aligned().to_int()
      let nhi = br.read_byte_aligned().to_int()
      let len = lo | (hi << 8)
      let nlen = nlo | (nhi << 8)
      if (len ^ 0xFFFF) != nlen {
        raise CompressError::CorruptStream("stored block length mismatch")
      }
      if len > eff_limit - out.length() {
        raise CompressError::OutputLimitExceeded(limit=eff_limit)
      }
      for _i in 0..<len {
        out.push(br.read_byte_aligned())
      }
    } else if btype == 1U || btype == 2U {
      let (lit_table, dist_table) = if btype == 1U {
        (fixed_lit_table, fixed_dist_table)
      } else {
        read_dynamic_tables(br)
      }
      for ;; {
        let sym = decode_huff(br, lit_table)
        if sym < 256 {
          if out.length() >= eff_limit {
            raise CompressError::OutputLimitExceeded(limit=eff_limit)
          }
          out.push(sym.to_byte())
        } else if sym == 256 {
          break
        } else if sym <= 285 {
          let l_idx = sym - 257
          let length = len_base[l_idx] +
            (if len_extra[l_idx] > 0 {
              br.read_bits(len_extra[l_idx]).reinterpret_as_int()
            } else {
              0
            })
          let d_idx = decode_huff(br, dist_table)
          if d_idx < 0 || d_idx >= 30 {
            raise CompressError::CorruptStream("invalid distance symbol")
          }
          let dist = dist_base[d_idx] +
            (if dist_extra[d_idx] > 0 {
              br.read_bits(dist_extra[d_idx]).reinterpret_as_int()
            } else {
              0
            })
          if dist <= 0 || dist > out.length() {
            raise CompressError::CorruptStream("invalid LZ77 back-reference")
          }
          if length > eff_limit - out.length() {
            raise CompressError::OutputLimitExceeded(limit=eff_limit)
          }
          for _k in 0..<length {
            let b = out[out.length() - dist]
            out.push(b)
          }
        } else {
          raise CompressError::CorruptStream("invalid literal/length symbol")
        }
      }
    } else {
      raise CompressError::CorruptStream("reserved deflate block type 3")
    }
  }
  Bytes::from_array(out)
}

///|
fn read_le32(data : BytesView, off : Int32) -> UInt32 {
  data[off].to_uint() |
  (data[off + 1].to_uint() << 8) |
  (data[off + 2].to_uint() << 16) |
  (data[off + 3].to_uint() << 24)
}

///|
fn read_be32(data : BytesView, off : Int32) -> UInt32 {
  (data[off].to_uint() << 24) |
  (data[off + 1].to_uint() << 16) |
  (data[off + 2].to_uint() << 8) |
  data[off + 3].to_uint()
}

///|
/// Decompresses RFC 1952 Gzip bytes and verifies CRC-32 and ISIZE trailers.
/// Enforces both `max_output_bytes` and optional `max_ratio` (when > 0) against total input size.
pub fn gzip_decompress(
  data : BytesView,
  max_output_bytes~ : Int32 = 67_108_864,
  max_ratio~ : Int32 = 0,
) -> Bytes raise CompressError {
  let eff_limit = effective_inflate_limit(
    data.length(),
    max_output_bytes,
    max_ratio,
  )
  if data.length() < 18 ||
    data[0] != b'\x1f' ||
    data[1] != b'\x8b' ||
    data[2] != b'\x08' {
    raise CompressError::InvalidHeader("not a valid gzip stream")
  }
  let flg = data[3].to_int()
  if (flg & 0xE0) != 0 {
    raise CompressError::InvalidHeader("reserved gzip flags set")
  }
  let mut pos = 10
  if (flg & 0x04) != 0 {
    if pos + 2 > data.length() - 8 {
      raise CompressError::InvalidHeader("truncated gzip FEXTRA")
    }
    let xlen = data[pos].to_int() | (data[pos + 1].to_int() << 8)
    pos = pos + 2 + xlen
    if pos > data.length() - 8 {
      raise CompressError::InvalidHeader("truncated gzip FEXTRA")
    }
  }
  if (flg & 0x08) != 0 {
    while pos < data.length() - 8 && data[pos] != b'\x00' {
      pos = pos + 1
    }
    if pos >= data.length() - 8 {
      raise CompressError::InvalidHeader("unterminated gzip FNAME")
    }
    pos = pos + 1
  }
  if (flg & 0x10) != 0 {
    while pos < data.length() - 8 && data[pos] != b'\x00' {
      pos = pos + 1
    }
    if pos >= data.length() - 8 {
      raise CompressError::InvalidHeader("unterminated gzip FCOMMENT")
    }
    pos = pos + 1
  }
  if (flg & 0x02) != 0 {
    if pos + 2 > data.length() - 8 {
      raise CompressError::InvalidHeader("truncated gzip FHCRC")
    }
    let expected_hcrc = data[pos].to_uint() | (data[pos + 1].to_uint() << 8)
    let actual_hcrc = crc32(data[:pos]) & 0xFFFFU
    if actual_hcrc != expected_hcrc {
      raise CompressError::ChecksumMismatch(
        expected=expected_hcrc,
        actual=actual_hcrc,
      )
    }
    pos = pos + 2
  }
  if pos > data.length() - 8 {
    raise CompressError::InvalidHeader("truncated gzip header")
  }
  let payload = data[pos:data.length() - 8]
  let out = inflate_raw(payload, max_output_bytes=eff_limit)
  let expected_crc = read_le32(data, data.length() - 8)
  let actual_crc = crc32(out[:])
  if actual_crc != expected_crc {
    raise CompressError::ChecksumMismatch(
      expected=expected_crc,
      actual=actual_crc,
    )
  }
  let expected_size = read_le32(data, data.length() - 4)
  let actual_size = out.length().reinterpret_as_uint()
  if actual_size != expected_size {
    raise CompressError::CorruptStream("gzip ISIZE mismatch")
  }
  out
}

///|
/// Decompresses RFC 1950 Zlib (`deflate`) bytes and verifies Adler-32 trailer.
/// Enforces both `max_output_bytes` and optional `max_ratio` (when > 0) against total input size.
pub fn zlib_decompress(
  data : BytesView,
  max_output_bytes~ : Int32 = 67_108_864,
  max_ratio~ : Int32 = 0,
) -> Bytes raise CompressError {
  let eff_limit = effective_inflate_limit(
    data.length(),
    max_output_bytes,
    max_ratio,
  )
  if data.length() < 6 {
    raise CompressError::InvalidHeader("zlib stream too short")
  }
  let cmf = data[0].to_int()
  let flg = data[1].to_int()
  if (cmf & 0x0F) != 8 || cmf >> 4 > 7 || ((cmf << 8) | flg) % 31 != 0 {
    raise CompressError::InvalidHeader("invalid zlib header")
  }
  if (flg & 0x20) != 0 {
    raise CompressError::InvalidHeader("unsupported zlib preset dictionary")
  }
  let pos = 2
  if pos > data.length() - 4 {
    raise CompressError::InvalidHeader("truncated zlib header")
  }
  let out = inflate_raw(data[pos:data.length() - 4], max_output_bytes=eff_limit)
  let expected_adler = read_be32(data, data.length() - 4)
  let actual_adler = adler32(out[:])
  if actual_adler != expected_adler {
    raise CompressError::ChecksumMismatch(
      expected=expected_adler,
      actual=actual_adler,
    )
  }
  out
}
