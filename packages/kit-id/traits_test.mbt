///|
test "Uuid, Ulid, and Snowflake implement Json, Schema, FromParam, and SQL traits" {
  // Uuid round-trip
  let uuid_str = "01941234-5678-7abc-8def-0123456789ab"
  let u : @ciallo_id.Uuid = @ciallo_schema.FromParam::from_param("id", uuid_str)
  let u_json = u.to_json()
  inspect(
    u_json.stringify(),
    content="\"01941234-5678-7abc-8def-0123456789ab\"",
  )
  let u2 : @ciallo_id.Uuid = @json.from_json(u_json)
  assert_eq(u, u2)
  let u_sql = @orm_schema.ToSqlValue::to_sql_value(u)
  let u3 : @ciallo_id.Uuid = @orm_schema.FromSqlValue::from_sql_value(u_sql)
  assert_eq(u, u3)
  let u_schema = @ciallo_schema.schema_of((None : @ciallo_id.Uuid?))
  assert_eq(@ciallo_schema.validate_json(u_json, u_schema).length(), 0)

  // Ulid round-trip
  let ulid_gen = @ciallo_id.UlidGenerator::UlidGenerator(
    now_ms=() => 1735689600123L,
    seed=42UL,
  )
  let ulid = ulid_gen.next()
  let ulid_from_param : @ciallo_id.Ulid = @ciallo_schema.FromParam::from_param(
    "id",
    ulid.to_string(),
  )
  assert_eq(ulid, ulid_from_param)
  let ulid_json = ulid.to_json()
  let ulid2 : @ciallo_id.Ulid = @json.from_json(ulid_json)
  assert_eq(ulid, ulid2)
  let ulid_sql = @orm_schema.ToSqlValue::to_sql_value(ulid)
  let ulid3 : @ciallo_id.Ulid = @orm_schema.FromSqlValue::from_sql_value(
    ulid_sql,
  )
  assert_eq(ulid, ulid3)

  // Snowflake preserves full 64-bit precision as JSON string (Int64String)
  let sf = @ciallo_id.Snowflake(9007199254740995L)
  let sf_json = sf.to_json()
  inspect(sf_json.stringify(), content="\"9007199254740995\"")
  let sf2 : @ciallo_id.Snowflake = @json.from_json(sf_json)
  assert_eq(sf, sf2)
  let sf_param : @ciallo_id.Snowflake = @ciallo_schema.FromParam::from_param(
    "id", "9007199254740995",
  )
  assert_eq(sf, sf_param)
  let sf_sql = @orm_schema.ToSqlValue::to_sql_value(sf)
  let sf3 : @ciallo_id.Snowflake = @orm_schema.FromSqlValue::from_sql_value(
    sf_sql,
  )
  assert_eq(sf, sf3)
  let sf_schema = @ciallo_schema.schema_of((None : @ciallo_id.Snowflake?))
  assert_eq(@ciallo_schema.validate_json(sf_json, sf_schema).length(), 0)
}

///|
test "Snowflake rejects negative values in FromJson and FromParam" {
  let neg_str : @ciallo_id.Snowflake? = Some(
    @json.from_json(Json::string("-42")),
  ) catch {
    _ => None
  }
  assert_true(neg_str is None)
  let neg_num : @ciallo_id.Snowflake? = Some(
    @json.from_json(Json::number(-1.0)),
  ) catch {
    _ => None
  }
  assert_true(neg_num is None)
  let neg_param : @ciallo_id.Snowflake? = Some(
    @ciallo_schema.FromParam::from_param("id", "-1"),
  ) catch {
    _ => None
  }
  assert_true(neg_param is None)
}
