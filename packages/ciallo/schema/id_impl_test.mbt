///|
test "Uuid, Ulid, and Snowflake implement Schema and FromParam in ciallo/schema" {
  let uuid_str = "01941234-5678-7abc-8def-0123456789ab"
  let u : @id.Uuid = @schema.FromParam::from_param("id", uuid_str)
  let u_schema = @schema.schema_of((None : @id.Uuid?))
  assert_eq(@schema.validate_json(u.to_json(), u_schema).length(), 0)

  let ulid_gen = @id.UlidGenerator::UlidGenerator(
    now_ms=() => 1735689600123L,
    seed=42UL,
  )
  let ulid = ulid_gen.next()
  let ulid_param : @id.Ulid = @schema.FromParam::from_param(
    "id",
    ulid.to_string(),
  )
  assert_eq(ulid, ulid_param)
  let ulid_schema = @schema.schema_of((None : @id.Ulid?))
  assert_eq(@schema.validate_json(ulid.to_json(), ulid_schema).length(), 0)

  let sf : @id.Snowflake = @schema.FromParam::from_param(
    "id", "9007199254740995",
  )
  assert_eq(sf, @id.Snowflake(9007199254740995L))
  let sf_schema = @schema.schema_of((None : @id.Snowflake?))
  assert_eq(@schema.validate_json(sf.to_json(), sf_schema).length(), 0)

  let neg_param : @id.Snowflake? = Some(
    @schema.FromParam::from_param("id", "-1"),
  ) catch {
    _ => None
  }
  assert_true(neg_param is None)
}
