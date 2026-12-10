///|
extern "js" fn create_mock_d1() -> @d1.D1Database =
  #| () => {
  #|   const rows = [];
  #|   return {
  #|     prepare(sql) {
  #|       let bound = [];
  #|       return {
  #|         bind(...args) {
  #|           bound = args;
  #|           return this;
  #|         },
  #|         async all() {
  #|           if (sql.includes("SELECT")) {
  #|             return { results: rows.filter((r) => bound.length === 0 || r.email === bound[0]) };
  #|           }
  #|           return { results: [] };
  #|         },
  #|         async run() {
  #|           if (sql.includes("INSERT")) {
  #|             if (rows.some((r) => r.email === bound[0])) {
  #|               throw new Error("D1_ERROR: UNIQUE constraint failed: users.email");
  #|             }
  #|             const id = rows.length + 1;
  #|             rows.push({ id, email: bound[0], name: bound[1] });
  #|             return { meta: { changes: 1, last_row_id: id } };
  #|           }
  #|           return { meta: { changes: 0, last_row_id: null } };
  #|         }
  #|       };
  #|     }
  #|   };
  #| }

///|
async test "D1Driver executes SQLite dialect queries and maps UNIQUE constraint errors" {
  let drv = @d1.D1Driver::D1Driver(create_mock_d1())
  let db = @query.Db::Db(drv)

  let res = @query.raw_exec(
    db,
    "INSERT INTO users (email, name) VALUES (:email, :name)",
    params=[
      ("email", @orm_schema.SqlValue::Text("ciallo@unmbt.dev")),
      ("name", @orm_schema.SqlValue::Text("Ciallo")),
    ],
  )
  assert_eq(res.rows_affected, 1L)
  assert_eq(res.last_insert_id, Some(1L))

  let fetched : Array[@orm_schema.SqlRow] = @query.raw_query(
    db,
    "SELECT id, email, name FROM users WHERE email = :email",
    params=[("email", @orm_schema.SqlValue::Text("ciallo@unmbt.dev"))],
  )
  assert_eq(fetched.length(), 1)
  assert_eq(fetched[0].decode_by_name("name"), "Ciallo")

  // Duplicate email triggers DataError::UniqueViolation
  let caught_unique = try {
    ignore(
      @query.raw_exec(
        db,
        "INSERT INTO users (email, name) VALUES (:email, :name)",
        params=[
          ("email", @orm_schema.SqlValue::Text("ciallo@unmbt.dev")),
          ("name", @orm_schema.SqlValue::Text("Dup")),
        ],
      ),
    )
    false
  } catch {
    @codec.DataError::UniqueViolation(..) => true
    _ => false
  }
  assert_true(caught_unique)
}

///|
extern "js" fn create_strict_d1_mock() -> @d1.D1Database =
  #| () => {
  #|   const committed = [];
  #|   const store = [];
  #|   return {
  #|     prepare(sql) {
  #|       if (/^\s*(BEGIN|COMMIT|ROLLBACK|SAVEPOINT)/i.test(sql)) {
  #|         throw new Error("D1_ERROR: Cannot use manual transaction SQL: " + sql);
  #|       }
  #|       let bound = [];
  #|       return {
  #|         __sql: sql,
  #|         __getBound: () => bound,
  #|         bind(...args) {
  #|           bound = args;
  #|           return this;
  #|         },
  #|         async all() {
  #|           return { results: store.slice() };
  #|         },
  #|         async run() {
  #|           store.push({ id: bound[0], val: bound[1] });
  #|           return { meta: { changes: 1, last_row_id: 1 } };
  #|         },
  #|       };
  #|     },
  #|     async batch(stmts) {
  #|       for (const s of stmts) {
  #|         const b = s.__getBound();
  #|         committed.push({ sql: s.__sql, bound: b });
  #|         store.push({ id: b[0], val: b[1] });
  #|       }
  #|       return stmts.map(() => ({ success: true, results: [] }));
  #|     },
  #|   };
  #| }

///|
async test "D1Driver preserves 64-bit Snowflake Int64 precision and executes transactions via atomic d1.batch() without BEGIN" {
  let drv = @d1.D1Driver::D1Driver(create_strict_d1_mock())
  let db = @query.Db::Db(drv)
  let snowflake_id = 7234567890123456789L

  // Buffered batch transaction (must NOT emit BEGIN/COMMIT, must support savepoint rollback)
  db.transaction(tx => {
    ignore(
      @query.raw_exec(tx, "INSERT INTO events (id, val) VALUES (:id, :val)", params=[
        ("id", @orm_schema.SqlValue::Int64(snowflake_id)),
        ("val", @orm_schema.SqlValue::Text("kept")),
      ]),
    )
    ignore(
      tx.transaction(inner => {
        ignore(
          @query.raw_exec(
            inner,
            "INSERT INTO events (id, val) VALUES (:id, :val)",
            params=[
              ("id", @orm_schema.SqlValue::Int64(999L)),
              ("val", @orm_schema.SqlValue::Text("rolled-back")),
            ],
          ),
        )
        raise @codec.DataError::BackendError(code="ABORT", message="undo inner")
      }) catch {
        _ => ()
      },
    )
  })

  let rows : Array[@orm_schema.SqlRow] = @query.raw_query(
    db, "SELECT id, val FROM events",
  )
  assert_eq(rows.length(), 1)
  // Bound as exact base-10 string for > 2^53-1 so zero low-bit corruption
  assert_eq(rows[0].decode_by_name("id"), "7234567890123456789")
  assert_eq(rows[0].decode_by_name("val"), "kept")

  // DATA-04: D1Driver caps max_bind_params at 100 and blocks write/RETURNING queries in D1Tx::query_rows
  assert_eq(@driver.SqlDriver::max_bind_params(drv), 100)
  let tx = @driver.SqlDriver::begin_tx(drv)
  assert_eq(tx.max_bind_params(), 100)
  try
    ignore(
      tx.query_rows("INSERT INTO events (id, val) VALUES (?, ?) RETURNING id", [
        @orm_schema.SqlValue::Int64(1L),
        @orm_schema.SqlValue::Text("bypass"),
      ]),
    )
  catch {
    @codec.DataError::BackendError(code~, ..) =>
      assert_eq(code, "D1_WRITE_QUERY_IN_TX_UNSUPPORTED")
    other =>
      fail("expected D1_WRITE_QUERY_IN_TX_UNSUPPORTED, got \{Repr(other)}")
  } noraise {
    _ => fail("expected write query in D1Tx::query_rows to be rejected")
  }
  // Multi-statement write bypass (`SELECT 1; INSERT ...`) must also be rejected
  try
    ignore(tx.query_rows("SELECT 1; INSERT INTO events VALUES (2, 'x')", []))
  catch {
    @codec.DataError::BackendError(code~, ..) =>
      assert_eq(code, "D1_WRITE_QUERY_IN_TX_UNSUPPORTED")
    other =>
      fail("expected D1_WRITE_QUERY_IN_TX_UNSUPPORTED, got \{Repr(other)}")
  } noraise {
    _ =>
      fail("expected multi-statement write in D1Tx::query_rows to be rejected")
  }
  tx.rollback()
}

///|
extern "js" fn js_mock_raw_d1_db() -> @d1.D1Database =
  #| () => ({
  #|   prepare(sql) {
  #|     let bound = [];
  #|     return {
  #|       bind(...args) { bound = args; return this; },
  #|       async raw(opts) {
  #|         if (!opts || !opts.columnNames) throw new Error("expected columnNames: true");
  #|         return [
  #|           ["id", "id", "blob_arr", "blob_u8"],
  #|           [101, 202, [137, 80, 78, 71], new Uint8Array([1, 2, 3])],
  #|         ];
  #|       },
  #|       async run() { return { success: true, meta: { changes: 1, last_row_id: 1 } }; },
  #|       async all() { return { success: true, results: [] }; },
  #|     };
  #|   },
  #|   async batch(stmts) {
  #|     return stmts.map(() => ({ success: true, meta: { changes: 1 } }));
  #|   },
  #| })

///|
async test "D1 stmt.raw preserves duplicate JOIN columns, decodes BLOBs as Bytes, and keeps rolled-back savepoint active" {
  let driver = @d1.D1Driver::D1Driver(js_mock_raw_d1_db())
  let rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT u.id, p.id, p.blob_arr, p.blob_u8 FROM users u JOIN posts p ON u.id = p.user_id",
    [],
  )
  assert_eq(rows.length(), 1)
  debug_inspect(rows[0].get_at(0), content="Int64(101)")
  debug_inspect(rows[0].get_at(1), content="Int64(202)")
  assert_eq(rows[0].get_at(2), @orm_schema.SqlValue::Bytes(b"\x89PNG"))
  assert_eq(rows[0].get_at(3), @orm_schema.SqlValue::Bytes(b"\x01\x02\x03"))

  // Savepoint reuse after rollback_to_savepoint + unknown savepoint error + read-only WITH CTE in D1Tx
  let tx = @driver.SqlDriver::begin_tx(driver)
  let cte_rows = tx.query_rows(
    "WITH active AS (SELECT id FROM users) SELECT * FROM active",
    [],
  )
  assert_eq(cte_rows.length(), 1)
  tx.savepoint("sp1")
  ignore(tx.execute("INSERT INTO t VALUES (1)", []))
  tx.rollback_to_savepoint("sp1")
  // sp1 must remain active so a second rollback_to_savepoint + release_savepoint succeed
  ignore(tx.execute("INSERT INTO t VALUES (2)", []))
  tx.rollback_to_savepoint("sp1")
  tx.release_savepoint("sp1")
  let missing_err = try {
    tx.release_savepoint("nonexistent")
    false
  } catch {
    @codec.DataError::BackendError(code="D1_NO_SUCH_SAVEPOINT", ..) => true
    _ => false
  }
  assert_true(missing_err)
  tx.commit()
}

///|
#external
priv type MockCfEnv

///|
extern "js" fn js_make_d1_env(db : @d1.D1Database) -> MockCfEnv =
  #| (db) => ({ DB: db, NOT_D1: { foo: 1 }, STR_VAR: "hello" })

///|
async test "TASK-04: D1Database::from_env and D1Driver::from_env extract D1 binding without adapter-js dependency" {
  let env = js_make_d1_env(js_mock_raw_d1_db())
  assert_true(@d1.D1Database::from_env(env) is Some(_))
  assert_true(@d1.D1Database::from_env(env, key="NOT_D1") is None)
  assert_true(@d1.D1Database::from_env(env, key="STR_VAR") is None)
  assert_true(@d1.D1Database::from_env(env, key="MISSING") is None)
  assert_true(@d1.D1Database::from_env(env, key="toString") is None)

  let driver = match @d1.D1Driver::from_env(env) {
    Some(d) => d
    None => fail("expected D1Driver from env.DB")
  }
  let rows = @driver.SqlDriver::query_rows(driver, "SELECT 1", [])
  assert_eq(rows.length(), 1)
}
