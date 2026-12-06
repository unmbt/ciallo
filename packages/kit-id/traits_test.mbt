///|
test "Uuid, Ulid, and Snowflake implement Json round-trip traits" {
  // Uuid round-trip
  let uuid_str = "01941234-5678-7abc-8def-0123456789ab"
  let u = @ciallo_id.Uuid::parse(uuid_str)
  let u_json = u.to_json()
  inspect(
    u_json.stringify(),
    content="\"01941234-5678-7abc-8def-0123456789ab\"",
  )
  let u2 : @ciallo_id.Uuid = @json.from_json(u_json)
  assert_eq(u, u2)

  // Ulid round-trip
  let ulid_gen = @ciallo_id.UlidGenerator::UlidGenerator(
    now_ms=() => 1735689600123L,
    seed=42UL,
  )
  let ulid = ulid_gen.next()
  let ulid_json = ulid.to_json()
  let ulid2 : @ciallo_id.Ulid = @json.from_json(ulid_json)
  assert_eq(ulid, ulid2)

  // Snowflake preserves full 64-bit precision as JSON string (Int64String)
  let sf = @ciallo_id.Snowflake(9007199254740995L)
  let sf_json = sf.to_json()
  inspect(sf_json.stringify(), content="\"9007199254740995\"")
  let sf2 : @ciallo_id.Snowflake = @json.from_json(sf_json)
  assert_eq(sf, sf2)
}

///|
test "Snowflake rejects negative values in FromJson" {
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
}
