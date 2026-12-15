///|
/// MySQL TLS negotiation mode.
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum SslMode {
  Disable
  Prefer
  Require
}

///|
/// MySQL 5.7 / 8.0 driver connection and pool configuration.
#derive(Debug, Eq)
pub(all) struct MysqlConfig {
  host : String
  port : Int32
  user : String
  password : String
  database : String
  charset : String
  timezone : String?
  ssl_mode : SslMode
  connect_timeout_ms : Int32
  statement_cache_size : Int32
  pool : @pool.PoolConfig
}

///|
pub fn MysqlConfig::MysqlConfig(
  host~ : String = "127.0.0.1",
  port~ : Int32 = 3306,
  user~ : String = "root",
  password~ : String = "",
  database~ : String = "",
  charset~ : String = "utf8mb4",
  timezone? : String,
  ssl_mode~ : SslMode = SslMode::Prefer,
  connect_timeout_ms~ : Int32 = 5000,
  statement_cache_size~ : Int32 = 256,
  pool~ : @pool.PoolConfig = @pool.PoolConfig::PoolConfig(),
) -> MysqlConfig {
  {
    host,
    port,
    user,
    password,
    database,
    charset,
    timezone,
    ssl_mode,
    connect_timeout_ms,
    statement_cache_size,
    pool,
  }
}

///|
/// Parses a `mysql://` connection URL into `MysqlConfig`.
pub fn MysqlConfig::from_url(
  dsn : StringView,
) -> MysqlConfig raise @codec.DataError {
  let raw = dsn.trim().to_owned()
  let rest = if raw.has_prefix("mysql://") {
    raw[8:].to_owned()
  } else {
    raise @codec.DataError::ConnectionFailed(
      "invalid MySQL URL scheme (expected mysql://)",
    )
  }
  let (authority_and_path, query_str) = match rest.find("?") {
    Some(idx) => (rest[:idx].to_owned(), rest[idx + 1:].to_owned())
    None => (rest, "")
  }
  let (authority, path_part) = match authority_and_path.find("/") {
    Some(idx) =>
      (
        authority_and_path[:idx].to_owned(),
        authority_and_path[idx + 1:].to_owned(),
      )
    None => (authority_and_path, "")
  }
  let (userinfo, hostport) = match authority.rev_find("@") {
    Some(idx) => (authority[:idx].to_owned(), authority[idx + 1:].to_owned())
    None => ("", authority)
  }
  let mut user = "root"
  let mut password = ""
  if !userinfo.is_empty() {
    match userinfo.find(":") {
      Some(idx) => {
        user = @url.percent_decode(userinfo[:idx]) catch {
          _ => userinfo[:idx].to_owned()
        }
        password = @url.percent_decode(userinfo[idx + 1:]) catch {
          _ => userinfo[idx + 1:].to_owned()
        }
      }
      None => user = @url.percent_decode(userinfo) catch { _ => userinfo }
    }
  }
  let mut host = "127.0.0.1"
  let mut port : Int32 = 3306
  if !hostport.is_empty() {
    if hostport.has_prefix("[") {
      match hostport.find("]") {
        Some(end_idx) => {
          host = hostport[1:end_idx].to_owned()
          let tail = hostport[end_idx + 1:].to_owned()
          if tail.has_prefix(":") {
            port = @string.parse_int(tail[1:]) catch {
              _ =>
                raise @codec.DataError::ConnectionFailed(
                  "invalid MySQL port in URL",
                )
            }
          }
        }
        None =>
          raise @codec.DataError::ConnectionFailed("unterminated IPv6 host")
      }
    } else {
      match hostport.rev_find(":") {
        Some(idx) => {
          host = hostport[:idx].to_owned()
          port = @string.parse_int(hostport[idx + 1:]) catch {
            _ =>
              raise @codec.DataError::ConnectionFailed(
                "invalid MySQL port in URL",
              )
          }
        }
        None => host = hostport
      }
    }
  }
  if host.is_empty() {
    raise @codec.DataError::ConnectionFailed(
      "MySQL host must not be empty in URL",
    )
  }
  if port < 1 || port > 65535 {
    raise @codec.DataError::ConnectionFailed(
      "MySQL port out of range (1..65535) in URL: \{port}",
    )
  }
  let database = if path_part.is_empty() {
    ""
  } else {
    @url.percent_decode(path_part) catch {
      _ => path_part
    }
  }
  let mut ssl_mode = SslMode::Prefer
  let mut charset = "utf8mb4"
  let mut timezone : String? = None
  let mut statement_cache_size : Int32 = 256
  let mut connect_timeout_ms : Int32 = 5000
  if !query_str.is_empty() {
    for pair in query_str.split("&") {
      let s = pair.to_owned()
      match s.find("=") {
        Some(idx) => {
          let k = s[:idx].to_lower().to_owned()
          let v = @url.percent_decode(s[idx + 1:]) catch {
            _ => s[idx + 1:].to_owned()
          }
          if k == "sslmode" || k == "ssl-mode" || k == "ssl" {
            match v.to_lower() {
              "disable" | "false" | "0" | "disabled" =>
                ssl_mode = SslMode::Disable
              "require"
              | "required"
              | "verify-ca"
              | "verify-full"
              | "true"
              | "1" => ssl_mode = SslMode::Require
              _ => ssl_mode = SslMode::Prefer
            }
          } else if k == "charset" && !v.is_empty() {
            charset = v
          } else if (k == "timezone" || k == "servertimezone") && !v.is_empty() {
            timezone = Some(v)
          } else if k == "statement_cache_size" {
            statement_cache_size = @string.parse_int(v) catch {
              _ => statement_cache_size
            }
          } else if k == "connect_timeout_ms" {
            connect_timeout_ms = @string.parse_int(v) catch {
              _ => connect_timeout_ms
            }
          }
        }
        None => ()
      }
    }
  }
  MysqlConfig::MysqlConfig(
    host~,
    port~,
    user~,
    password~,
    database~,
    charset~,
    timezone?,
    ssl_mode~,
    connect_timeout_ms~,
    statement_cache_size~,
  )
}
