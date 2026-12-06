///|
extern "js" fn js_mock_pg_client() -> @pg.JsPgClient =
  #| () => {
  #|   const log = [];
  #|   const client = {
  #|     __log: log,
  #|     async connect() { return client; },
  #|     release() {},
  #|     async query(sql, params) {
  #|       log.push(sql);
  #|       if (sql.includes("DUPLICATE")) {
  #|         const err = new Error("duplicate key value");
  #|         err.code = "23505";
  #|         err.constraint = "users_email_key";
  #|         throw err;
  #|       }
  #|       if (sql.startsWith("SELECT")) {
  #|         return {
  #|           fields: [{ name: "id" }, { name: "name" }],
  #|           rows: [{ id: 9007199254740993n, name: String(params[0] ?? "Ada") }],
  #|           rowCount: 1,
  #|         };
  #|       }
  #|       return { fields: [], rows: [], rowCount: 1 };
  #|     },
  #|   };
  #|   return client;
  #| }

///|
async test "JsPgDriver bridges pg/Neon queries, BigInt Int64, and SQLSTATE errors" {
  let driver = @pg.JsPgDriver::JsPgDriver(js_mock_pg_client())
  let rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT id, name FROM users WHERE name = $1",
    [@orm_schema.SqlValue::Text("Linus")],
  )
  inspect(rows.length(), content="1")
  debug_inspect(rows[0].get_at(0), content="Int64(9007199254740993)")
  debug_inspect(rows[0].get_at(1), content="Text(\"Linus\")")

  try
    ignore(
      @driver.SqlDriver::execute(
        driver,
        "INSERT INTO users VALUES ('DUPLICATE')",
        [],
      ),
    )
  catch {
    @codec.DataError::UniqueViolation(constraint~, ..) =>
      inspect(constraint, content="users_email_key")
    other => fail("expected UniqueViolation, got \{Repr(other)}")
  } noraise {
    _ => fail("expected UniqueViolation")
  }

  let tx = @driver.SqlDriver::begin_tx(driver)
  let r = tx.execute("UPDATE users SET name = $1", [
    @orm_schema.SqlValue::Text("Updated"),
  ])
  inspect(r.rows_affected, content="1")
  tx.commit()
}

///|
extern "js" fn js_mock_array_mode_pg_client() -> @pg.JsPgClient =
  #| () => {
  #|   const received = [];
  #|   return {
  #|     __received: received,
  #|     async query(cfg) {
  #|       received.push(cfg);
  #|       if (cfg && cfg.rowMode === "array") {
  #|         return {
  #|           fields: [
  #|             { name: "id", dataTypeID: 20 },
  #|             { name: "id", dataTypeID: 23 },
  #|             { name: "score", dataTypeID: 701 },
  #|             { name: "payload", dataTypeID: 3802 },
  #|           ],
  #|           rows: [["9007199254740993", 42, 1.0, cfg.values[0]]],
  #|           rowCount: 1,
  #|           command: "SELECT",
  #|         };
  #|       }
  #|       throw new Error("expected rowMode=array");
  #|     },
  #|   };
  #| }

///|
async test "JsPgDriver rowMode=array preserves duplicate JOIN columns, OID types, and JSON array params" {
  let driver = @pg.JsPgDriver::JsPgDriver(js_mock_array_mode_pg_client())
  let rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT u.id, p.id, p.score, $1::jsonb AS payload FROM users u JOIN posts p ON u.id = p.user_id",
    [@orm_schema.SqlValue::Json(@json.parse("[1,2,3]"))],
  )
  assert_eq(rows.length(), 1)
  debug_inspect(rows[0].get_at(0), content="Int64(9007199254740993)")
  debug_inspect(rows[0].get_at(1), content="Int32(42)")
  debug_inspect(rows[0].get_at(2), content="Double(1)")
  debug_inspect(
    rows[0].get_at(3),
    content="Json(Array([Number(1), Number(2), Number(3)]))",
  )
}
