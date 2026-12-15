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

///|
test "diff_schemas enforces global FK/table/column/PK/default ordering across PG and MySQL" {
  // 1. Cross-table FK topological ordering: child `orders` listed before parent `users`
  let users_tbl = @migrate.TableDef::TableDef(name="users", columns=[
    @migrate.ColumnDef::ColumnDef(
      name="id",
      sql_type="BIGINT",
      primary_key=true,
    ),
  ])
  let orders_tbl = @migrate.TableDef::TableDef(
    name="orders",
    columns=[
      @migrate.ColumnDef::ColumnDef(
        name="id",
        sql_type="BIGINT",
        primary_key=true,
      ),
      @migrate.ColumnDef::ColumnDef(name="user_id", sql_type="BIGINT"),
    ],
    foreign_keys=[
      @migrate.ForeignKeyDef::ForeignKeyDef(
        name="fk_orders_user",
        columns=["user_id"],
        ref_table="users",
        ref_columns=["id"],
      ),
    ],
  )
  let add_diff = @migrate.diff_schemas(
    @migrate.SchemaSnapshot::empty(),
    { tables: [orders_tbl, users_tbl], },
    dialect=@dialect.DialectKind::Postgres,
  )
  assert_true(
    add_diff.up_sql.find("CREATE TABLE \"users\"").unwrap() <
    add_diff.up_sql.find("CREATE TABLE \"orders\"").unwrap(),
  )
  assert_true(
    add_diff.up_sql.find("CREATE TABLE \"orders\"").unwrap() <
    add_diff.up_sql.find("ADD CONSTRAINT \"fk_orders_user\"").unwrap(),
  )
  assert_true(
    add_diff.down_sql
    .find("DROP CONSTRAINT IF EXISTS \"fk_orders_user\"")
    .unwrap() <
    add_diff.down_sql.find("DROP TABLE IF EXISTS \"orders\"").unwrap(),
  )
  assert_true(
    add_diff.down_sql.find("DROP TABLE IF EXISTS \"orders\"").unwrap() <
    add_diff.down_sql.find("DROP TABLE IF EXISTS \"users\"").unwrap(),
  )

  // 2. PG TYPE + DEFAULT transition drops old default before TYPE (and reversed down drops new default before TYPE)
  let p_cfg : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="cfg", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(
          name="val",
          sql_type="TEXT",
          default_expr="'abc'",
        ),
      ]),
    ],
  }
  let n_cfg : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="cfg", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(
          name="val",
          sql_type="INT",
          default_expr="0",
        ),
      ]),
    ],
  }
  let cfg_diff = @migrate.diff_schemas(
    p_cfg,
    n_cfg,
    dialect=@dialect.DialectKind::Postgres,
  )
  assert_true(
    cfg_diff.up_sql.find("DROP DEFAULT").unwrap() <
    cfg_diff.up_sql.find("TYPE INT").unwrap(),
  )
  assert_true(
    cfg_diff.up_sql.find("TYPE INT").unwrap() <
    cfg_diff.up_sql.find("SET DEFAULT 0").unwrap(),
  )
  assert_true(
    cfg_diff.down_sql.find("DROP DEFAULT").unwrap() <
    cfg_diff.down_sql.find("TYPE TEXT").unwrap(),
  )
  assert_true(
    cfg_diff.down_sql.find("TYPE TEXT").unwrap() <
    cfg_diff.down_sql.find("SET DEFAULT 'abc'").unwrap(),
  )

  // 3. MySQL MODIFY COLUMN runs AFTER DROP FOREIGN KEY / DROP INDEX, and composite PK alterations are emitted
  let p_my : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(
        name="items",
        columns=[
          @migrate.ColumnDef::ColumnDef(name="a", sql_type="INT"),
          @migrate.ColumnDef::ColumnDef(name="b", sql_type="VARCHAR(64)"),
        ],
        indexes=[@migrate.IndexDef::IndexDef(name="idx_b", columns=["b"])],
        foreign_keys=[
          @migrate.ForeignKeyDef::ForeignKeyDef(
            name="fk_a",
            columns=["a"],
            ref_table="parents",
            ref_columns=["id"],
          ),
        ],
        composite_primary_key=["a"],
      ),
    ],
  }
  let n_my : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(
        name="items",
        columns=[
          @migrate.ColumnDef::ColumnDef(name="a", sql_type="BIGINT"),
          @migrate.ColumnDef::ColumnDef(name="b", sql_type="TEXT"),
        ],
        indexes=[],
        foreign_keys=[],
        composite_primary_key=["a", "b"],
      ),
    ],
  }
  let my_diff = @migrate.diff_schemas(
    p_my,
    n_my,
    dialect=@dialect.DialectKind::MySql,
  )
  assert_true(
    my_diff.up_sql.find("DROP FOREIGN KEY `fk_a`").unwrap() <
    my_diff.up_sql.find("DROP INDEX `idx_b`").unwrap(),
  )
  assert_true(
    my_diff.up_sql.find("DROP INDEX `idx_b`").unwrap() <
    my_diff.up_sql.find("DROP PRIMARY KEY").unwrap(),
  )
  assert_true(
    my_diff.up_sql.find("DROP PRIMARY KEY").unwrap() <
    my_diff.up_sql.find("MODIFY COLUMN `a` BIGINT").unwrap(),
  )
  assert_true(
    my_diff.up_sql.find("MODIFY COLUMN `b` TEXT").unwrap() <
    my_diff.up_sql.find("ADD PRIMARY KEY (`a`, `b`)").unwrap(),
  )
  assert_true(
    my_diff.down_sql.find("DROP PRIMARY KEY").unwrap() <
    my_diff.down_sql.find("MODIFY COLUMN `a` INT").unwrap(),
  )
  assert_true(
    my_diff.down_sql.find("MODIFY COLUMN `b` VARCHAR(64)").unwrap() <
    my_diff.down_sql.find("ADD PRIMARY KEY (`a`)").unwrap(),
  )
  assert_true(
    my_diff.down_sql.find("ADD PRIMARY KEY (`a`)").unwrap() <
    my_diff.down_sql.find("CREATE INDEX `idx_b`").unwrap(),
  )
  assert_true(
    my_diff.down_sql.find("CREATE INDEX `idx_b`").unwrap() <
    my_diff.down_sql.find("ADD CONSTRAINT `fk_a`").unwrap(),
  )

  // 4. Sixth-pass regressions:
  // (a) Unchanged FK recreated when parent PK changes (PG) & when MySQL child supporting index widens
  let p_rel : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="parent", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(name="tenant_id", sql_type="BIGINT"),
      ]),
      @migrate.TableDef::TableDef(
        name="child",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="BIGINT",
            primary_key=true,
          ),
          @migrate.ColumnDef::ColumnDef(name="parent_id", sql_type="BIGINT"),
          @migrate.ColumnDef::ColumnDef(name="created_at", sql_type="BIGINT"),
        ],
        indexes=[
          @migrate.IndexDef::IndexDef(name="idx_child_parent", columns=[
            "parent_id",
          ]),
        ],
        foreign_keys=[
          @migrate.ForeignKeyDef::ForeignKeyDef(
            name="fk_child_parent",
            columns=["parent_id"],
            ref_table="parent",
            ref_columns=["id"],
          ),
        ],
      ),
    ],
  }
  let n_rel : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(
        name="parent",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="BIGINT",
            unique=true,
          ),
          @migrate.ColumnDef::ColumnDef(name="tenant_id", sql_type="BIGINT"),
        ],
        composite_primary_key=["tenant_id", "id"],
      ),
      @migrate.TableDef::TableDef(
        name="child",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="BIGINT",
            primary_key=true,
          ),
          @migrate.ColumnDef::ColumnDef(name="parent_id", sql_type="BIGINT"),
          @migrate.ColumnDef::ColumnDef(name="created_at", sql_type="BIGINT"),
        ],
        indexes=[
          @migrate.IndexDef::IndexDef(name="idx_child_parent", columns=[
            "parent_id", "created_at",
          ]),
        ],
        foreign_keys=[
          @migrate.ForeignKeyDef::ForeignKeyDef(
            name="fk_child_parent",
            columns=["parent_id"],
            ref_table="parent",
            ref_columns=["id"],
          ),
        ],
      ),
    ],
  }
  let rel_pg = @migrate.diff_schemas(
    p_rel,
    n_rel,
    dialect=@dialect.DialectKind::Postgres,
  )
  assert_true(
    rel_pg.up_sql.find("DROP CONSTRAINT IF EXISTS \"fk_child_parent\"").unwrap() <
    rel_pg.up_sql.find("DROP CONSTRAINT \"parent_pkey\"").unwrap(),
  )
  assert_true(
    rel_pg.up_sql.find("ADD CONSTRAINT \"uq_parent_id\"").unwrap() <
    rel_pg.up_sql.find("ADD CONSTRAINT \"fk_child_parent\"").unwrap(),
  )

  // (b) SQLite rebuilt parent + dropped child defers global PRAGMA foreign_key_check until after DROP TABLE
  let p_sq : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="p", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="INTEGER",
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(name="code", sql_type="TEXT", unique=true),
      ]),
      @migrate.TableDef::TableDef(
        name="c",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="INTEGER",
            primary_key=true,
          ),
          @migrate.ColumnDef::ColumnDef(name="p_code", sql_type="TEXT"),
        ],
        foreign_keys=[
          @migrate.ForeignKeyDef::ForeignKeyDef(
            name="fk_c_p",
            columns=["p_code"],
            ref_table="p",
            ref_columns=["code"],
          ),
        ],
      ),
    ],
  }
  let n_sq : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="p", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="INTEGER",
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(
          name="code",
          sql_type="TEXT",
          unique=false,
        ),
      ]),
    ],
  }
  let sq_diff = @migrate.diff_schemas(
    p_sq,
    n_sq,
    dialect=@dialect.DialectKind::Sqlite,
  )
  assert_true(
    sq_diff.up_sql.find("DROP TABLE IF EXISTS \"c\"").unwrap() <
    sq_diff.up_sql.find("PRAGMA foreign_key_check;").unwrap(),
  )
  assert_true(
    sq_diff.down_sql.find("PRAGMA foreign_keys = OFF;").unwrap() <
    sq_diff.down_sql.find("CREATE TABLE \"c\"").unwrap(),
  )
  assert_true(
    sq_diff.down_sql.find("CREATE TABLE \"c\"").unwrap() <
    sq_diff.down_sql.find("PRAGMA foreign_key_check;").unwrap(),
  )

  // (c) Postgres preserves BIGSERIAL when pk_changed == true
  let p_ser : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="u", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="code",
          sql_type="TEXT",
          primary_key=true,
        ),
      ]),
    ],
  }
  let n_ser : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="u", columns=[
        @migrate.ColumnDef::ColumnDef(name="code", sql_type="TEXT"),
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
          auto_increment=true,
        ),
      ]),
    ],
  }
  let ser_diff = @migrate.diff_schemas(
    p_ser,
    n_ser,
    dialect=@dialect.DialectKind::Postgres,
  )
  assert_true(
    ser_diff.up_sql.contains(
      "ALTER TABLE \"u\" ADD COLUMN \"id\" BIGSERIAL NOT NULL;",
    ),
  )

  // 5. Seventh-pass regressions:
  // (a) MySQL non-PK AUTO_INCREMENT added alongside new index (PK unchanged) runs AFTER CREATE INDEX
  let p_my_ai : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="jobs", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
        ),
        @migrate.ColumnDef::ColumnDef(name="seq", sql_type="BIGINT"),
      ]),
    ],
  }
  let n_my_ai : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(
        name="jobs",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="BIGINT",
            primary_key=true,
          ),
          @migrate.ColumnDef::ColumnDef(
            name="seq",
            sql_type="BIGINT",
            auto_increment=true,
          ),
        ],
        indexes=[
          @migrate.IndexDef::IndexDef(name="idx_jobs_seq", columns=["seq"]),
        ],
      ),
    ],
  }
  let my_ai_diff = @migrate.diff_schemas(
    p_my_ai,
    n_my_ai,
    dialect=@dialect.DialectKind::MySql,
  )
  assert_true(
    my_ai_diff.up_sql.find("CREATE INDEX `idx_jobs_seq`").unwrap() <
    my_ai_diff.up_sql
    .find("MODIFY COLUMN `seq` BIGINT NOT NULL AUTO_INCREMENT")
    .unwrap(),
  )
  assert_true(
    my_ai_diff.down_sql.find("MODIFY COLUMN `seq` BIGINT NOT NULL;").unwrap() <
    my_ai_diff.down_sql.find("DROP INDEX `idx_jobs_seq`").unwrap(),
  )

  // (b) MySQL non-unique parent index replacement recreates child FK cleanly
  let p_my_fk : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(
        name="p",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="BIGINT",
            primary_key=true,
          ),
          @migrate.ColumnDef::ColumnDef(name="code", sql_type="VARCHAR(64)"),
        ],
        indexes=[
          @migrate.IndexDef::IndexDef(name="idx_p_code", columns=["code"]),
        ],
      ),
      @migrate.TableDef::TableDef(
        name="c",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="BIGINT",
            primary_key=true,
          ),
          @migrate.ColumnDef::ColumnDef(name="p_code", sql_type="VARCHAR(64)"),
        ],
        foreign_keys=[
          @migrate.ForeignKeyDef::ForeignKeyDef(
            name="fk_c_code",
            columns=["p_code"],
            ref_table="p",
            ref_columns=["code"],
          ),
        ],
      ),
    ],
  }
  let n_my_fk : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(
        name="p",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="BIGINT",
            primary_key=true,
          ),
          @migrate.ColumnDef::ColumnDef(name="code", sql_type="VARCHAR(64)"),
        ],
        indexes=[
          @migrate.IndexDef::IndexDef(name="idx_p_code_v2", columns=[
            "code", "id",
          ]),
        ],
      ),
      p_my_fk.tables[1],
    ],
  }
  let my_fk_diff = @migrate.diff_schemas(
    p_my_fk,
    n_my_fk,
    dialect=@dialect.DialectKind::MySql,
  )
  assert_true(
    my_fk_diff.up_sql.find("DROP FOREIGN KEY `fk_c_code`").unwrap() <
    my_fk_diff.up_sql.find("DROP INDEX `idx_p_code`").unwrap(),
  )
  assert_true(
    my_fk_diff.up_sql.find("CREATE INDEX `idx_p_code_v2`").unwrap() <
    my_fk_diff.up_sql.find("ADD CONSTRAINT `fk_c_code`").unwrap(),
  )

  // (c) PostgreSQL toggling auto_increment on existing column emits sequence + default DDL
  let p_pg_ai : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="seq_t", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
        ),
      ]),
    ],
  }
  let n_pg_ai : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="seq_t", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
          auto_increment=true,
        ),
      ]),
    ],
  }
  let pg_ai_diff = @migrate.diff_schemas(
    p_pg_ai,
    n_pg_ai,
    dialect=@dialect.DialectKind::Postgres,
  )
  assert_true(pg_ai_diff.has_changes)
  assert_true(
    pg_ai_diff.up_sql.contains(
      "CREATE SEQUENCE IF NOT EXISTS \"seq_t_id_seq\" OWNED BY \"seq_t\".\"id\";",
    ),
  )
  assert_true(
    pg_ai_diff.up_sql.contains(
      "SET DEFAULT nextval('\"seq_t_id_seq\"'::regclass);",
    ),
  )
  assert_true(
    pg_ai_diff.down_sql.find("DROP DEFAULT;").unwrap() <
    pg_ai_diff.down_sql
    .find("DROP SEQUENCE IF EXISTS \"seq_t_id_seq\";")
    .unwrap(),
  )
}
