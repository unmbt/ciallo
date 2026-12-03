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
