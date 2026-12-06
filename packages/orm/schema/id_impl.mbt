///|
/// `ToSqlValue` and `FromSqlValue` implementations for Tier 0 `unmbt/ciallo-id` identifiers.
/// Placed in `unmbt/ciallo-orm/schema` so `unmbt/ciallo-id` stays zero-dependency across all 4 targets.

///|
pub impl ToSqlValue for @id.Uuid with fn to_sql_value(self) -> SqlValue {
  SqlValue::Text(self.to_string())
}

///|
pub impl FromSqlValue for @id.Uuid with fn from_sql_value(val) -> @id.Uuid raise @codec.DataError {
  match val {
    SqlValue::Text(s) =>
      @id.Uuid::parse(s) catch {
        err =>
          raise @codec.DataError::DecodeFailed(
            field="uuid",
            message="invalid UUID text: \{Repr(err)}",
          )
      }
    SqlValue::Bytes(b) =>
      @id.Uuid::from_bytes(b) catch {
        err =>
          raise @codec.DataError::DecodeFailed(
            field="uuid",
            message="invalid UUID bytes: \{Repr(err)}",
          )
      }
    _ =>
      raise @codec.DataError::DecodeFailed(
        field="uuid",
        message="expected TEXT or BYTES for Uuid",
      )
  }
}

///|
pub impl ToSqlValue for @id.Ulid with fn to_sql_value(self) -> SqlValue {
  SqlValue::Text(self.to_string())
}

///|
pub impl FromSqlValue for @id.Ulid with fn from_sql_value(val) -> @id.Ulid raise @codec.DataError {
  match val {
    SqlValue::Text(s) =>
      @id.Ulid::parse(s) catch {
        err =>
          raise @codec.DataError::DecodeFailed(
            field="ulid",
            message="invalid ULID text: \{Repr(err)}",
          )
      }
    _ =>
      raise @codec.DataError::DecodeFailed(
        field="ulid",
        message="expected TEXT for Ulid",
      )
  }
}

///|
pub impl ToSqlValue for @id.Snowflake with fn to_sql_value(self) -> SqlValue {
  SqlValue::Int64(self.0)
}

///|
pub impl FromSqlValue for @id.Snowflake with fn from_sql_value(val) -> @id.Snowflake raise @codec.DataError {
  match val {
    SqlValue::Int64(n) => @id.Snowflake(n)
    SqlValue::Int32(n) => @id.Snowflake(n.to_int64())
    SqlValue::Text(s) => {
      let n = @string.parse_int64(s) catch {
        _ =>
          raise @codec.DataError::DecodeFailed(
            field="snowflake",
            message="invalid Snowflake SQL text '\{s}'",
          )
      }
      @id.Snowflake(n)
    }
    _ =>
      raise @codec.DataError::DecodeFailed(
        field="snowflake",
        message="expected Int64 or Text for Snowflake",
      )
  }
}
