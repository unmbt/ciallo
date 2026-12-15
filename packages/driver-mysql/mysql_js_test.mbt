///|
extern "js" fn make_mock_mysql2_pool() -> @mysql.JsMysqlClient =
  #| () => {
  #|   const log = [];
  #|   const makeConn = () => ({
  #|     async query(sql, params) {
  #|       log.push({ sql, params });
  #|       if (sql.includes("GET_LOCK")) return [[{ locked: 1 }], [{ name: "locked" }]];
  #|       if (sql.includes("RELEASE_LOCK")) return [[{ released: 1 }], [{ name: "released" }]];
  #|       if (sql.startsWith("SELECT")) {
  #|         return [[{ id: 7n, name: "alice" }], [{ name: "id" }, { name: "name" }]];
  #|       }
  #|       if (sql.includes("DUPLICATE")) {
  #|         const err = new Error("Duplicate entry 'a'");
  #|         err.errno = 1062;
  #|         err.sqlState = "23000";
  #|         throw err;
  #|       }
  #|       return [{ affectedRows: 1, insertId: 42 }, undefined];
  #|     },
  #|     async execute(sql, params) {
  #|       return this.query(sql, params);
  #|     },
  #|     release() {},
  #|     destroy() {},
  #|   });
  #|   const root = makeConn();
  #|   root.getConnection = async () => makeConn();
  #|   return root;
  #| }

///|
async test "JsMysqlDriver bridges mysql2/promise query, execute, tx/SAVEPOINT, GET_LOCK, and 1062 UniqueViolation" {
  let drv = @mysql.JsMysqlDriver::JsMysqlDriver(make_mock_mysql2_pool())
  assert_eq(drv.dialect(), @dialect.DialectKind::MySql)
  let rows = drv.query_rows("SELECT id, name FROM users WHERE id = ?", [
    @orm_schema.SqlValue::Int64(7L),
  ])
  assert_eq(rows.length(), 1)
  assert_eq(rows[0].decode_by_name("id"), 7L)
  assert_eq(rows[0].decode_by_name("name"), "alice")

  let res = drv.execute("INSERT INTO users (name) VALUES (?)", [
    @orm_schema.SqlValue::Text("bob"),
  ])
  assert_eq(res.rows_affected, 1L)
  assert_eq(res.last_insert_id, Some(42L))

  let mut got_unique = false
  ignore(drv.execute("INSERT DUPLICATE", [])) catch {
    @codec.DataError::UniqueViolation(..) => got_unique = true
    _ => ()
  }
  assert_true(got_unique)

  let tx = drv.begin_tx()
  tx.savepoint("s1")
  tx.release_savepoint("s1")
  tx.commit()

  let unlock = drv.acquire_advisory_lock(99L)
  unlock()
}
