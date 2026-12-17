///|
fn is_dotenv_hws(ch : Char) -> Bool {
  ch == ' ' || ch == '\t' || ch == '\r'
}

///|
fn is_dotenv_key_start(ch : Char) -> Bool {
  (ch >= 'A' && ch <= 'Z') || (ch >= 'a' && ch <= 'z') || ch == '_'
}

///|
fn is_dotenv_key_char(ch : Char) -> Bool {
  is_dotenv_key_start(ch) || (ch >= '0' && ch <= '9') || ch == '.' || ch == '-'
}

///|
fn has_export_prefix(chars : Array[Char], idx : Int32) -> Bool {
  if idx + 6 >= chars.length() {
    return false
  }
  chars[idx] == 'e' &&
  chars[idx + 1] == 'x' &&
  chars[idx + 2] == 'p' &&
  chars[idx + 3] == 'o' &&
  chars[idx + 4] == 'r' &&
  chars[idx + 5] == 't' &&
  (chars[idx + 6] == ' ' || chars[idx + 6] == '\t')
}

///|
/// Parses a `.env` file payload into key-value string pairs.
///
/// Supports:
/// - Blank lines, CRLF/LF endings, optional leading UTF-8 BOM, and `#` comments
/// - Optional `export ` prefix (e.g. `export APP_PORT=8080`)
/// - Unquoted values (preserving `=` and URL `#` fragments, stripping inline ` #` comments)
/// - Single-quoted literal values (`'...'`) and double-quoted escaped values (`"..."` with
///   `\n`, `\r`, `\t`, `\"`, `\\`, `\$`, `\'`, and multiline support)
pub fn parse_dotenv(
  input : StringView,
) -> Map[String, String] raise ConfigError {
  let chars : Array[Char] = []
  for ch in input {
    chars.push(ch)
  }
  let len = chars.length()
  let mut i = if len > 0 && chars[0] == '\u{FEFF}' { 1 } else { 0 }
  let mut line_no = 1
  let out : Map[String, String] = Map([])
  while i < len {
    while i < len && is_dotenv_hws(chars[i]) {
      i += 1
    }
    if i >= len {
      break
    }
    if chars[i] == '\n' {
      i += 1
      line_no += 1
      continue
    }
    if chars[i] == '#' {
      while i < len && chars[i] != '\n' {
        i += 1
      }
      continue
    }
    if has_export_prefix(chars, i) {
      i += 6
      while i < len && (chars[i] == ' ' || chars[i] == '\t') {
        i += 1
      }
    }
    // Scan key up to '='
    let key_start = i
    while i < len && chars[i] != '=' && chars[i] != '\n' {
      i += 1
    }
    if i >= len || chars[i] != '=' {
      raise ConfigError::ParseError(
        source="dotenv",
        message="line \{line_no}: expected KEY=VALUE assignment",
      )
    }
    let mut key_end = i
    while key_end > key_start && is_dotenv_hws(chars[key_end - 1]) {
      key_end -= 1
    }
    if key_end <= key_start {
      raise ConfigError::ParseError(
        source="dotenv",
        message="line \{line_no}: empty key before '='",
      )
    }
    let key_sb = StringBuilder()
    for k in key_start..<key_end {
      let ch = chars[k]
      let valid = if k == key_start {
        is_dotenv_key_start(ch)
      } else {
        is_dotenv_key_char(ch)
      }
      if !valid {
        raise ConfigError::ParseError(
          source="dotenv",
          message="line \{line_no}: invalid character '\{ch}' in key",
        )
      }
      key_sb.write_char(ch)
    }
    let key = key_sb.to_string()
    // Consume '='
    i += 1
    // Skip leading horizontal whitespace before value
    while i < len && (chars[i] == ' ' || chars[i] == '\t') {
      i += 1
    }
    let value = if i >= len || chars[i] == '\n' || chars[i] == '\r' {
      if i < len && chars[i] == '\r' {
        i += 1
      }
      ""
    } else if chars[i] == '\'' {
      let start_line = line_no
      i += 1
      let sb = StringBuilder()
      let mut closed = false
      while i < len {
        let ch = chars[i]
        if ch == '\'' {
          i += 1
          closed = true
          break
        }
        if ch == '\r' && i + 1 < len && chars[i + 1] == '\n' {
          sb.write_char('\n')
          i += 2
          line_no += 1
        } else if ch == '\n' {
          sb.write_char('\n')
          i += 1
          line_no += 1
        } else {
          sb.write_char(ch)
          i += 1
        }
      }
      if !closed {
        raise ConfigError::ParseError(
          source="dotenv",
          message="line \{start_line}: unterminated single-quoted value for '\{key}'",
        )
      }
      while i < len && is_dotenv_hws(chars[i]) {
        i += 1
      }
      if i < len && chars[i] != '\n' {
        if chars[i] == '#' {
          while i < len && chars[i] != '\n' {
            i += 1
          }
        } else {
          raise ConfigError::ParseError(
            source="dotenv",
            message="line \{line_no}: unexpected characters after closing single quote for '\{key}'",
          )
        }
      }
      sb.to_string()
    } else if chars[i] == '"' {
      let start_line = line_no
      i += 1
      let sb = StringBuilder()
      let mut closed = false
      while i < len {
        let ch = chars[i]
        if ch == '"' {
          i += 1
          closed = true
          break
        }
        if ch == '\\' {
          i += 1
          if i >= len {
            raise ConfigError::ParseError(
              source="dotenv",
              message="line \{start_line}: unterminated double-quoted value for '\{key}'",
            )
          }
          let esc = chars[i]
          match esc {
            'n' => sb.write_char('\n')
            'r' => sb.write_char('\r')
            't' => sb.write_char('\t')
            '"' => sb.write_char('"')
            '\\' => sb.write_char('\\')
            '$' => sb.write_char('$')
            '\'' => sb.write_char('\'')
            '\n' => {
              sb.write_char('\n')
              line_no += 1
            }
            other => {
              sb.write_char('\\')
              sb.write_char(other)
            }
          }
          i += 1
        } else if ch == '\r' && i + 1 < len && chars[i + 1] == '\n' {
          sb.write_char('\n')
          i += 2
          line_no += 1
        } else if ch == '\n' {
          sb.write_char('\n')
          i += 1
          line_no += 1
        } else {
          sb.write_char(ch)
          i += 1
        }
      }
      if !closed {
        raise ConfigError::ParseError(
          source="dotenv",
          message="line \{start_line}: unterminated double-quoted value for '\{key}'",
        )
      }
      while i < len && is_dotenv_hws(chars[i]) {
        i += 1
      }
      if i < len && chars[i] != '\n' {
        if chars[i] == '#' {
          while i < len && chars[i] != '\n' {
            i += 1
          }
        } else {
          raise ConfigError::ParseError(
            source="dotenv",
            message="line \{line_no}: unexpected characters after closing double quote for '\{key}'",
          )
        }
      }
      sb.to_string()
    } else {
      let val_chars : Array[Char] = []
      while i < len && chars[i] != '\n' {
        let ch = chars[i]
        if ch == '#' &&
          (
            val_chars.is_empty() ||
            val_chars[val_chars.length() - 1] == ' ' ||
            val_chars[val_chars.length() - 1] == '\t'
          ) {
          while i < len && chars[i] != '\n' {
            i += 1
          }
          break
        }
        val_chars.push(ch)
        i += 1
      }
      let mut end = val_chars.length()
      while end > 0 && is_dotenv_hws(val_chars[end - 1]) {
        end -= 1
      }
      let sb = StringBuilder()
      for k in 0..<end {
        sb.write_char(val_chars[k])
      }
      sb.to_string()
    }
    out[key] = value
    if i < len && chars[i] == '\n' {
      i += 1
      line_no += 1
    }
  }
  out
}
