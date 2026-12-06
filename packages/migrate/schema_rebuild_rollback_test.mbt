///|
test "diff_schemas generates indexes, foreign keys, composite PK, and SQLite 12-step rebuild" {
  let prev = @migrate.SchemaSnapshot::empty()
  let t_members = @migrate.TableDef::TableDef(
    name="org_members",
    columns=[
      @migrate.ColumnDef::ColumnDef(name="org_id", sql_type="BIGINT"),
      @migrate.ColumnDef::ColumnDef(name="user_id", sql_type="BIGINT"),
      @migrate.ColumnDef::ColumnDef(name="role", sql_type="TEXT"),
    ],
    indexes=[
      @migrate.IndexDef::IndexDef(name="idx_org_members_role", columns=[
        "org_id", "role",
      ]),
      @migrate.IndexDef::IndexDef(
        name="uq_org_members_user",
        columns=["user_id"],
        unique=true,
      ),
    ],
    foreign_keys=[
      @migrate.ForeignKeyDef::ForeignKeyDef(
        name="fk_org_members_user",
        columns=["user_id"],
        ref_table="users",
        ref_columns=["id"],
        on_delete=@migrate.ForeignKeyAction::Cascade,
      ),
    ],
    composite_primary_key=["org_id", "user_id"],
  )
  let snap1 : @migrate.SchemaSnapshot = { tables: [t_members], }
  let d_pg = @migrate.diff_schemas(
    prev,
    snap1,
    dialect=@dialect.DialectKind::Postgres,
  )
  assert_true(d_pg.up_sql.contains("PRIMARY KEY (\"org_id\", \"user_id\")"))
  assert_true(
    d_pg.up_sql.contains(
      "CONSTRAINT \"fk_org_members_user\" FOREIGN KEY (\"user_id\") REFERENCES \"users\" (\"id\") ON DELETE CASCADE",
    ),
  )
  assert_true(
    d_pg.up_sql.contains(
      "CREATE INDEX \"idx_org_members_role\" ON \"org_members\" (\"org_id\", \"role\");",
    ),
  )
  assert_true(
    d_pg.up_sql.contains(
      "CREATE UNIQUE INDEX \"uq_org_members_user\" ON \"org_members\" (\"user_id\");",
    ),
  )

  // SQLite altering a column's nullability/type triggers full 12-step safe rebuild
  let t_members_v2 = @migrate.TableDef::TableDef(
    name="org_members",
    columns=[
      @migrate.ColumnDef::ColumnDef(name="org_id", sql_type="BIGINT"),
      @migrate.ColumnDef::ColumnDef(name="user_id", sql_type="BIGINT"),
      @migrate.ColumnDef::ColumnDef(name="role", sql_type="TEXT", nullable=true),
    ],
    indexes=t_members.indexes,
    foreign_keys=t_members.foreign_keys,
    composite_primary_key=t_members.composite_primary_key,
  )
  let snap2 : @migrate.SchemaSnapshot = { tables: [t_members_v2], }
  let d_sqlite = @migrate.diff_schemas(
    snap1,
    snap2,
    dialect=@dialect.DialectKind::Sqlite,
  )
  assert_true(d_sqlite.up_sql.contains("PRAGMA foreign_keys = OFF;"))
  assert_true(
    d_sqlite.up_sql.contains("CREATE TABLE \"_ciallo_new_org_members\""),
  )
  assert_true(
    d_sqlite.up_sql.contains(
      "INSERT INTO \"_ciallo_new_org_members\" (\"org_id\", \"user_id\", \"role\") SELECT \"org_id\", \"user_id\", \"role\" FROM \"org_members\";",
    ),
  )
  assert_true(
    d_sqlite.up_sql.contains(
      "ALTER TABLE \"_ciallo_new_org_members\" RENAME TO \"org_members\";",
    ),
  )
  assert_true(d_sqlite.up_sql.contains("PRAGMA foreign_key_check;"))
  assert_true(d_sqlite.up_sql.contains("PRAGMA foreign_keys = ON;"))
}

///|
async test "rollback_migrations reverts applied migrations in reverse order and deletes ledger rows" {
  let executed_sql : Array[String] = []
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  mock.set_query_handler((sql, _params, tables) => {
    if sql.contains("\"_ciallo_migrations\"") {
      tables.get("_ciallo_migrations").unwrap_or([])
    } else {
      []
    }
  })
  mock.set_exec_handler((sql, params, tables) => {
    executed_sql.push(sql)
    if sql.contains("INSERT INTO \"_ciallo_migrations\"") {
      let cur = tables.get("_ciallo_migrations").unwrap_or([]).copy()
      cur.push(
        @orm_schema.SqlRow::SqlRow(
          columns=["version", "name", "checksum_sha256", "applied_at_ms"],
          values=params,
        ),
      )
      tables["_ciallo_migrations"] = cur
    } else if sql.contains("DELETE FROM \"_ciallo_migrations\"") {
      let target = match params[0] {
        @orm_schema.SqlValue::Text(v) => v
        _ => ""
      }
      let cur = tables.get("_ciallo_migrations").unwrap_or([])
      let kept : Array[@orm_schema.SqlRow] = []
      for r in cur {
        let v : String = r.decode_at(0)
        if v != target {
          kept.push(r)
        }
      }
      tables["_ciallo_migrations"] = kept
    }
    @driver.ExecResult::ExecResult(rows_affected=1L)
  })

  let m1 : @migrate.MigrationFile = {
    version: "001",
    name: "create_a",
    up_sql: "CREATE TABLE a (id BIGINT PRIMARY KEY);",
    down_sql: Some("DROP TABLE a;"),
  }
  let m2 : @migrate.MigrationFile = {
    version: "002",
    name: "create_b",
    up_sql: "CREATE TABLE b (id BIGINT PRIMARY KEY);",
    down_sql: Some("DROP TABLE b;"),
  }
  ignore(@migrate.apply_migrations(mock, [m1, m2]))
  let reverted = @migrate.rollback_migrations(mock, [m1, m2], steps=1)
  assert_eq(reverted.length(), 1)
  assert_eq(reverted[0].version, "002")
  assert_true(executed_sql.contains("DROP TABLE b;"))
  let st = @migrate.migration_status(mock, [m1, m2])
  assert_true(st[0].applied)
  assert_false(st[1].applied)
}

///|
async test "DATA-05: PRAGMA foreign_key_check violation aborts migration and diff_schemas reports destructive warnings" {
  // 1. diff_schemas flags DROP COLUMN / suspected rename and DROP TABLE
  let prev : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="users", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(name="old_name", sql_type="TEXT"),
      ]),
      @migrate.TableDef::TableDef(name="legacy", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
        ),
      ]),
    ],
  }
  let next : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="users", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(name="full_name", sql_type="TEXT"),
      ]),
    ],
  }
  let diff = @migrate.diff_schemas(prev, next)
  assert_true(diff.has_destructive_changes())
  assert_eq(diff.destructive_warnings.length(), 3)
  assert_true(
    diff.destructive_warnings.iter().any(w => w.contains("suspected rename")),
  )
  assert_true(
    diff.destructive_warnings
    .iter()
    .any(w => w.contains("ADD COLUMN users.full_name")),
  )
  assert_true(
    diff.destructive_warnings.iter().any(w => w.contains("DROP TABLE legacy")),
  )

  // 2. SQLite PRAGMA foreign_key_check returning violation rows must fail & rollback migration
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Sqlite,
  )
  mock.set_query_handler((sql, _params, _tables) => {
    if sql.to_upper().contains("FOREIGN_KEY_CHECK") {
      [
        @orm_schema.SqlRow::SqlRow(
          columns=["table", "rowid", "parent", "fkid"],
          values=[
            @orm_schema.SqlValue::Text("orders"),
            @orm_schema.SqlValue::Int64(1L),
            @orm_schema.SqlValue::Text("users"),
            @orm_schema.SqlValue::Int64(0L),
          ],
        ),
      ]
    } else {
      []
    }
  })
  let bad_mig : @migrate.MigrationFile = {
    version: "001",
    name: "bad_fk_rebuild",
    up_sql: "-- disable fk\nPRAGMA foreign_keys = 0;\nCREATE TABLE t (id INTEGER);\n-- verify fk\nPRAGMA foreign_key_check;\nPRAGMA foreign_keys = 1;",
    down_sql: None,
  }
  try ignore(@migrate.apply_migrations(mock, [bad_mig])) catch {
    @migrate.MigrateError::ApplyFailed(message~, ..) =>
      assert_true(message.contains("foreign_key_check"))
    other => fail("expected MigrateError::ApplyFailed, got \{Repr(other)}")
  } noraise {
    _ => fail("expected PRAGMA foreign_key_check violation to abort migration")
  }

  // Destructive diff warnings must also flag column type changes and NOT NULL narrowing
  let prev_snap : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="accounts", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="INTEGER",
          nullable=false,
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(
          name="balance",
          sql_type="BIGINT",
          nullable=true,
        ),
      ]),
    ],
  }
  let next_snap : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="accounts", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="INTEGER",
          nullable=false,
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(
          name="balance",
          sql_type="INTEGER",
          nullable=false,
        ),
      ]),
    ],
  }
  let diff_warn = @migrate.diff_schemas(
    prev_snap,
    next_snap,
    dialect=@dialect.DialectKind::Postgres,
  )
  assert_true(diff_warn.has_destructive_changes())
  assert_true(
    diff_warn.destructive_warnings
    .iter()
    .any(w => w.contains("TYPE BIGINT -> INTEGER")),
  )
  assert_true(
    diff_warn.destructive_warnings.iter().any(w => w.contains("SET NOT NULL")),
  )
}
