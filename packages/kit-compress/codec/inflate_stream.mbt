///|
let inflate_window_size : Int32 = 32768

///|
let inflate_window_mask : Int32 = 32767

///|
priv enum InflateState {
  BlockHeader
  StoredHeader
  StoredCopy(Int32)
  DynHeader
  DynCodeLens(Int32)
  DynLengths(Int32)
  DynRepeat(Int32, Int32, Int32)
  HuffLitLen
  HuffLenExtra(Int32)
  HuffDist(Int32)
  HuffDistExtra(Int32, Int32)
  Done
}

///|
fn try_decode_huff_streaming(
  bit_buf : UInt64,
  bit_count : Int32,
  table : HuffTable,
) -> (Int32, Int32)? raise CompressError {
  if table.max_bits <= 0 {
    raise CompressError::CorruptStream("empty Huffman table")
  }
  let mut code = 0
  let mut first = 0
  let mut index = 0
  for len in 1..<=table.max_bits {
    if len > bit_count {
      return None
    }
    let bit = ((bit_buf >> (len - 1)) & 1UL).to_int()
    code = (code << 1) | bit
    let count = table.counts[len]
    if code - count < first {
      return Some((table.symbols[index + (code - first)], len))
    }
    index = index + count
    first = (first + count) << 1
  }
  raise CompressError::CorruptStream("invalid Huffman code")
}

///|
/// Streaming RFC 1951 raw DEFLATE decoder with strictly bounded memory (~32 KiB sliding window
/// + fixed staging buffer) and built-in zip-bomb protection (`max_output_bytes` and `max_ratio`).
///
/// Designed for large compressed entries (e.g. XLSX worksheets / ZIP entries) where buffering
/// the entire decompressed payload in memory would risk OOM. Supports arbitrary chunk boundaries
/// down to 1 byte per `push`, and reusable instances via `reset()`.
pub struct InflateStreamDecoder {
  priv max_output_bytes : Int32
  priv max_ratio : Int32
  priv chunk_size : Int32
  priv window : FixedArray[Byte]
  priv out_buf : FixedArray[Byte]
  priv cl_lens : FixedArray[Int32]
  priv code_lens : FixedArray[Int32]
  priv mut state : InflateState
  priv mut is_final_block : Bool
  priv mut bit_buf : UInt64
  priv mut bit_count : Int32
  priv mut win_pos : Int32
  priv mut win_filled : Int32
  priv mut out_len : Int32
  priv mut dyn_hlit : Int32
  priv mut dyn_hdist : Int32
  priv mut dyn_hclen : Int32
  priv mut cl_table : HuffTable
  priv mut lit_table : HuffTable
  priv mut dist_table : HuffTable
  priv mut total_in_bytes : Int64
  priv mut total_out_bytes : Int64
  priv mut failed : Bool
}

///|
pub fn InflateStreamDecoder::InflateStreamDecoder(
  max_output_bytes~ : Int32 = 67_108_864,
  max_ratio~ : Int32 = 0,
  chunk_size~ : Int32 = 16384,
) -> InflateStreamDecoder {
  let effective_chunk = if chunk_size < 1 {
    1
  } else if chunk_size > 1_048_576 {
    1_048_576
  } else {
    chunk_size
  }
  {
    max_output_bytes,
    max_ratio,
    chunk_size: effective_chunk,
    window: FixedArray::make(inflate_window_size, b'\x00'),
    out_buf: FixedArray::make(effective_chunk, b'\x00'),
    cl_lens: FixedArray::make(19, 0),
    code_lens: FixedArray::make(320, 0),
    state: BlockHeader,
    is_final_block: false,
    bit_buf: 0UL,
    bit_count: 0,
    win_pos: 0,
    win_filled: 0,
    out_len: 0,
    dyn_hlit: 0,
    dyn_hdist: 0,
    dyn_hclen: 0,
    cl_table: fixed_dist_table,
    lit_table: fixed_lit_table,
    dist_table: fixed_dist_table,
    total_in_bytes: 0L,
    total_out_bytes: 0L,
    failed: false,
  }
}

///|
/// Returns `true` once the final DEFLATE block has been completely decoded.
pub fn InflateStreamDecoder::is_finished(self : InflateStreamDecoder) -> Bool {
  self.state is Done
}

///|
/// Returns total compressed bytes pushed so far.
pub fn InflateStreamDecoder::total_in(self : InflateStreamDecoder) -> Int64 {
  self.total_in_bytes
}

///|
/// Returns total decompressed bytes emitted so far.
pub fn InflateStreamDecoder::total_out(self : InflateStreamDecoder) -> Int64 {
  self.total_out_bytes
}

///|
/// Resets the decoder to its initial state so its internal 32 KiB window and staging
/// buffers can be reused for another DEFLATE stream without reallocating.
pub fn InflateStreamDecoder::reset(self : InflateStreamDecoder) -> Unit {
  self.state = BlockHeader
  self.is_final_block = false
  self.bit_buf = 0UL
  self.bit_count = 0
  self.win_pos = 0
  self.win_filled = 0
  self.out_len = 0
  self.dyn_hlit = 0
  self.dyn_hdist = 0
  self.dyn_hclen = 0
  self.cl_table = fixed_dist_table
  self.lit_table = fixed_lit_table
  self.dist_table = fixed_dist_table
  self.total_in_bytes = 0L
  self.total_out_bytes = 0L
  self.failed = false
}

///|
fn InflateStreamDecoder::validate_config(
  self : InflateStreamDecoder,
) -> Unit raise CompressError {
  if self.max_output_bytes < 0 {
    self.failed = true
    raise CompressError::CorruptStream("negative max_output_bytes")
  }
  if self.max_ratio < 0 {
    self.failed = true
    raise CompressError::CorruptStream("negative max_ratio")
  }
}

///|
fn InflateStreamDecoder::check_output_limits(
  self : InflateStreamDecoder,
  add_bytes : Int32,
) -> Unit raise CompressError {
  let next_out = self.total_out_bytes + add_bytes.to_int64()
  let max_out_i64 = self.max_output_bytes.to_int64()
  if next_out > max_out_i64 {
    self.failed = true
    raise CompressError::OutputLimitExceeded(limit=self.max_output_bytes)
  }
  if self.max_ratio > 0 {
    let base_in = if self.total_in_bytes < 1L {
      1L
    } else {
      self.total_in_bytes
    }
    let ratio_cap = base_in * self.max_ratio.to_int64()
    if next_out > ratio_cap {
      self.failed = true
      let eff_limit = if ratio_cap < max_out_i64 {
        ratio_cap.to_int()
      } else {
        self.max_output_bytes
      }
      raise CompressError::OutputLimitExceeded(limit=eff_limit)
    }
  }
}

///|
fn InflateStreamDecoder::flush_staging(
  self : InflateStreamDecoder,
  emitted : Array[Bytes],
) -> Unit {
  if self.out_len > 0 {
    let len = self.out_len
    let slice = Bytes::makei(len, i => self.out_buf[i])
    emitted.push(slice)
    self.out_len = 0
  }
}

///|
fn InflateStreamDecoder::emit_byte_unchecked(
  self : InflateStreamDecoder,
  b : Byte,
  emitted : Array[Bytes],
) -> Unit {
  self.window[self.win_pos] = b
  self.win_pos = (self.win_pos + 1) & inflate_window_mask
  if self.win_filled < inflate_window_size {
    self.win_filled = self.win_filled + 1
  }
  self.out_buf[self.out_len] = b
  self.out_len = self.out_len + 1
  self.total_out_bytes = self.total_out_bytes + 1L
  if self.out_len >= self.chunk_size {
    self.flush_staging(emitted)
  }
}

///|
fn InflateStreamDecoder::copy_lz77(
  self : InflateStreamDecoder,
  length : Int32,
  dist : Int32,
  emitted : Array[Bytes],
) -> Unit raise CompressError {
  if dist <= 0 || dist > self.win_filled {
    self.failed = true
    raise CompressError::CorruptStream("invalid LZ77 back-reference")
  }
  self.check_output_limits(length)
  for _k in 0..<length {
    let src = (self.win_pos - dist) & inflate_window_mask
    let b = self.window[src]
    self.emit_byte_unchecked(b, emitted)
  }
}

///|
fn InflateStreamDecoder::fail(
  self : InflateStreamDecoder,
  msg : String,
) -> CompressError {
  self.failed = true
  CompressError::CorruptStream(msg)
}

///|
/// Feeds a chunk of raw RFC 1951 DEFLATE bytes and returns 0 or more bounded decompressed
/// output chunks (`<= chunk_size` bytes each).
pub fn InflateStreamDecoder::push(
  self : InflateStreamDecoder,
  chunk : BytesView,
) -> Array[Bytes] raise CompressError {
  if self.failed {
    raise CompressError::CorruptStream(
      "decoder is in error state; call reset() to reuse",
    )
  }
  errdefer {
    self.failed = true
  }
  self.validate_config()
  if self.state is Done {
    return []
  }
  let chunk_len = chunk.length()
  self.total_in_bytes = self.total_in_bytes + chunk_len.to_int64()
  let emitted : Array[Bytes] = []
  let mut pos = 0
  let refill = () => {
    while self.bit_count <= 56 && pos < chunk_len {
      self.bit_buf = self.bit_buf | (chunk[pos].to_uint64() << self.bit_count)
      self.bit_count = self.bit_count + 8
      pos = pos + 1
    }
  }
  for ;; {
    match self.state {
      Done => break
      StoredCopy(remaining) => {
        let mut rem = remaining
        while rem > 0 && self.bit_count >= 8 {
          self.check_output_limits(1)
          let b = (self.bit_buf & 0xFFUL).to_byte()
          self.bit_buf = self.bit_buf >> 8
          self.bit_count = self.bit_count - 8
          self.emit_byte_unchecked(b, emitted)
          rem = rem - 1
        }
        let avail = chunk_len - pos
        let batch = if rem < avail { rem } else { avail }
        if batch > 0 {
          self.check_output_limits(batch)
          for _k in 0..<batch {
            self.emit_byte_unchecked(chunk[pos], emitted)
            pos = pos + 1
          }
          rem = rem - batch
        }
        if rem == 0 {
          self.state = if self.is_final_block { Done } else { BlockHeader }
        } else {
          self.state = StoredCopy(rem)
          break
        }
      }
      BlockHeader => {
        refill()
        if self.bit_count < 3 {
          break
        }
        let hdr = (self.bit_buf & 7UL).to_int()
        self.bit_buf = self.bit_buf >> 3
        self.bit_count = self.bit_count - 3
        self.is_final_block = (hdr & 1) == 1
        let btype = (hdr >> 1) & 3
        if btype == 0 {
          let drop = self.bit_count % 8
          if drop > 0 {
            self.bit_buf = self.bit_buf >> drop
            self.bit_count = self.bit_count - drop
          }
          self.state = StoredHeader
        } else if btype == 1 {
          self.lit_table = fixed_lit_table
          self.dist_table = fixed_dist_table
          self.state = HuffLitLen
        } else if btype == 2 {
          self.state = DynHeader
        } else {
          raise self.fail("reserved deflate block type 3")
        }
      }
      StoredHeader => {
        refill()
        if self.bit_count < 32 {
          break
        }
        let len = (self.bit_buf & 0xFFFFUL).to_int()
        let nlen = ((self.bit_buf >> 16) & 0xFFFFUL).to_int()
        self.bit_buf = self.bit_buf >> 32
        self.bit_count = self.bit_count - 32
        if (len ^ 0xFFFF) != nlen {
          raise self.fail("stored block length mismatch")
        }
        if len == 0 {
          self.state = if self.is_final_block { Done } else { BlockHeader }
        } else {
          self.state = StoredCopy(len)
        }
      }
      DynHeader => {
        refill()
        if self.bit_count < 14 {
          break
        }
        let hlit = (self.bit_buf & 0x1FUL).to_int() + 257
        let hdist = ((self.bit_buf >> 5) & 0x1FUL).to_int() + 1
        let hclen = ((self.bit_buf >> 10) & 0x0FUL).to_int() + 4
        self.bit_buf = self.bit_buf >> 14
        self.bit_count = self.bit_count - 14
        if hlit > 286 || hdist > 32 {
          raise self.fail("invalid dynamic Huffman header")
        }
        self.dyn_hlit = hlit
        self.dyn_hdist = hdist
        self.dyn_hclen = hclen
        for i in 0..<19 {
          self.cl_lens[i] = 0
        }
        self.state = DynCodeLens(0)
      }
      DynCodeLens(start_idx) => {
        let mut idx = start_idx
        let mut need_more = false
        while idx < self.dyn_hclen {
          refill()
          if self.bit_count < 3 {
            need_more = true
            break
          }
          self.cl_lens[cl_order[idx]] = (self.bit_buf & 7UL).to_int()
          self.bit_buf = self.bit_buf >> 3
          self.bit_count = self.bit_count - 3
          idx = idx + 1
        }
        if need_more {
          self.state = DynCodeLens(idx)
          break
        }
        self.cl_table = build_huff_table(self.cl_lens, 19)
        let total = self.dyn_hlit + self.dyn_hdist
        for i in 0..<total {
          self.code_lens[i] = 0
        }
        self.state = DynLengths(0)
      }
      DynLengths(start_idx) => {
        let total = self.dyn_hlit + self.dyn_hdist
        let mut idx = start_idx
        let mut transitioned = false
        while idx < total {
          refill()
          let decoded = try_decode_huff_streaming(
            self.bit_buf,
            self.bit_count,
            self.cl_table,
          )
          match decoded {
            None => {
              self.state = DynLengths(idx)
              transitioned = true
              break
            }
            Some((sym, bits_used)) => {
              self.bit_buf = self.bit_buf >> bits_used
              self.bit_count = self.bit_count - bits_used
              if sym < 16 {
                self.code_lens[idx] = sym
                idx = idx + 1
              } else if sym == 16 || sym == 17 || sym == 18 {
                if sym == 16 && idx == 0 {
                  raise self.fail("repeat code at start")
                }
                self.state = DynRepeat(idx, sym, total)
                transitioned = true
                break
              } else {
                raise self.fail("invalid code length symbol")
              }
            }
          }
        }
        if transitioned {
          if self.state is DynLengths(_) {
            break
          }
        } else {
          if self.code_lens[256] == 0 {
            raise self.fail(
              "missing end-of-block symbol in dynamic Huffman table",
            )
          }
          let lit_lens : FixedArray[Int32] = FixedArray::make(self.dyn_hlit, 0)
          for i in 0..<self.dyn_hlit {
            lit_lens[i] = self.code_lens[i]
          }
          let dist_lens : FixedArray[Int32] = FixedArray::make(
            self.dyn_hdist,
            0,
          )
          for i in 0..<self.dyn_hdist {
            dist_lens[i] = self.code_lens[self.dyn_hlit + i]
          }
          self.lit_table = build_huff_table(lit_lens, self.dyn_hlit)
          self.dist_table = build_huff_table(dist_lens, self.dyn_hdist)
          self.state = HuffLitLen
        }
      }
      DynRepeat(idx, sym, total) => {
        refill()
        let (extra_bits, base_rep) = if sym == 16 {
          (2, 3)
        } else if sym == 17 {
          (3, 3)
        } else {
          (7, 11)
        }
        if self.bit_count < extra_bits {
          break
        }
        let mask = (1UL << extra_bits) - 1UL
        let rep = (self.bit_buf & mask).to_int() + base_rep
        self.bit_buf = self.bit_buf >> extra_bits
        self.bit_count = self.bit_count - extra_bits
        if idx + rep > total {
          raise self.fail("code length overflow")
        }
        let fill_val = if sym == 16 { self.code_lens[idx - 1] } else { 0 }
        for k in 0..<rep {
          self.code_lens[idx + k] = fill_val
        }
        self.state = DynLengths(idx + rep)
      }
      HuffLitLen => {
        refill()
        let decoded = try_decode_huff_streaming(
          self.bit_buf,
          self.bit_count,
          self.lit_table,
        )
        match decoded {
          None => break
          Some((sym, bits_used)) => {
            self.bit_buf = self.bit_buf >> bits_used
            self.bit_count = self.bit_count - bits_used
            if sym < 256 {
              self.check_output_limits(1)
              self.emit_byte_unchecked(sym.to_byte(), emitted)
            } else if sym == 256 {
              self.state = if self.is_final_block { Done } else { BlockHeader }
            } else if sym <= 285 {
              let l_idx = sym - 257
              if len_extra[l_idx] == 0 {
                self.state = HuffDist(len_base[l_idx])
              } else {
                self.state = HuffLenExtra(l_idx)
              }
            } else {
              raise self.fail("invalid literal/length symbol")
            }
          }
        }
      }
      HuffLenExtra(l_idx) => {
        refill()
        let extra = len_extra[l_idx]
        if self.bit_count < extra {
          break
        }
        let mask = (1UL << extra) - 1UL
        let length = len_base[l_idx] + (self.bit_buf & mask).to_int()
        self.bit_buf = self.bit_buf >> extra
        self.bit_count = self.bit_count - extra
        self.state = HuffDist(length)
      }
      HuffDist(length) => {
        refill()
        let decoded = try_decode_huff_streaming(
          self.bit_buf,
          self.bit_count,
          self.dist_table,
        )
        match decoded {
          None => break
          Some((d_idx, bits_used)) => {
            self.bit_buf = self.bit_buf >> bits_used
            self.bit_count = self.bit_count - bits_used
            if d_idx < 0 || d_idx >= 30 {
              raise self.fail("invalid distance symbol")
            }
            if dist_extra[d_idx] == 0 {
              self.copy_lz77(length, dist_base[d_idx], emitted)
              self.state = HuffLitLen
            } else {
              self.state = HuffDistExtra(length, d_idx)
            }
          }
        }
      }
      HuffDistExtra(length, d_idx) => {
        refill()
        let extra = dist_extra[d_idx]
        if self.bit_count < extra {
          break
        }
        let mask = (1UL << extra) - 1UL
        let dist = dist_base[d_idx] + (self.bit_buf & mask).to_int()
        self.bit_buf = self.bit_buf >> extra
        self.bit_count = self.bit_count - extra
        self.copy_lz77(length, dist, emitted)
        self.state = HuffLitLen
      }
    }
  }
  self.flush_staging(emitted)
  emitted
}

///|
/// Verifies that the DEFLATE stream reached its final block cleanly.
/// Raises `CompressError::CorruptStream` if the stream was truncated before completion
/// or previously entered an error state.
pub fn InflateStreamDecoder::finish(
  self : InflateStreamDecoder,
) -> Unit raise CompressError {
  if self.failed {
    raise CompressError::CorruptStream(
      "decoder is in error state; call reset() to reuse",
    )
  }
  self.validate_config()
  if !(self.state is Done) {
    self.failed = true
    raise CompressError::CorruptStream("truncated deflate stream")
  }
}
