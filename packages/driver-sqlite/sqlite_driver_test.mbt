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

///|
async test "SqliteDriver supports FTS5 bm25, JSON1 json_extract, and BLOB round-trip" {
  let driver = @sqlite.SqliteDriver::open_memory()
  defer @async.protect_from_cancel(() => driver.close())
  ignore(
    @driver.SqlDriver::execute(
      driver,
      "CREATE VIRTUAL TABLE docs_fts USING fts5(title, body, tokenize='unicode61')",
      [],
    ),
  )
  ignore(
    @driver.SqlDriver::execute(
      driver,
      "INSERT INTO docs_fts(title, body) VALUES (?, ?)",
      [
        @orm_schema.SqlValue::Text("Cyrene Memory"),
        @orm_schema.SqlValue::Text(
          "MoonBit native hybrid search with SQLite FTS5",
        ),
      ],
    ),
  )
  ignore(
    @driver.SqlDriver::execute(
      driver,
      "INSERT INTO docs_fts(title, body) VALUES (?, ?)",
      [
        @orm_schema.SqlValue::Text("Other Note"),
        @orm_schema.SqlValue::Text("Unrelated gardening recipe"),
      ],
    ),
  )
  let fts_rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT title, bm25(docs_fts, 4.0, 1.0) AS score FROM docs_fts WHERE docs_fts MATCH ? ORDER BY score ASC",
    [@orm_schema.SqlValue::Text("moonbit")],
  )
  assert_eq(fts_rows.length(), 1)
  match fts_rows[0].values[0] {
    @orm_schema.SqlValue::Text(t) => assert_eq(t, "Cyrene Memory")
    other => fail("expected Text title, got \{Repr(other)}")
  }
  match fts_rows[0].values[1] {
    @orm_schema.SqlValue::Double(s) => assert_true(s < 0.0)
    other => fail("expected negative bm25 Double, got \{Repr(other)}")
  }
  let json_rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT json_extract('{\"model\":\"qwen3-embedding\",\"dim\":2560}', '$.dim')",
    [],
  )
  assert_eq(json_rows.length(), 1)
  match json_rows[0].values[0] {
    @orm_schema.SqlValue::Int64(n) => assert_eq(n, 2560L)
    @orm_schema.SqlValue::Int32(n) => assert_eq(n, 2560)
    other => fail("expected 2560, got \{Repr(other)}")
  }
  ignore(
    @driver.SqlDriver::execute(
      driver,
      "CREATE TABLE vec_blobs (id INTEGER PRIMARY KEY, payload BLOB NOT NULL)",
      [],
    ),
  )
  let sample : Bytes = b"\x00\x7f\x80\xff\x01\x02"
  ignore(
    @driver.SqlDriver::execute(
      driver,
      "INSERT INTO vec_blobs(id, payload) VALUES (?, ?)",
      [@orm_schema.SqlValue::Int64(1L), @orm_schema.SqlValue::Bytes(sample)],
    ),
  )
  let blob_rows = @driver.SqlDriver::query_rows(
    driver,
    "SELECT payload FROM vec_blobs WHERE id = ?",
    [@orm_schema.SqlValue::Int64(1L)],
  )
  assert_eq(blob_rows.length(), 1)
  match blob_rows[0].values[0] {
    @orm_schema.SqlValue::Bytes(got) => assert_eq(got, sample)
    other => fail("expected Bytes payload, got \{Repr(other)}")
  }
}
