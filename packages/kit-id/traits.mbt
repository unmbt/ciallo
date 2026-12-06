///|
/// Core JSON serialization integrations for `Uuid`, `Ulid`, and `Snowflake`:
/// - `Uuid` / `Ulid` serialize as canonical strings.
/// - `Snowflake` serializes as a decimal `Int64String` to preserve full 64-bit precision in JS/TS frontends.
/// Note: Web `Schema`/`FromParam` impls live in `unmbt/ciallo/schema` and SQL `ToSqlValue`/`FromSqlValue`
/// impls live in `unmbt/ciallo-orm/schema` so `unmbt/ciallo-id` remains a zero-dependency Tier 0 module.

///|
pub impl ToJson for Uuid with fn to_json(self) -> Json {
  Json::string(self.to_string())
}

///|
pub extend Uuid with ToJson::{to_json}

///|
pub impl @json.FromJson for Uuid with fn from_json(json, path) -> Uuid raise @json.JsonDecodeError {
  match json {
    String(s) =>
      Uuid::parse(s) catch {
        err => raise @json.JsonDecodeError((path, "invalid UUID: \{Repr(err)}"))
      }
    _ => raise @json.JsonDecodeError((path, "expected UUID string"))
  }
}

///|
pub impl ToJson for Ulid with fn to_json(self) -> Json {
  Json::string(self.to_string())
}

///|
pub extend Ulid with ToJson::{to_json}

///|
pub impl @json.FromJson for Ulid with fn from_json(json, path) -> Ulid raise @json.JsonDecodeError {
  match json {
    String(s) =>
      Ulid::parse(s) catch {
        err => raise @json.JsonDecodeError((path, "invalid ULID: \{Repr(err)}"))
      }
    _ => raise @json.JsonDecodeError((path, "expected ULID string"))
  }
}

///|
/// Serializes `Snowflake` as a decimal `Int64String` to preserve full 64-bit precision in JS/TS frontends.
pub impl ToJson for Snowflake with fn to_json(self) -> Json {
  Json::string(self.0.to_string())
}

///|
pub extend Snowflake with ToJson::{to_json}

///|
pub impl @json.FromJson for Snowflake with fn from_json(json, path) -> Snowflake raise @json.JsonDecodeError {
  match json {
    String(s) => {
      let n = @string.parse_int64(s) catch {
        _ =>
          raise @json.JsonDecodeError(
            (path, "invalid Snowflake Int64String '\{s}'"),
          )
      }
      if n < 0L {
        raise @json.JsonDecodeError(
          (path, "Snowflake must be non-negative: '\{s}'"),
        )
      }
      Snowflake(n)
    }
    Number(d, ..) =>
      if !(d.is_nan() || d.is_inf()) && d >= 0.0 && d <= 9007199254740991.0 {
        let i = d.to_int64()
        if i.to_double() == d {
          Snowflake(i)
        } else {
          raise @json.JsonDecodeError((path, "Snowflake must be an integer"))
        }
      } else if d < 0.0 {
        raise @json.JsonDecodeError((path, "Snowflake must be non-negative"))
      } else {
        raise @json.JsonDecodeError(
          (path, "Snowflake > 2^53-1 must be encoded as decimal string"),
        )
      }
    _ =>
      raise @json.JsonDecodeError((path, "expected Snowflake decimal string"))
  }
}
