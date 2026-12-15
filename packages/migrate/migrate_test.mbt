///|
test "pure MoonBit SHA-256 matches FIPS 180-4 NIST vectors" {
  assert_eq(
    @migrate.sha256_str_hex(""),
    "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
  )
  assert_eq(
    @migrate.sha256_str_hex("abc"),
    "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
  )
  assert_eq(
    @migrate.sha256_str_hex(
      "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
    ),
    "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1",
  )
}

///|
test "diff_schemas generates up.sql and down.sql for table creation and column add" {
  let prev = @migrate.SchemaSnapshot::empty()
  let next : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="users", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
          auto_increment=true,
        ),
        @migrate.ColumnDef::ColumnDef(
          name="email",
          sql_type="TEXT",
          unique=true,
        ),
      ]),
    ],
  }
  let d1 = @migrate.diff_schemas(
    prev,
    next,
    dialect=@dialect.DialectKind::Postgres,
  )
  assert_true(d1.has_changes)
  assert_true(d1.up_sql.contains("CREATE TABLE \"users\""))
  assert_true(d1.up_sql.contains("BIGSERIAL PRIMARY KEY"))
  assert_true(d1.down_sql.contains("DROP TABLE IF EXISTS \"users\""))

  let next2 : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(name="users", columns=[
        @migrate.ColumnDef::ColumnDef(
          name="id",
          sql_type="BIGINT",
          primary_key=true,
          auto_increment=true,
        ),
        @migrate.ColumnDef::ColumnDef(
          name="email",
          sql_type="TEXT",
          unique=true,
        ),
        @migrate.ColumnDef::ColumnDef(
          name="bio",
          sql_type="TEXT",
          nullable=true,
        ),
      ]),
    ],
  }
  let d2 = @migrate.diff_schemas(
    next,
    next2,
    dialect=@dialect.DialectKind::Sqlite,
  )
  assert_true(
    d2.up_sql.contains("ALTER TABLE \"users\" ADD COLUMN \"bio\" TEXT;"),
  )
  assert_true(
    d2.down_sql.contains("ALTER TABLE \"users\" DROP COLUMN \"bio\";"),
  )
}

///|
async test "apply_migrations, verify_migrations drift detection, and idempotent seeds" {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Postgres,
  )
  mock.set_query_handler((sql, _params, tables) => {
    if sql.contains("\"_ciallo_migrations\"") {
      tables.get("_ciallo_migrations").unwrap_or([])
    } else if sql.contains("\"_ciallo_seeds\"") {
      tables.get("_ciallo_seeds").unwrap_or([])
    } else {
      []
    }
  })
  mock.set_exec_handler((sql, params, tables) => {
    if sql.contains("INSERT INTO \"_ciallo_migrations\"") {
      let cur = tables.get("_ciallo_migrations").unwrap_or([]).copy()
      cur.push(
        @orm_schema.SqlRow::SqlRow(
          columns=["version", "name", "checksum_sha256", "applied_at_ms"],
          values=params,
        ),
      )
      tables["_ciallo_migrations"] = cur
    } else if sql.contains("INSERT INTO \"_ciallo_seeds\"") {
      let cur = tables.get("_ciallo_seeds").unwrap_or([]).copy()
      cur.push(
        @orm_schema.SqlRow::SqlRow(
          columns=["name", "checksum_sha256", "applied_at_ms"],
          values=params,
        ),
      )
      tables["_ciallo_seeds"] = cur
    }
    @driver.ExecResult::ExecResult(rows_affected=1L)
  })

  let m1 : @migrate.MigrationFile = {
    version: "202611270001",
    name: "create_users",
    up_sql: "CREATE TABLE users (id BIGSERIAL PRIMARY KEY);",
    down_sql: Some("DROP TABLE users;"),
  }
  let applied1 = @migrate.apply_migrations(mock, [m1])
  assert_eq(applied1.length(), 1)
  // Re-applying is idempotent
  let applied2 = @migrate.apply_migrations(mock, [m1])
  assert_eq(applied2.length(), 0)

  // Tampering with applied migration triggers ChecksumDrift
  let tampered : @migrate.MigrationFile = {
    ..m1,
    up_sql: "CREATE TABLE users (id BIGSERIAL PRIMARY KEY, hacked TEXT);",
  }
  let caught_drift = try {
    @migrate.verify_migrations(mock, [tampered])
    false
  } catch {
    @migrate.MigrateError::ChecksumDrift(version="202611270001", ..) => true
    other => abort("unexpected error: \{Repr(other)}")
  }
  assert_true(caught_drift)

  // Seeds are idempotent across repeated runs
  let seed : @migrate.SeedFile = {
    name: "001_admin_user",
    sql: "INSERT INTO users (id) VALUES (1);",
  }
  assert_eq(@migrate.run_seeds(mock, [seed]), ["001_admin_user"])
  assert_eq(@migrate.run_seeds(mock, [seed]), [])
}

///|
test "split_sql_statements handles PostgreSQL $tag$...$tag$ dollar quotes and ignores $1/$2 params" {
  let sql =
    #|CREATE FUNCTION audit_trigger() RETURNS trigger AS $fn_body$
    #|BEGIN
    #|  INSERT INTO audit_log(tbl, val) VALUES ($1, $2);
    #|  PERFORM $$nested; semicolon; inside$$;
    #|  RETURN NEW;
    #|END;
    #|$fn_body$ LANGUAGE plpgsql;
    #|CREATE TRIGGER tr_users AFTER INSERT ON users FOR EACH ROW EXECUTE FUNCTION audit_trigger();
    #|SELECT $1 + $2;
  let stmts = @migrate.split_sql_statements(sql)
  assert_eq(stmts.length(), 3)
  assert_true(stmts[0].contains("$fn_body$"))
  assert_true(stmts[0].contains("PERFORM $$nested; semicolon; inside$$;"))
  assert_true(stmts[0].has_suffix("LANGUAGE plpgsql;"))
  assert_true(stmts[1].has_prefix("CREATE TRIGGER tr_users"))
  assert_eq(stmts[2], "SELECT $1 + $2;")

  // Identifiers containing `$` (PostgreSQL §4.1.1) and emoji UTF-16 surrogate pairs MUST NOT break splitting
  let edge_sql = "SELECT col$a$b, '🚀;✨' FROM v$session$1; DROP TABLE tmp;"
  let edge_stmts = @migrate.split_sql_statements(edge_sql)
  assert_eq(edge_stmts.length(), 2)
  assert_eq(edge_stmts[0], "SELECT col$a$b, '🚀;✨' FROM v$session$1;")
  assert_eq(edge_stmts[1], "DROP TABLE tmp;")
}

///|
async test "apply_migrations and rollback_migrations acquire and always release PG advisory lock" {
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
      tables["_ciallo_migrations"] = []
    }
    @driver.ExecResult::ExecResult(rows_affected=1L)
  })
  let m1 : @migrate.MigrationFile = {
    version: "202612030001",
    name: "init_fn",
    up_sql: "CREATE FUNCTION noop() RETURNS void AS $body$ BEGIN PERFORM 1; END; $body$ LANGUAGE plpgsql;",
    down_sql: Some("DROP FUNCTION noop();"),
  }
  ignore(@migrate.apply_migrations(mock, [m1]))
  let lock_sql = "SELECT pg_advisory_lock($1::bigint)"
  let unlock_sql = "SELECT pg_advisory_unlock($1::bigint)"
  let recorded1 = mock.recorded_queries()
  assert_eq(recorded1[0].sql, lock_sql)
  assert_eq(recorded1[0].params, [
    @orm_schema.SqlValue::Int64(@migrate.pg_migration_lock_id),
  ])
  assert_eq(recorded1[recorded1.length() - 1].sql, unlock_sql)
  assert_eq(recorded1[recorded1.length() - 1].params, [
    @orm_schema.SqlValue::Int64(@migrate.pg_migration_lock_id),
  ])

  // Verify unlock STILL runs when ChecksumDrift fails during rollback_migrations
  mock.clear_recorded()
  let tampered : @migrate.MigrationFile = { ..m1, up_sql: "SELECT 999;", }
  let drifted = try {
    ignore(@migrate.rollback_migrations(mock, [tampered], steps=1))
    false
  } catch {
    @migrate.MigrateError::ChecksumDrift(..) => true
    _ => false
  }
  assert_true(drifted)
  let recorded2 = mock.recorded_queries()
  assert_eq(recorded2[0].sql, lock_sql)
  assert_eq(recorded2[recorded2.length() - 1].sql, unlock_sql)

  // Verify SQLite dialect does NOT emit pg_advisory_lock
  let sqlite_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::Sqlite,
  )
  sqlite_mock.set_query_handler((sql, _params, tables) => {
    if sql.contains("\"_ciallo_migrations\"") {
      tables.get("_ciallo_migrations").unwrap_or([])
    } else {
      []
    }
  })
  ignore(@migrate.apply_migrations(sqlite_mock, [m1]))
  for q in sqlite_mock.recorded_queries() {
    assert_false(q.sql.contains("pg_advisory_lock"))
  }
}

///|
async test "TASK-05: MySQL migrations use backticks, VARCHAR(191), InnoDB, GET_LOCK, MySQL split_sql_statements, and schema diff" {
  // 1. split_sql_statements_for(MySql) respects MySQL backticks, # comments, and \' escapes,
  // while default PG/SQLite split_sql_statements preserves PG #- operators and literal backslashes.
  let mysql_script =
    #|# MySQL hash comment; should not split
    #|CREATE TABLE `t;1` (`id` BIGINT PRIMARY KEY, `note` VARCHAR(64) DEFAULT 'it\'s;ok\\');
    #|INSERT INTO `t;1` (`id`, `note`) VALUES (1, 'a;b');
    #|# Trailing comment-only fragment should NOT emit an empty query
  let stmts = @migrate.split_sql_statements_for(
    @dialect.DialectKind::MySql,
    mysql_script,
  )
  assert_eq(stmts.length(), 2)
  assert_true(stmts[0].contains("CREATE TABLE `t;1`"))
  assert_true(stmts[1].contains("INSERT INTO `t;1`"))
  let pg_script =
    #|UPDATE t SET j = j #- '{k}';
    #|INSERT INTO paths VALUES ('C:\'); CREATE INDEX idx ON t (id);
  let pg_stmts = @migrate.split_sql_statements(pg_script)
  assert_eq(pg_stmts.length(), 3)

  // 2. MySQL apply_migrations + GET_LOCK / RELEASE_LOCK + backtick DDL
  let mysql_mock = @driver.MemoryMockDriver::MemoryMockDriver(
    dialect=@dialect.DialectKind::MySql,
  )
  mysql_mock.set_query_handler((sql, _params, tables) => {
    if sql.contains("GET_LOCK") {
      [
        @orm_schema.SqlRow::SqlRow(columns=["locked"], values=[
          @orm_schema.SqlValue::Int64(1L),
        ]),
      ]
    } else if sql.contains("`_ciallo_migrations`") {
      tables.get("_ciallo_migrations").unwrap_or([])
    } else {
      []
    }
  })
  mysql_mock.set_exec_handler((sql, params, tables) => {
    if sql.contains("INSERT INTO `_ciallo_migrations`") {
      let cur = tables.get("_ciallo_migrations").unwrap_or([]).copy()
      cur.push(
        @orm_schema.SqlRow::SqlRow(
          columns=["version", "name", "checksum_sha256", "applied_at_ms"],
          values=params,
        ),
      )
      tables["_ciallo_migrations"] = cur
    }
    @driver.ExecResult::ExecResult(rows_affected=1L)
  })
  let m : @migrate.MigrationFile = {
    version: "202612150001",
    name: "init_mysql",
    up_sql: "CREATE TABLE `users` (`id` BIGINT AUTO_INCREMENT PRIMARY KEY);",
    down_sql: Some("DROP TABLE `users`;"),
  }
  ignore(@migrate.apply_migrations(mysql_mock, [m]))
  let qs = mysql_mock.recorded_queries()
  assert_true(qs[0].sql.contains("GET_LOCK"))
  assert_true(qs[qs.length() - 1].sql.contains("RELEASE_LOCK"))
  assert_true(
    qs
    .iter()
    .any(q => {
      q.sql.contains("CREATE TABLE IF NOT EXISTS `_ciallo_migrations`") &&
      q.sql.contains("VARCHAR(191) PRIMARY KEY") &&
      q.sql.contains("ENGINE=InnoDB DEFAULT CHARSET=utf8mb4")
    }),
  )

  // 3. MySQL schema diff renders ENGINE=InnoDB, MODIFY COLUMN, DROP FOREIGN KEY, DROP INDEX ... ON ...
  let prev : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(
        name="orders",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="BIGINT",
            primary_key=true,
            auto_increment=true,
          ),
          @migrate.ColumnDef::ColumnDef(name="title", sql_type="VARCHAR(64)"),
        ],
        indexes=[@migrate.IndexDef::IndexDef(name="idx_old", columns=["title"])],
        foreign_keys=[
          @migrate.ForeignKeyDef::ForeignKeyDef(
            name="fk_old",
            columns=["id"],
            ref_table="users",
            ref_columns=["id"],
          ),
        ],
      ),
    ],
  }
  let next : @migrate.SchemaSnapshot = {
    tables: [
      @migrate.TableDef::TableDef(
        name="orders",
        columns=[
          @migrate.ColumnDef::ColumnDef(
            name="id",
            sql_type="BIGINT",
            primary_key=true,
            auto_increment=true,
          ),
          @migrate.ColumnDef::ColumnDef(
            name="title",
            sql_type="VARCHAR(255)",
            nullable=true,
          ),
        ],
        indexes=[
          @migrate.IndexDef::IndexDef(
            name="idx_new",
            columns=["title"],
            unique=true,
          ),
        ],
        foreign_keys=[],
      ),
    ],
  }
  let diff = @migrate.diff_schemas(
    prev,
    next,
    dialect=@dialect.DialectKind::MySql,
  )
  assert_true(
    diff.up_sql.contains(
      "ALTER TABLE `orders` MODIFY COLUMN `title` VARCHAR(255) NULL;",
    ),
  )
  assert_false(diff.up_sql.contains("MODIFY COLUMN `id` BIGINT PRIMARY KEY"))
  assert_true(
    diff.up_sql.contains("ALTER TABLE `orders` DROP FOREIGN KEY `fk_old`;"),
  )
  assert_true(diff.up_sql.contains("DROP INDEX `idx_old` ON `orders`;"))
  assert_true(
    diff.up_sql.contains("CREATE UNIQUE INDEX `idx_new` ON `orders` (`title`);"),
  )
}
