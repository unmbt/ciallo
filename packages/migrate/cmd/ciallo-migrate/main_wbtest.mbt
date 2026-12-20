///|
test "parse_database_url validates supported schemes" {
  match parse_database_url("postgres://u:p@localhost:5432/app") {
    Ok(LiveDbTarget::Postgres(u)) =>
      assert_eq(u, "postgres://u:p@localhost:5432/app")
    _ => fail("expected Postgres")
  }
  match
    parse_database_url("postgresql://localhost/app?statement_cache_size=0") {
    Ok(LiveDbTarget::Postgres(u)) =>
      assert_eq(u, "postgresql://localhost/app?statement_cache_size=0")
    _ => fail("expected Postgres")
  }
  match parse_database_url("sqlite://./local.db?busy_timeout=2500&wal=false") {
    Ok(LiveDbTarget::Sqlite(cfg)) => {
      assert_eq(cfg.path, "./local.db")
      assert_eq(cfg.busy_timeout_ms, 2500)
      assert_false(cfg.wal_mode)
    }
    _ => fail("expected Sqlite")
  }
  match parse_database_url("sqlite://:memory:") {
    Ok(LiveDbTarget::Sqlite(cfg)) => assert_eq(cfg.path, ":memory:")
    _ => fail("expected Sqlite")
  }
  match parse_database_url("sqlite::memory:") {
    Ok(LiveDbTarget::Sqlite(cfg)) => assert_eq(cfg.path, ":memory:")
    _ => fail("expected Sqlite :memory:")
  }
  match parse_database_url("file:///C:/data/app.db") {
    Ok(LiveDbTarget::Sqlite(cfg)) => assert_eq(cfg.path, "C:/data/app.db")
    _ => fail("expected Windows file:/// normalized path")
  }
  assert_true(parse_database_url("sqlite://./local.db?bogus=1") is Err(_))
  assert_true(parse_database_url("") is Err(_))
  assert_true(parse_database_url("mysql://localhost/db") is Err(_))
}

///|
test "ciallo-migrate CLI --version reports 0.5.0" {
  match parse_migrate_cli(["--version"]) {
    Ok(MigrateCliAction::PrintText(txt)) => assert_true(txt.contains("0.5.0"))
    _ => fail("expected version for --version")
  }
}

///|
test "parse_migrate_cli requires --url or DATABASE_URL and parses flags" {
  assert_true(parse_migrate_cli(["apply", "--dir", "migs"]) is Err(_))
  match
    parse_migrate_cli(
      ["apply", "--dir", "migs", "--dry-run"],
      env_url="sqlite://./test.db",
    ) {
    Ok(Apply(url~, dir_path~, dry_run~)) => {
      assert_eq(url, "sqlite://./test.db")
      assert_eq(dir_path, "migs")
      assert_true(dry_run)
    }
    _ => fail("expected Apply")
  }
  match
    parse_migrate_cli([
      "down", "--url", "sqlite://./test.db", "--dir", "migs", "--steps", "2",
    ]) {
    Ok(Down(url~, dir_path~, steps~, dry_run~)) => {
      assert_eq(url, "sqlite://./test.db")
      assert_eq(dir_path, "migs")
      assert_eq(steps, 2)
      assert_false(dry_run)
    }
    _ => fail("expected Down")
  }
}

///|
async test "ciallo-migrate executes real SQLite DDL, seed, verify, and rollback end-to-end" {
  let base = "_build/_ciallo_migrate_cli_test_tmp"
  let mig_dir = "\{base}/migrations"
  let seed_dir = "\{base}/seeds"
  let db_path = "\{base}/live.sqlite"
  let db_url = "sqlite://\{db_path}"
  @fs.remove(base, recursive=true) catch {
    _ => ()
  }
  @fs.mkdir(base, permission=0o755, recursive=true)
  @fs.mkdir(mig_dir, permission=0o755, recursive=true)
  @fs.mkdir(seed_dir, permission=0o755, recursive=true)
  defer @async.protect_from_cancel(() => {
    @fs.remove(base, recursive=true) catch {
      _ => ()
    }
  })
  @fs.write_text(
    "\{mig_dir}/0001_create_items.up.sql",
    "CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL);",
  )
  @fs.write_text("\{mig_dir}/0001_create_items.down.sql", "DROP TABLE items;")
  @fs.write_text(
    "\{seed_dir}/001_seed_items.sql",
    "INSERT INTO items (id, name) VALUES (1, 'alpha');",
  )

  // Dry-run apply does not create the SQLite file or mutate DB
  let dry_out = execute_action(
    MigrateCliAction::Apply(url=db_url, dir_path=mig_dir, dry_run=true),
  )
  assert_true(dry_out.iter().any(fn(s) { s.contains("1 pending migration") }))
  assert_false(@fs.exists(db_path))

  // Real apply creates real table in SQLite
  let apply_out = execute_action(
    MigrateCliAction::Apply(url=db_url, dir_path=mig_dir, dry_run=false),
  )
  assert_eq(apply_out[0], "ciallo-migrate apply: applied 1 migration(s)")

  // Real status shows APPLIED
  let status_out = execute_action(
    MigrateCliAction::Status(url=db_url, dir_path=mig_dir),
  )
  assert_eq(status_out, ["[APPLIED] 0001_create_items"])

  // Real verify passes
  let verify_out = execute_action(
    MigrateCliAction::Verify(url=db_url, dir_path=mig_dir),
  )
  assert_eq(verify_out[0], "ciallo-migrate verify: OK (1 migration(s))")

  // Real seed inserts real row into items table
  let seed_out = execute_action(
    MigrateCliAction::Seed(url=db_url, dir_path=seed_dir, dry_run=false),
  )
  assert_eq(seed_out[0], "ciallo-migrate seed: executed 1 seed(s)")

  // Subsequent seed --dry-run excludes already-applied seeds
  let seed_dry = execute_action(
    MigrateCliAction::Seed(url=db_url, dir_path=seed_dir, dry_run=true),
  )
  assert_eq(seed_dry[0], "ciallo-migrate seed --dry-run: 0 pending seed(s)")

  // Confirm row actually exists in SQLite database file!
  let check_drv = @driver_sqlite.SqliteDriver::open(
    @driver_sqlite.SqliteConfig::SqliteConfig(path=db_path),
  )
  let check_sql : &@driver.SqlDriver = check_drv
  let rows = check_sql.query_rows("SELECT id, name FROM items", [])
  check_drv.close()
  assert_eq(rows.length(), 1)
  let name : String = rows[0].decode_at(1)
  assert_eq(name, "alpha")

  // Real rollback drops table
  let down_out = execute_action(
    MigrateCliAction::Down(url=db_url, dir_path=mig_dir, steps=1, dry_run=false),
  )
  assert_eq(down_out[0], "ciallo-migrate down: rolled back 1 migration(s)")

  let status_after = execute_action(
    MigrateCliAction::Status(url=db_url, dir_path=mig_dir),
  )
  assert_eq(status_after, ["[PENDING] 0001_create_items"])
}
