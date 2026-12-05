///|
const DEFAULT_MAX_PACK_FILE_BYTES : Int64 = 33_554_432L

///|
/// Errors raised during ESM bytecode or static asset packing and `--check` verification.
#non_exhaustive
#derive(Debug, Eq)
pub(all) suberror PackError {
  InvalidArgument(String)
  IoError(String)
  CompileFailed(specifier~ : String, message~ : String)
  EntryNotFound(String)
  EmptyInput(String)
  DriftDetected(path~ : String, reason~ : String)
}

///|
pub extend PackError with Debug::{to_repr}

///|
/// Options controlling QuickJS ESM bytecode bundling and generated MoonBit/C bindings.
#derive(Debug, Eq)
pub(all) struct EsmPackOptions {
  /// Optional entry module specifier (e.g. `"/entry.mjs"`). When `None`, auto-detects
  /// `/index.mjs`, `/entry.mjs`, `/server.mjs`, `/index.js`, `/entry.js`, `/server.js`,
  /// or the sole module when only one file is present.
  entry_specifier : String?
  /// Name of the generated MoonBit function returning `EmbeddedQjsBundle`.
  fn_name : String
  /// Package alias used in generated `.mbt` code for `unmbt/ciallo-ssr-qjs` (default `"ssr_qjs"`).
  qjs_alias : String
  /// Optional C symbol prefix; when `Some(prefix)`, emits a companion C `.rodata` file
  /// containing `static const uint8_t` bytecode arrays alongside `extern "c"` MoonBit bindings.
  /// When `None`, emits a self-contained pure `.mbt` file using immutable `Bytes` literals.
  c_symbol_prefix : String?
  /// Maximum single input file size in bytes (default 32 MiB).
  max_file_bytes : Int64
}

///|
pub extend EsmPackOptions with Debug::{to_repr}

///|
pub fn EsmPackOptions::EsmPackOptions(
  entry_specifier? : String,
  fn_name~ : String = "embedded_qjs_bundle",
  qjs_alias~ : String = "ssr_qjs",
  c_symbol_prefix? : String,
  max_file_bytes~ : Int64 = DEFAULT_MAX_PACK_FILE_BYTES,
) -> EsmPackOptions {
  {
    entry_specifier,
    fn_name,
    qjs_alias,
    c_symbol_prefix,
    max_file_bytes: if max_file_bytes < 1L {
      DEFAULT_MAX_PACK_FILE_BYTES
    } else {
      max_file_bytes
    },
  }
}

///|
/// Output produced by compiling an ESM module tree into embedded QuickJS bytecode.
pub(all) struct GeneratedQjsBundle {
  entry_specifier : String
  module_count : Int32
  total_bytecode_bytes : Int64
  mbt_source : String
  c_source : String?
  bundle : @ssr_qjs.EmbeddedQjsBundle
}

///|
/// Options controlling `--assets-only` static asset precompression and `MemoryAssetSource` codegen.
#derive(Debug, Eq)
pub(all) struct AssetsPackOptions {
  /// Name of the generated MoonBit function returning `MemoryAssetSource`.
  fn_name : String
  /// Package alias used in generated `.mbt` code for `unmbt/ciallo-static` (or `vfs`, default `"static"`).
  static_alias : String
  /// Whether to precompress compressible assets with gzip when no `.gz` companion exists on disk.
  precompress_gzip : Bool
  /// Minimum raw byte length before attempting automatic gzip precompression (default 256).
  min_gzip_bytes : Int32
  /// Maximum single input file size in bytes (default 32 MiB).
  max_file_bytes : Int64
}

///|
pub extend AssetsPackOptions with Debug::{to_repr}

///|
pub fn AssetsPackOptions::AssetsPackOptions(
  fn_name~ : String = "embedded_public_assets",
  static_alias~ : String = "static",
  precompress_gzip~ : Bool = true,
  min_gzip_bytes~ : Int32 = 256,
  max_file_bytes~ : Int64 = DEFAULT_MAX_PACK_FILE_BYTES,
) -> AssetsPackOptions {
  {
    fn_name,
    static_alias,
    precompress_gzip,
    min_gzip_bytes: if min_gzip_bytes < 0 {
      0
    } else {
      min_gzip_bytes
    },
    max_file_bytes: if max_file_bytes < 1L {
      DEFAULT_MAX_PACK_FILE_BYTES
    } else {
      max_file_bytes
    },
  }
}

///|
/// Metadata summary for a single packed static asset.
#derive(Debug, Eq)
pub(all) struct PackedAssetSummary {
  path : String
  content_type : String
  etag : String
  raw_bytes : Int32
  br_bytes : Int32?
  gzip_bytes : Int32?
}

///|
pub extend PackedAssetSummary with Debug::{to_repr}

///|
/// Output produced by `--assets-only` static asset packing.
pub(all) struct GeneratedAssets {
  assets : Array[@vfs.EmbeddedAsset]
  summaries : Array[PackedAssetSummary]
  mbt_source : String
}

///|
fn is_ascii_lower(ch : Char) -> Bool {
  ch >= 'a' && ch <= 'z'
}

///|
fn is_ascii_alpha(ch : Char) -> Bool {
  (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')
}

///|
fn is_ascii_digit(ch : Char) -> Bool {
  ch >= '0' && ch <= '9'
}

///|
fn is_reserved_mbt_ident(ident : String) -> Bool {
  match ident {
    "abstract"
    | "and"
    | "as"
    | "async"
    | "break"
    | "catch"
    | "const"
    | "continue"
    | "declare"
    | "defer"
    | "else"
    | "enum"
    | "enumview"
    | "extend"
    | "extern"
    | "false"
    | "fn"
    | "fnalias"
    | "for"
    | "guard"
    | "if"
    | "impl"
    | "import"
    | "in"
    | "init"
    | "interface"
    | "is"
    | "let"
    | "letrec"
    | "loop"
    | "main"
    | "match"
    | "module"
    | "mut"
    | "noraise"
    | "not"
    | "open"
    | "or"
    | "override"
    | "package"
    | "priv"
    | "pub"
    | "raise"
    | "readonly"
    | "return"
    | "self"
    | "Self"
    | "struct"
    | "suberror"
    | "test"
    | "trait"
    | "traitalias"
    | "true"
    | "try"
    | "type"
    | "typealias"
    | "use"
    | "using"
    | "virtual"
    | "where"
    | "while"
    | "with" => true
    _ => false
  }
}

///|
fn validate_mbt_ident(label : String, raw : String) -> Unit raise PackError {
  if raw.is_empty() || raw == "_" {
    raise PackError::InvalidArgument(
      "\{label} must be a valid non-wildcard MoonBit identifier",
    )
  }
  let mut idx = 0
  for ch in raw {
    if idx == 0 {
      if !(is_ascii_lower(ch) || ch == '_') {
        raise PackError::InvalidArgument(
          "\{label} '\{raw}' must start with a lowercase ASCII letter or '_'",
        )
      }
    } else if !(is_ascii_alpha(ch) || is_ascii_digit(ch) || ch == '_') {
      raise PackError::InvalidArgument(
        "\{label} '\{raw}' contains invalid identifier character '\{ch}'",
      )
    }
    idx = idx + 1
  }
  if is_reserved_mbt_ident(raw) {
    raise PackError::InvalidArgument(
      "\{label} '\{raw}' is a reserved MoonBit keyword",
    )
  }
}

///|
fn validate_package_alias(label : String, raw : String) -> Unit raise PackError {
  if raw.is_empty() || raw == "_" {
    raise PackError::InvalidArgument(
      "\{label} must be a valid non-wildcard package alias",
    )
  }
  let mut idx = 0
  for ch in raw {
    if idx == 0 {
      if !(is_ascii_lower(ch) || ch == '_') {
        raise PackError::InvalidArgument(
          "\{label} '\{raw}' must start with a lowercase ASCII letter or '_'",
        )
      }
    } else if !(is_ascii_alpha(ch) || is_ascii_digit(ch) || ch == '_') {
      raise PackError::InvalidArgument(
        "\{label} '\{raw}' contains invalid alias character '\{ch}'",
      )
    }
    idx = idx + 1
  }
  if is_reserved_mbt_ident(raw) {
    raise PackError::InvalidArgument(
      "\{label} '\{raw}' is a reserved MoonBit keyword",
    )
  }
}

///|
fn sanitize_line_comment(raw : String) -> String {
  let sb = StringBuilder(capacity=raw.length())
  for ch in raw {
    if ch == '\r' || ch == '\n' {
      sb.write_char(' ')
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

///|
fn sanitize_c_comment(raw : String) -> String {
  let single = sanitize_line_comment(raw)
  let sb = StringBuilder(capacity=single.length() + 4)
  let mut prev_star = false
  for ch in single {
    if prev_star && ch == '/' {
      sb.write_char(' ')
      sb.write_char('/')
      prev_star = false
    } else {
      sb.write_char(ch)
      prev_star = ch == '*'
    }
  }
  sb.to_string()
}

///|
fn validate_c_prefix(raw : String) -> Unit raise PackError {
  if raw.is_empty() {
    raise PackError::InvalidArgument("c_symbol_prefix must not be empty")
  }
  let mut idx = 0
  for ch in raw {
    if idx == 0 {
      if !(is_ascii_alpha(ch) || ch == '_') {
        raise PackError::InvalidArgument(
          "c_symbol_prefix '\{raw}' must start with an ASCII letter or '_'",
        )
      }
    } else if !(is_ascii_alpha(ch) || is_ascii_digit(ch) || ch == '_') {
      raise PackError::InvalidArgument(
        "c_symbol_prefix '\{raw}' contains invalid C identifier character '\{ch}'",
      )
    }
    idx = idx + 1
  }
}

///|
fn hex_nibble(n : Int32) -> Char {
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
    10 => 'a'
    11 => 'b'
    12 => 'c'
    13 => 'd'
    14 => 'e'
    _ => 'f'
  }
}

///|
fn write_hex_byte(sb : StringBuilder, byte_val : Byte) -> Unit {
  let n = byte_val.to_int()
  sb.write_char(hex_nibble(n >> 4))
  sb.write_char(hex_nibble(n))
}

///|
fn escape_mbt_string(s : String) -> String {
  let sb = StringBuilder(capacity=s.length() + 4)
  sb.write_char('"')
  for ch in s {
    match ch {
      '\\' => sb.write_string("\\\\")
      '"' => sb.write_string("\\\"")
      '\n' => sb.write_string("\\n")
      '\r' => sb.write_string("\\r")
      '\t' => sb.write_string("\\t")
      _ => {
        let cp = ch.to_int()
        if cp < 0x20 || cp == 0x7F {
          sb.write_string("\\u{")
          sb.write_char(hex_nibble(cp >> 4))
          sb.write_char(hex_nibble(cp))
          sb.write_char('}')
        } else {
          sb.write_char(ch)
        }
      }
    }
  }
  sb.write_char('"')
  sb.to_string()
}

///|
fn format_mbt_bytes_literal(bytes : Bytes) -> String {
  let sb = StringBuilder(capacity=bytes.length() * 4 + 4)
  sb.write_string("b\"")
  for i in 0..<bytes.length() {
    sb.write_string("\\x")
    write_hex_byte(sb, bytes[i])
  }
  sb.write_char('"')
  sb.to_string()
}

///|
/// Formats a `Bytes` payload into valid MoonBit expression source.
/// Payloads up to 4096 bytes emit a single immutable `b"\x..."` literal directly
/// in static storage; larger payloads are assembled in linear O(N) time into a
/// single `FixedArray[Byte]` via `blit_from_bytes` + `Bytes::from_array`, avoiding
/// both C compiler string-literal limits (e.g. MSVC C2026 at 16 KiB) and quadratic
/// `+` concatenation allocations at startup.
fn write_mbt_bytes_binding(
  sb : StringBuilder,
  binding_name : String,
  bytes : Bytes,
) -> Unit {
  let chunk_size = 4096
  sb.write_string("///|\n")
  sb.write_string("let ")
  sb.write_string(binding_name)
  sb.write_string(" : Bytes = ")
  if bytes.length() <= chunk_size {
    sb.write_string(format_mbt_bytes_literal(bytes))
    sb.write_char('\n')
    return
  }
  sb.write_string("{\n")
  sb.write_string("  let buf : FixedArray[Byte] = FixedArray::make(")
  sb.write_string(bytes.length().to_string())
  sb.write_string(", b'\\x00')\n")
  let mut offset = 0
  let mut chunk_idx = 0
  while offset < bytes.length() {
    let end = if offset + chunk_size < bytes.length() {
      offset + chunk_size
    } else {
      bytes.length()
    }
    let slice = bytes[offset:end].to_owned()
    let cname = "c\{chunk_idx}"
    sb.write_string("  let ")
    sb.write_string(cname)
    sb.write_string(" = ")
    sb.write_string(format_mbt_bytes_literal(slice))
    sb.write_char('\n')
    sb.write_string("  buf.blit_from_bytes(")
    sb.write_string(offset.to_string())
    sb.write_string(", ")
    sb.write_string(cname)
    sb.write_string(", 0, ")
    sb.write_string((end - offset).to_string())
    sb.write_string(")\n")
    offset = end
    chunk_idx = chunk_idx + 1
  }
  sb.write_string("  Bytes::from_array(buf)\n")
  sb.write_string("}\n")
}
