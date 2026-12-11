///|
async test "with_memory_migrated_db runs migrations, enforces D1GuardDriver by default, and cleans up on error" {
  let migrations : Array[@migrate.MigrationFile] = [
    {
      version: "0001",
      name: "create_items",
      up_sql: "CREATE TABLE items (id TEXT PRIMARY KEY, title TEXT NOT NULL);",
      down_sql: Some("DROP TABLE items;"),
    },
  ]

  // 1. Normal flow with d1_guard=true: table created, >100 params blocked, write-then-read in tx blocked
  let title = @migrate.with_memory_migrated_db(migrations, db => {
    ignore(
      @orm_query.raw_exec(
        db,
        "INSERT INTO items (id, title) VALUES (:id, :title)",
        params=[
          ("id", @orm_schema.SqlValue::Text("i1")),
          ("title", @orm_schema.SqlValue::Text("hello")),
        ],
      ),
    )
    let rows : Array[@orm_schema.SqlRow] = @orm_query.raw_query(
      db,
      "SELECT title FROM items WHERE id = :id",
      params=[("id", @orm_schema.SqlValue::Text("i1"))],
    )
    assert_eq(rows.length(), 1)
    let decoded : String = rows[0].decode_by_name("title")

    // Verify D1 >100 bind params guard is active
    let ids : Array[Int32] = []
    for i in 0..<101 {
      ids.push(i)
    }
    let (ph, params) = @orm_query.named_in_params(ids)
    let mut hit_param_limit = false
    let _ : Array[@orm_schema.SqlRow] = @orm_query.raw_query(
      db,
      "SELECT \{ph}",
      params~,
    ) catch {
      @codec.DataError::BackendError(code="D1_MAX_BIND_PARAMS_EXCEEDED", ..) => {
        hit_param_limit = true
        []
      }
      err => raise err
    }
    assert_true(hit_param_limit)

    // Verify D1 write-then-read inside transaction is blocked
    let mut hit_write_then_read = false
    db.transaction(tx => {
      ignore(
        @orm_query.raw_exec(
          tx,
          "INSERT INTO items (id, title) VALUES (:id, :title)",
          params=[
            ("id", @orm_schema.SqlValue::Text("i2")),
            ("title", @orm_schema.SqlValue::Text("tx")),
          ],
        ),
      )
      let _ : Array[@orm_schema.SqlRow] = @orm_query.raw_query(
        tx, "SELECT id FROM items",
      )
    }) catch {
      @codec.DataError::BackendError(code="D1_INTERACTIVE_TX_UNSUPPORTED", ..) =>
        hit_write_then_read = true
      err => raise err
    }
    assert_true(hit_write_then_read)
    decoded
  })
  assert_eq(title, "hello")

  // 2. d1_guard=false allows write-then-read inside transaction
  let count_in_tx = @migrate.with_memory_migrated_db(
    migrations,
    d1_guard=false,
    db => {
      db.transaction(tx => {
        ignore(
          @orm_query.raw_exec(
            tx,
            "INSERT INTO items (id, title) VALUES (:id, :title)",
            params=[
              ("id", @orm_schema.SqlValue::Text("i3")),
              ("title", @orm_schema.SqlValue::Text("unguarded")),
            ],
          ),
        )
        let rows : Array[@orm_schema.SqlRow] = @orm_query.raw_query(
          tx, "SELECT id FROM items",
        )
        rows.length()
      })
    },
  )
  assert_eq(count_in_tx, 1)

  // 3. Errors raised inside callback propagate cleanly after closing SQLite
  let mut caught_boom = false
  @migrate.with_memory_migrated_db(migrations, _db => fail("intentional boom")) catch {
    _ => caught_boom = true
  }
  assert_true(caught_boom)

  // 4. SQLite 12-step table-rebuild migration with PRAGMA foreign_key_check works even with d1_guard=true
  let rebuild_migrations : Array[@migrate.MigrationFile] = [
    {
      version: "0001",
      name: "init",
      up_sql: "CREATE TABLE items (id TEXT PRIMARY KEY, title TEXT NOT NULL);",
      down_sql: None,
    },
    {
      version: "0002",
      name: "rebuild_items",
      up_sql: "PRAGMA foreign_keys = OFF;\nCREATE TABLE items_new (id TEXT PRIMARY KEY, title TEXT NOT NULL, priority INTEGER NOT NULL DEFAULT 0);\nINSERT INTO items_new (id, title) SELECT id, title FROM items;\nDROP TABLE items;\nALTER TABLE items_new RENAME TO items;\nPRAGMA foreign_key_check;\nPRAGMA foreign_keys = ON;",
      down_sql: None,
    },
  ]
  let rebuilt_ok = @migrate.with_memory_migrated_db(rebuild_migrations, db => {
    ignore(
      @orm_query.raw_exec(
        db,
        "INSERT INTO items (id, title, priority) VALUES (:id, :title, :prio)",
        params=[
          ("id", @orm_schema.SqlValue::Text("r1")),
          ("title", @orm_schema.SqlValue::Text("rebuilt")),
          ("prio", @orm_schema.SqlValue::Int32(2)),
        ],
      ),
    )
    let rows : Array[@orm_schema.SqlRow] = @orm_query.raw_query(
      db, "SELECT priority FROM items WHERE id = 'r1'",
    )
    let p : Int32 = rows[0].decode_by_name("priority")
    p == 2
  })
  assert_true(rebuilt_ok)
}
