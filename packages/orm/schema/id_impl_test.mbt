///|
test "Uuid, Ulid, and Snowflake implement ToSqlValue and FromSqlValue in orm/schema" {
  let u = @id.Uuid::parse("01941234-5678-7abc-8def-0123456789ab")
  let u_sql = @schema.ToSqlValue::to_sql_value(u)
  let u2 : @id.Uuid = @schema.FromSqlValue::from_sql_value(u_sql)
  assert_eq(u, u2)

  let ulid_gen = @id.UlidGenerator::UlidGenerator(
    now_ms=() => 1735689600123L,
    seed=42UL,
  )
  let ulid = ulid_gen.next()
  let ulid_sql = @schema.ToSqlValue::to_sql_value(ulid)
  let ulid2 : @id.Ulid = @schema.FromSqlValue::from_sql_value(ulid_sql)
  assert_eq(ulid, ulid2)

  let sf = @id.Snowflake(9007199254740995L)
  let sf_sql = @schema.ToSqlValue::to_sql_value(sf)
  let sf2 : @id.Snowflake = @schema.FromSqlValue::from_sql_value(sf_sql)
  assert_eq(sf, sf2)
}
