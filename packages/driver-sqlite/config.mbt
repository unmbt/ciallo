///|
/// SQLite production configuration (WAL mode, busy timeout, foreign keys, 1-Writer + N-Readers pool).
#derive(Debug, Eq)
pub(all) struct SqliteConfig {
  path : String
  wal_mode : Bool
  synchronous : String
  foreign_keys : Bool
  busy_timeout_ms : Int32
  reader_pool_size : Int32
  acquire_timeout_ms : Int32
  create_parent_dirs : Bool
}

///|
pub fn SqliteConfig::SqliteConfig(
  path~ : String = ":memory:",
  wal_mode~ : Bool = true,
  synchronous~ : String = "NORMAL",
  foreign_keys~ : Bool = true,
  busy_timeout_ms~ : Int32 = 5000,
  reader_pool_size~ : Int32 = 4,
  acquire_timeout_ms~ : Int32 = 5000,
  create_parent_dirs~ : Bool = true,
) -> SqliteConfig {
  {
    path,
    wal_mode,
    synchronous,
    foreign_keys,
    busy_timeout_ms,
    reader_pool_size,
    acquire_timeout_ms,
    create_parent_dirs,
  }
}

///|
pub fn SqliteConfig::in_memory() -> SqliteConfig {
  SqliteConfig::SqliteConfig(
    path=":memory:",
    wal_mode=false,
    reader_pool_size=1,
    create_parent_dirs=false,
  )
}

///|
pub fn SqliteConfig::is_memory(self : SqliteConfig) -> Bool {
  self.path == ":memory:" || self.path.is_empty()
}

///|
/// Extracts the filesystem parent directory of a regular SQLite database path
/// (handling both `/` and `\` separators). Returns `None` for `:memory:`, empty paths,
/// SQLite `file:` URIs, trailing-slash directory paths, bare filenames, filesystem/drive
/// roots, and UNC server/share roots (`\\server` or `\\server\share`).
pub fn sqlite_parent_dir(path : String) -> String? {
  if path.is_empty() || path == ":memory:" || path.has_prefix("file:") {
    return None
  }
  let len = path.length()
  let last_cu = path.code_unit_at(len - 1)
  if last_cu == '/' || last_cu == '\\' {
    return None
  }
  let mut last_sep = -1
  for i in 0..<len {
    let cu = path.code_unit_at(i)
    if cu == '/' || cu == '\\' {
      last_sep = i
    }
  }
  if last_sep <= 0 {
    return None
  }
  // Collapse trailing separators on parent dir so "C:\\\\test.db" -> "C:" and "//test.db" -> ""
  let mut dir_end = last_sep
  while dir_end > 0 {
    let c = path.code_unit_at(dir_end - 1)
    if c == '/' || c == '\\' {
      dir_end -= 1
    } else {
      break
    }
  }
  if dir_end <= 0 {
    return None
  }
  let dir = path[:dir_end].to_owned()
  if dir == "." || dir == ".." {
    return None
  }
  // Skip Windows drive root like "C:" from "C:\test.db", "C:\\test.db", or "C:/test.db"
  if dir.length() == 2 && dir.code_unit_at(1) == ':' {
    return None
  }
  // Skip UNC server/share roots ("\\server" or "\\server\share" or "//server/share")
  if path.has_prefix("\\\\") || path.has_prefix("//") {
    let mut segs : Int32 = 0
    let mut idx = 0
    let dlen = dir.length()
    while idx < dlen {
      while idx < dlen &&
            (dir.code_unit_at(idx) == '/' || dir.code_unit_at(idx) == '\\') {
        idx += 1
      }
      if idx < dlen {
        segs += 1
        while idx < dlen &&
              dir.code_unit_at(idx) != '/' &&
              dir.code_unit_at(idx) != '\\' {
          idx += 1
        }
      }
    }
    if segs <= 2 {
      return None
    }
  }
  Some(dir)
}

///|
/// Maps SQLite extended error codes (e.g. `2067` UNIQUE, `1555` PRIMARYKEY, `787` FOREIGNKEY)
/// and fallback error messages into structured `@codec.DataError`.
pub fn map_sqlite_error(ext_code : Int32, message : String) -> @codec.DataError {
  if ext_code == 2067 || ext_code == 1555 {
    return @codec.DataError::UniqueViolation(
      constraint=if ext_code == 1555 { "sqlite_pk" } else { "sqlite_unique" },
      detail=message,
    )
  }
  if ext_code == 787 {
    return @codec.DataError::ForeignKeyViolation(
      constraint="sqlite_fk",
      detail=message,
    )
  }
  let primary = ext_code & 0xFF
  if primary == 5 || primary == 6 {
    return @codec.DataError::Timeout(op="sqlite_busy", elapsed_ms=0L)
  }
  if message.contains("UNIQUE constraint failed") ||
    message.contains("PRIMARY KEY constraint failed") {
    return @codec.DataError::UniqueViolation(
      constraint="sqlite_unique",
      detail=message,
    )
  }
  if message.contains("FOREIGN KEY constraint failed") {
    return @codec.DataError::ForeignKeyViolation(
      constraint="sqlite_fk",
      detail=message,
    )
  }
  if message.contains("database is locked") || message.contains("SQLITE_BUSY") {
    return @codec.DataError::Timeout(op="sqlite_busy", elapsed_ms=0L)
  }
  @codec.DataError::BackendError(code="SQLITE_\{ext_code}", message~)
}

///|
fn strip_leading_sql_comments(sql : StringView) -> String {
  let s = sql.to_owned()
  let len = s.length()
  let mut i = 0
  while i < len {
    let ch = s.code_unit_at(i).to_int()
    if ch == 32 || ch == 9 || ch == 10 || ch == 13 {
      i += 1
      continue
    }
    if ch == 45 && i + 1 < len && s.code_unit_at(i + 1).to_int() == 45 {
      // Line comment: -- ... \n
      i += 2
      while i < len && s.code_unit_at(i).to_int() != 10 {
        i += 1
      }
      continue
    }
    if ch == 47 && i + 1 < len && s.code_unit_at(i + 1).to_int() == 42 {
      // Block comment: /* ... */
      i += 2
      while i + 1 < len &&
            !(s.code_unit_at(i).to_int() == 42 &&
            s.code_unit_at(i + 1).to_int() == 47) {
        i += 1
      }
      if i + 1 < len {
        i += 2
      } else {
        i = len
      }
      continue
    }
    break
  }
  s[i:].trim().to_owned()
}

///|
/// Determines whether a SQL statement is safely read-only and eligible for the Reader pool.
/// Uses quote/comment/identifier-aware tokenization to prevent false positives on multi-statement
/// SQL or mutating PRAGMAs and false negatives on `WITH` CTEs referencing `updated_at`/`deleted_at`.
pub fn is_read_only_sql(sql : StringView) -> Bool {
  let trimmed = strip_leading_sql_comments(sql)
  let len = trimmed.length()
  if len == 0 {
    return false
  }
  let mut i = 0
  while i < len {
    let c = trimmed.code_unit_at(i)
    if (c >= 'A' && c <= 'Z') ||
      (c >= 'a' && c <= 'z') ||
      (c >= '0' && c <= '9') ||
      c == '_' {
      i += 1
    } else {
      break
    }
  }
  if i == 0 {
    return false
  }
  let kw = trimmed[:i].to_upper()
  let is_pragma = kw == "PRAGMA"
  let is_with = kw == "WITH"
  if kw != "SELECT" &&
    kw != "VALUES" &&
    kw != "EXPLAIN" &&
    !is_pragma &&
    !is_with {
    return false
  }
  let mut in_single = false
  let mut in_double = false
  let mut in_backtick = false
  let mut in_bracket = false
  let mut in_line_comment = false
  let mut in_block_comment = false
  let mut saw_semicolon = false
  while i < len {
    let cu = trimmed.code_unit_at(i)
    let next_cu : UInt16? = if i + 1 < len {
      Some(trimmed.code_unit_at(i + 1))
    } else {
      None
    }
    if in_line_comment {
      if cu == '\n' {
        in_line_comment = false
      }
      i += 1
    } else if in_block_comment {
      if cu == '*' && next_cu == Some('/') {
        in_block_comment = false
        i += 2
      } else {
        i += 1
      }
    } else if in_single {
      if cu == '\'' {
        if next_cu == Some('\'') {
          i += 2
        } else {
          in_single = false
          i += 1
        }
      } else {
        i += 1
      }
    } else if in_double {
      if cu == '"' {
        if next_cu == Some('"') {
          i += 2
        } else {
          in_double = false
          i += 1
        }
      } else {
        i += 1
      }
    } else if in_backtick {
      if cu == '`' {
        if next_cu == Some('`') {
          i += 2
        } else {
          in_backtick = false
          i += 1
        }
      } else {
        i += 1
      }
    } else if in_bracket {
      if cu == ']' {
        in_bracket = false
      }
      i += 1
    } else if cu == '-' && next_cu == Some('-') {
      in_line_comment = true
      i += 2
    } else if cu == '/' && next_cu == Some('*') {
      in_block_comment = true
      i += 2
    } else if saw_semicolon {
      if cu == ' ' || cu == '\t' || cu == '\r' || cu == '\n' || cu == ';' {
        i += 1
      } else {
        return false
      }
    } else if cu == '\'' {
      in_single = true
      i += 1
    } else if cu == '"' {
      in_double = true
      i += 1
    } else if cu == '`' {
      in_backtick = true
      i += 1
    } else if cu == '[' {
      in_bracket = true
      i += 1
    } else if cu == ';' {
      saw_semicolon = true
      i += 1
    } else if is_pragma && (cu == '=' || cu == '(') {
      return false
    } else if (is_with || is_pragma) &&
      ((cu >= 'A' && cu <= 'Z') || (cu >= 'a' && cu <= 'z') || cu == '_') {
      let w_start = i
      while i < len {
        let wc = trimmed.code_unit_at(i)
        if (wc >= 'A' && wc <= 'Z') ||
          (wc >= 'a' && wc <= 'z') ||
          (wc >= '0' && wc <= '9') ||
          wc == '_' {
          i += 1
        } else {
          break
        }
      }
      let word = trimmed[w_start:i].to_upper()
      if is_pragma {
        match word {
          "OPTIMIZE"
          | "SHRINK_MEMORY"
          | "INCREMENTAL_VACUUM"
          | "WAL_CHECKPOINT" => return false
          _ => ()
        }
      } else {
        match word {
          "INSERT"
          | "UPDATE"
          | "DELETE"
          | "REPLACE"
          | "CREATE"
          | "DROP"
          | "ALTER"
          | "ATTACH"
          | "DETACH"
          | "VACUUM"
          | "REINDEX"
          | "PRAGMA" => return false
          _ => ()
        }
      }
    } else {
      i += 1
    }
  }
  true
}

///|
fn validate_savepoint_name(name : String) -> String raise @codec.DataError {
  if name.is_empty() {
    raise @codec.DataError::ProtocolError("empty savepoint name")
  }
  for ch in name {
    let ok = (ch >= 'a' && ch <= 'z') ||
      (ch >= 'A' && ch <= 'Z') ||
      (ch >= '0' && ch <= '9') ||
      ch == '_'
    if !ok {
      raise @codec.DataError::ProtocolError(
        "invalid savepoint identifier: \{name}",
      )
    }
  }
  name
}
