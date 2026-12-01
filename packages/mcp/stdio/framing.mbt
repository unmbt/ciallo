///|
priv enum BoundedLine {
  Line(Bytes)
  TooLarge
  Eof
}

///|
fn is_blank_ascii(bytes : Array[Byte]) -> Bool {
  for b in bytes {
    if b != b' ' && b != b'\t' && b != b'\r' && b != b'\n' {
      return false
    }
  }
  true
}

///|
/// Reads a single newline-delimited frame from `reader` with a hard `max_bytes`
/// cap to prevent OOM on unbounded lines. Strips trailing `\r` (CRLF) and skips blank lines.
async fn read_bounded_line(
  reader : &@io.BinaryReader,
  max_bytes : Int32,
) -> BoundedLine {
  let buf : Array[Byte] = []
  let mut too_large = false
  for ;; {
    let view_opt = reader.peek() catch { _ => None }
    match view_opt {
      None =>
        if too_large {
          return TooLarge
        } else {
          if !buf.is_empty() && buf[buf.length() - 1] == b'\r' {
            ignore(buf.pop())
          }
          if is_blank_ascii(buf) {
            return Eof
          }
          return Line(Bytes::from_array(buf))
        }
      Some(view) => {
        let len = view.length()
        let mut nl_idx = -1
        for i = 0; i < len; i = i + 1 {
          if view[i] == b'\n' {
            nl_idx = i
            break
          }
        }
        if nl_idx >= 0 {
          if !too_large {
            if buf.length() + nl_idx > max_bytes {
              too_large = true
              buf.clear()
            } else {
              for i = 0; i < nl_idx; i = i + 1 {
                buf.push(view[i])
              }
            }
          }
          reader.drop_exactly(nl_idx + 1) catch {
            _ => ()
          }
          if too_large {
            return TooLarge
          }
          if !buf.is_empty() && buf[buf.length() - 1] == b'\r' {
            ignore(buf.pop())
          }
          if is_blank_ascii(buf) {
            buf.clear()
            continue
          }
          return Line(Bytes::from_array(buf))
        } else {
          if !too_large {
            if buf.length() + len > max_bytes {
              too_large = true
              buf.clear()
            } else {
              for i = 0; i < len; i = i + 1 {
                buf.push(view[i])
              }
            }
          }
          reader.drop_exactly(len) catch {
            _ => return Eof
          }
        }
      }
    }
  }
}

///|
/// Encodes a JSON-RPC 2.0 object as a compact single-line UTF-8 frame terminated by `\n`.
pub fn encode_jsonrpc_frame(msg : Json) -> Bytes {
  @utf8.encode(msg.stringify() + "\n")
}

///|
/// Canonicalizes a JSON-RPC request `id` (`String` or `Number`) into a lookup key.
/// Rejects `Null`, `Bool`, `Object`, and `Array`.
pub fn request_id_key(id : Json) -> String? {
  match id {
    String(s) => Some("s:\{s}")
    Number(n, ..) => {
      let i = n.to_int64()
      if i.to_double() == n {
        Some("n:\{i}")
      } else {
        Some("n:\{n}")
      }
    }
    _ => None
  }
}
