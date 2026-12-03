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
