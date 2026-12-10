///|
async test "SqliteDriver in-memory CRUD, Int64 precision, blobs, and extended constraint errors" {
  let driver = @sqlite.SqliteDriver::open_memory()
  defer @async.protect_from_cancel(() => driver.close())

  ignore(
    @driver.SqlDriver::execute(
      driver,
      "CREATE TABLE users (id INTEGER PRIMARY KEY, email TEXT UNIQUE NOT NULL, avatar BLOB)",
      [],
    ),
  )
  ignore(
    @driver.SqlDriver::execute(
      driver,
      "CREATE TABLE posts (id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id))",
      [],
    ),
  )

  let big_id = 9007199254740993L
  let avatar = Bytes::from_array([b'\x89', b'P', b'N', b'G'])
  let ins = @driver.SqlDriver::execute(
    driver,
    "INSERT INTO users (id, email, avatar) VALUES (?, ?, ?)",
    [
      @orm_schema.SqlValue::Int64(big_id),
      @orm_schema.SqlValue::Text("ada@example.com"),
      @orm_schema.SqlValue::Bytes(avatar),
    ],
  )
  inspect(ins.rows_affected, content="1")

  let rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT id, email, avatar FROM users WHERE id = ?",
    [@orm_schema.SqlValue::Int64(big_id)],
  )
  inspect(rows.length(), content="1")
  debug_inspect(rows[0].get_at(0), content="Int64(9007199254740993)")
  debug_inspect(rows[0].get_at(1), content="Text(\"ada@example.com\")")
  inspect(
    rows[0].get_at(2) == @orm_schema.SqlValue::Bytes(avatar),
    content="true",
  )

  // UNIQUE violation -> DataError::UniqueViolation
  try
    ignore(
      @driver.SqlDriver::execute(
        driver,
        "INSERT INTO users (id, email) VALUES (?, ?)",
        [
          @orm_schema.SqlValue::Int64(2L),
          @orm_schema.SqlValue::Text("ada@example.com"),
        ],
      ),
    )
  catch {
    @codec.DataError::UniqueViolation(..) => ()
    other => fail("expected UniqueViolation, got \{Repr(other)}")
  } noraise {
    _ => fail("expected UniqueViolation")
  }

  // FOREIGN KEY violation -> DataError::ForeignKeyViolation (proves PRAGMA foreign_keys = ON)
  try
    ignore(
      @driver.SqlDriver::execute(
        driver,
        "INSERT INTO posts (id, user_id) VALUES (1, 99999)",
        [],
      ),
    )
  catch {
    @codec.DataError::ForeignKeyViolation(..) => ()
    other => fail("expected ForeignKeyViolation, got \{Repr(other)}")
  } noraise {
    _ => fail("expected ForeignKeyViolation")
  }
}

///|
async test "SqliteDriver integrates with ORM Db transactions and nested savepoints" {
  let driver = @sqlite.SqliteDriver::open_memory()
  defer @async.protect_from_cancel(() => driver.close())

  ignore(
    @driver.SqlDriver::execute(
      driver,
      "CREATE TABLE items (id INTEGER PRIMARY KEY, label TEXT NOT NULL)",
      [],
    ),
  )

  let db = @query.Db::Db(driver)
  db.transaction(tx => {
    ignore(
      @query.raw_exec(tx, "INSERT INTO items (id, label) VALUES (1, 'kept')"),
    )
    // Nested transaction uses SAVEPOINT and rolls back cleanly without aborting outer tx
    tx.transaction(inner => {
      ignore(
        @query.raw_exec(
          inner, "INSERT INTO items (id, label) VALUES (2, 'rolled-back')",
        ),
      )
      fail("abort inner savepoint")
    }) catch {
      _ => ()
    }
  })

  let rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT id, label FROM items ORDER BY id",
    [],
  )
  inspect(rows.length(), content="1")
  debug_inspect(rows[0].get_at(1), content="Text(\"kept\")")
}

///|
test "is_read_only_sql classifies SELECT vs mutating statements" {
  inspect(@sqlite.is_read_only_sql("SELECT * FROM users"), content="true")
  inspect(@sqlite.is_read_only_sql("PRAGMA journal_mode"), content="true")
  inspect(
    @sqlite.is_read_only_sql("PRAGMA journal_mode = WAL"),
    content="false",
  )
  inspect(
    @sqlite.is_read_only_sql("INSERT INTO t VALUES (1) RETURNING id"),
    content="false",
  )
  inspect(
    @sqlite.is_read_only_sql("WITH cte AS (SELECT 1) SELECT * FROM cte"),
    content="true",
  )
}

///|
async test "SqliteDriver preserves REAL 1.0, handles leading SQL comments and noop SQL" {
  assert_true(@sqlite.is_read_only_sql("-- comment\nSELECT 1"))
  assert_true(@sqlite.is_read_only_sql("/* block comment */ SELECT 1"))
  assert_false(@sqlite.is_read_only_sql("-- comment\nINSERT INTO t VALUES (1)"))
  let driver = @sqlite.SqliteDriver::open_memory()
  defer @async.protect_from_cancel(() => driver.close())
  ignore(@driver.SqlDriver::execute(driver, "CREATE TABLE nums (v REAL)", []))
  ignore(
    @driver.SqlDriver::execute(driver, "INSERT INTO nums (v) VALUES (?)", [
      @orm_schema.SqlValue::Double(1.0),
    ]),
  )
  let rows = @driver.SqlDriver::query_rows(
    driver,
    "/* read */ SELECT v FROM nums",
    [],
  )
  assert_eq(rows.length(), 1)
  match rows[0].values[0] {
    @orm_schema.SqlValue::Double(d) => assert_eq(d, 1.0)
    other => fail("expected Double(1.0), got \{Repr(other)}")
  }
}

///|
test "TASK-06: sqlite_parent_dir handles Unix, Windows, memory, bare, and URI paths" {
  assert_eq(@sqlite.sqlite_parent_dir(""), None)
  assert_eq(@sqlite.sqlite_parent_dir(":memory:"), None)
  assert_eq(@sqlite.sqlite_parent_dir("file:a/b/c.db?mode=rwc"), None)
  assert_eq(@sqlite.sqlite_parent_dir("local.db"), None)
  assert_eq(@sqlite.sqlite_parent_dir("./local.db"), None)
  assert_eq(@sqlite.sqlite_parent_dir("../local.db"), None)
  assert_eq(@sqlite.sqlite_parent_dir("/root.db"), None)
  assert_eq(@sqlite.sqlite_parent_dir("//root.db"), None)
  assert_eq(@sqlite.sqlite_parent_dir("C:\\root.db"), None)
  assert_eq(@sqlite.sqlite_parent_dir("C:\\\\root.db"), None)
  assert_eq(@sqlite.sqlite_parent_dir("C:/root.db"), None)
  assert_eq(@sqlite.sqlite_parent_dir("data/sub/"), None)
  assert_eq(@sqlite.sqlite_parent_dir("data\\sub\\"), None)
  assert_eq(@sqlite.sqlite_parent_dir("\\\\server\\test.db"), None)
  assert_eq(@sqlite.sqlite_parent_dir("\\\\server\\share\\test.db"), None)
  assert_eq(
    @sqlite.sqlite_parent_dir("\\\\server\\share\\sub\\test.db"),
    Some("\\\\server\\share\\sub"),
  )
  assert_eq(@sqlite.sqlite_parent_dir("data/sub/app.db"), Some("data/sub"))
  assert_eq(
    @sqlite.sqlite_parent_dir("/var/lib/ciallo/app.db"),
    Some("/var/lib/ciallo"),
  )
  assert_eq(
    @sqlite.sqlite_parent_dir("C:\\data\\sub\\app.db"),
    Some("C:\\data\\sub"),
  )
}
