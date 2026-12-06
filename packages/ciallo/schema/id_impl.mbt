///|
/// `Schema` and `FromParam` implementations for Tier 0 `unmbt/ciallo-id` identifiers.
/// Placed in `unmbt/ciallo/schema` so `unmbt/ciallo-id` stays zero-dependency across all 4 targets.

///|
pub impl Schema for @id.Uuid with fn schema_node(_proxy) -> SchemaNode {
  SchemaNode::string(
    min_len=36,
    max_len=36,
    meta=SchemaMeta::SchemaMeta(format="uuid"),
  )
}

///|
pub impl FromParam for @id.Uuid with fn from_param(name, raw) -> @id.Uuid raise ValidationError {
  @id.Uuid::parse(raw) catch {
    _ =>
      raise ValidationError::InvalidInput(issues=[
        {
          path: "/\{name}",
          message: "invalid UUID path parameter '\{raw}'",
          expected: "uuid",
        },
      ])
  }
}

///|
pub impl Schema for @id.Ulid with fn schema_node(_proxy) -> SchemaNode {
  SchemaNode::string(
    min_len=26,
    max_len=26,
    meta=SchemaMeta::SchemaMeta(format="ulid"),
  )
}

///|
pub impl FromParam for @id.Ulid with fn from_param(name, raw) -> @id.Ulid raise ValidationError {
  @id.Ulid::parse(raw) catch {
    _ =>
      raise ValidationError::InvalidInput(issues=[
        {
          path: "/\{name}",
          message: "invalid ULID path parameter '\{raw}'",
          expected: "ulid",
        },
      ])
  }
}

///|
pub impl Schema for @id.Snowflake with fn schema_node(_proxy) -> SchemaNode {
  SchemaNode::int64_string(min=0L, meta=SchemaMeta::SchemaMeta(format="int64"))
}

///|
pub impl FromParam for @id.Snowflake with fn from_param(name, raw) -> @id.Snowflake raise ValidationError {
  let n = @string.parse_int64(raw) catch {
    _ =>
      raise ValidationError::InvalidInput(issues=[
        {
          path: "/\{name}",
          message: "invalid Snowflake path parameter '\{raw}'",
          expected: "int64",
        },
      ])
  }
  if n < 0L {
    raise ValidationError::InvalidInput(issues=[
      {
        path: "/\{name}",
        message: "Snowflake path parameter '\{raw}' must be non-negative",
        expected: "non-negative int64",
      },
    ])
  }
  @id.Snowflake(n)
}
