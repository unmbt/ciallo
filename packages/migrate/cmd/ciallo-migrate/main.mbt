///|
priv enum MigrateCliAction {
  PrintText(String)
  Status(url~ : String, dir_path~ : String)
  Apply(url~ : String, dir_path~ : String, dry_run~ : Bool)
  Down(url~ : String, dir_path~ : String, steps~ : Int32, dry_run~ : Bool)
  Verify(url~ : String, dir_path~ : String)
  Seed(url~ : String, dir_path~ : String, dry_run~ : Bool)
}

///|
priv struct SqliteTarget {
  path : String
  wal_mode : Bool
  foreign_keys : Bool
  busy_timeout_ms : Int32
  synchronous : String
}

///|
priv enum LiveDbTarget {
  Postgres(String)
  Mysql(String)
  Sqlite(SqliteTarget)
}

///|
priv enum LiveDriverHandle {
  Pg(@driver_pg.PgDriver)
  Mysql(@driver_mysql.MysqlDriver)
  Sqlite(@driver_sqlite.SqliteDriver)
}

///|
fn LiveDriverHandle::as_driver(self : LiveDriverHandle) -> &@driver.SqlDriver {
  match self {
    Pg(d) => (d : &@driver.SqlDriver)
    Mysql(d) => (d : &@driver.SqlDriver)
    Sqlite(d) => (d : &@driver.SqlDriver)
  }
}

///|
async fn LiveDriverHandle::close(self : LiveDriverHandle) -> Unit {
  match self {
    Pg(d) => d.close()
    Mysql(d) => d.close()
    Sqlite(d) => d.close()
  }
}

///|
fn normalize_file_sqlite_path(raw_path : String) -> String {
  if raw_path == ":memory:" {
    return ":memory:"
  }
  if raw_path.has_prefix("///") {
    let tail = raw_path[3:].to_owned()
    // Windows drive path like `file:///C:/app.db` -> `C:/app.db`
    if tail.length() >= 2 && tail.code_unit_at(1).to_int() == 58 {
      return tail
    }
    return "/\{tail}"
  }
  raw_path
}

///|
fn parse_sqlite_target(
  rest : String,
  scheme : String,
  normalize_file : Bool,
) -> Result[LiveDbTarget, String] {
  let (raw_path, raw_query) = match rest.find("?") {
    Some(q) => (rest[:q].to_owned(), rest[q + 1:].to_owned())
    None => (rest, "")
  }
  let path = if normalize_file {
    normalize_file_sqlite_path(raw_path)
  } else {
    raw_path
  }
  if path.is_empty() {
    return Err("invalid \{scheme} URL: missing database path")
  }
  let mut wal_mode = path != ":memory:"
  let mut foreign_keys = true
  let mut busy_timeout_ms : Int32 = 5000
  let mut synchronous = "NORMAL"
  if !raw_query.is_empty() {
    for seg in raw_query.split("&") {
      let s = seg.to_owned()
      if s.is_empty() {
        continue
      }
      match s.find("=") {
        Some(eq) => {
          let k = s[:eq].to_lower().to_owned()
          let v = s[eq + 1:].to_owned()
          if k == "busy_timeout" {
            let parsed = @string.parse_int(v) catch {
              _ => return Err("invalid busy_timeout value '\{v}' in SQLite URL")
            }
            if parsed < 0 {
              return Err("busy_timeout must be >= 0 in SQLite URL")
            }
            busy_timeout_ms = parsed
          } else if k == "wal" || k == "wal_mode" {
            let low = v.to_lower()
            if low == "true" || low == "1" {
              wal_mode = true
            } else if low == "false" || low == "0" {
              wal_mode = false
            } else {
              return Err("invalid wal value '\{v}' in SQLite URL")
            }
          } else if k == "foreign_keys" {
            let low = v.to_lower()
            if low == "true" || low == "1" || low == "on" {
              foreign_keys = true
            } else if low == "false" || low == "0" || low == "off" {
              foreign_keys = false
            } else {
              return Err("invalid foreign_keys value '\{v}' in SQLite URL")
            }
          } else if k == "synchronous" {
            let up = v.to_upper()
            if up == "OFF" || up == "NORMAL" || up == "FULL" || up == "EXTRA" {
              synchronous = up
            } else {
              return Err("invalid synchronous value '\{v}' in SQLite URL")
            }
          } else if k == "mode" {
            let low = v.to_lower()
            if low == "memory" {
              return Ok(
                LiveDbTarget::Sqlite({
                  path: ":memory:",
                  wal_mode: false,
                  foreign_keys,
                  busy_timeout_ms,
                  synchronous,
                }),
              )
            } else if low == "ro" || low == "rw" || low == "rwc" {
              ()
            } else {
              return Err("invalid mode value '\{v}' in SQLite URL")
            }
          } else if k == "cache" {
            ()
          } else {
            return Err("unknown SQLite URL query parameter '\{k}'")
          }
        }
        None => return Err("malformed SQLite URL query parameter '\{s}'")
      }
    }
  }
  Ok(
    LiveDbTarget::Sqlite({
      path,
      wal_mode,
      foreign_keys,
      busy_timeout_ms,
      synchronous,
    }),
  )
}

///|
fn parse_database_url(raw_url : String) -> Result[LiveDbTarget, String] {
  let trimmed = raw_url.trim().to_owned()
  if trimmed.is_empty() {
    return Err(
      "ciallo-migrate requires --url <postgres://...|mysql://...|sqlite://...> (or DATABASE_URL environment variable)",
    )
  }
  if trimmed.has_prefix("postgres://") || trimmed.has_prefix("postgresql://") {
    Ok(LiveDbTarget::Postgres(trimmed))
  } else if trimmed.has_prefix("mysql://") {
    Ok(LiveDbTarget::Mysql(trimmed))
  } else if trimmed == "sqlite::memory:" || trimmed == "file::memory:" {
    Ok(
      LiveDbTarget::Sqlite({
        path: ":memory:",
        wal_mode: false,
        foreign_keys: true,
        busy_timeout_ms: 5000,
        synchronous: "NORMAL",
      }),
    )
  } else if trimmed.has_prefix("sqlite://") {
    parse_sqlite_target(trimmed[9:].to_owned(), "sqlite://", false)
  } else if trimmed.has_prefix("sqlite3://") {
    parse_sqlite_target(trimmed[10:].to_owned(), "sqlite3://", false)
  } else if trimmed.has_prefix("file:") {
    parse_sqlite_target(trimmed[5:].to_owned(), "file:", true)
  } else {
    Err(
      "unsupported database URL scheme: '\{trimmed}'. Expected postgres://, postgresql://, mysql://, sqlite://, sqlite3://, sqlite::memory:, or file:",
    )
  }
}

///|
async fn[T] cli_fail(msg : String) -> T {
  @stdio.stderr.write(@utf8.encode("error: \{msg}\n")) catch {
    _ => println("error: \{msg}")
  }
  @env.exit(1)
}

///|
async fn open_live_driver(
  raw_url : String,
  read_only_hint~ : Bool = false,
) -> LiveDriverHandle {
  let target = match parse_database_url(raw_url) {
    Ok(t) => t
    Err(msg) => cli_fail(msg)
  }
  match target {
    Postgres(url) => LiveDriverHandle::Pg(@driver_pg.PgDriver::from_url(url))
    Mysql(url) =>
      LiveDriverHandle::Mysql(@driver_mysql.MysqlDriver::from_url(url))
    Sqlite(cfg) =>
      if cfg.path == ":memory:" {
        LiveDriverHandle::Sqlite(@driver_sqlite.SqliteDriver::open_memory())
      } else {
        LiveDriverHandle::Sqlite(
          @driver_sqlite.SqliteDriver::open(
            @driver_sqlite.SqliteConfig::SqliteConfig(
              path=cfg.path,
              wal_mode=if read_only_hint { false } else { cfg.wal_mode },
              synchronous=cfg.synchronous,
              foreign_keys=cfg.foreign_keys,
              busy_timeout_ms=cfg.busy_timeout_ms,
            ),
          ),
        )
      }
  }
}

///|
fn is_missing_table_error(err : Error) -> Bool {
  let msg = "\{Repr(err)}".to_lower()
  msg.contains("no such table") ||
  msg.contains("does not exist") ||
  msg.contains("doesn't exist") ||
  msg.contains("42p01") ||
  msg.contains("42s02") ||
  msg.contains("mysql_1146")
}

///|
fn select_applied_migrations_readonly_sql(is_mysql : Bool) -> String {
  if is_mysql {
    "SELECT `version`, `name`, `checksum_sha256`, `applied_at_ms` FROM `_ciallo_migrations` ORDER BY `version` ASC"
  } else {
    "SELECT \"version\", \"name\", \"checksum_sha256\", \"applied_at_ms\" FROM \"_ciallo_migrations\" ORDER BY \"version\" ASC"
  }
}

///|
fn select_applied_seeds_readonly_sql(is_mysql : Bool) -> String {
  if is_mysql {
    "SELECT `name` FROM `_ciallo_seeds`"
  } else {
    "SELECT \"name\" FROM \"_ciallo_seeds\""
  }
}

///|
async fn fetch_applied_migrations_readonly(
  url : String,
) -> Array[@migrate.MigrationRecord] {
  let is_mysql = match parse_database_url(url) {
    Ok(LiveDbTarget::Sqlite(cfg)) if cfg.path != ":memory:" &&
      !@fs.exists(cfg.path) => return []
    Ok(LiveDbTarget::Mysql(_)) => true
    _ => false
  }
  let handle = open_live_driver(url, read_only_hint=true)
  defer @async.protect_from_cancel(() => handle.close())
  let rows = handle
    .as_driver()
    .query_rows(select_applied_migrations_readonly_sql(is_mysql), []) catch {
      err => if is_missing_table_error(err) { return [] } else { raise err }
    }
  let out : Array[@migrate.MigrationRecord] = []
  for r in rows {
    out.push({
      version: r.decode_at(0),
      name: r.decode_at(1),
      checksum_sha256: r.decode_at(2),
      applied_at_ms: r.decode_at(3),
    })
  }
  out
}

///|
async fn fetch_applied_seeds_readonly(url : String) -> Map[String, Bool] {
  let is_mysql = match parse_database_url(url) {
    Ok(LiveDbTarget::Sqlite(cfg)) if cfg.path != ":memory:" &&
      !@fs.exists(cfg.path) => return Map([])
    Ok(LiveDbTarget::Mysql(_)) => true
    _ => false
  }
  let handle = open_live_driver(url, read_only_hint=true)
  defer @async.protect_from_cancel(() => handle.close())
  let rows = handle
    .as_driver()
    .query_rows(select_applied_seeds_readonly_sql(is_mysql), []) catch {
      err =>
        if is_missing_table_error(err) {
          return Map([])
        } else {
          raise err
        }
    }
  let seen : Map[String, Bool] = Map([])
  for r in rows {
    let name : String = r.decode_at(0)
    seen[name] = true
  }
  seen
}

///|
fn verify_applied_checksums_local(
  applied : Array[@migrate.MigrationRecord],
  migrations : Array[@migrate.MigrationFile],
) -> Unit raise @migrate.MigrateError {
  let by_ver : Map[String, @migrate.MigrationRecord] = Map([])
  for rec in applied {
    by_ver[rec.version] = rec
  }
  for m in migrations {
    match by_ver.get(m.version) {
      Some(rec) => {
        let actual = m.checksum()
        if rec.checksum_sha256 != actual {
          raise @migrate.MigrateError::ChecksumDrift(
            version=m.version,
            expected=rec.checksum_sha256,
            actual~,
          )
        }
      }
      None => ()
    }
  }
}

///|
async fn load_migrations_from_dir(
  dir : String,
) -> Array[@migrate.MigrationFile] {
  let entries = @fs.readdir(dir, sort=true)
  let out : Array[@migrate.MigrationFile] = []
  for name in entries {
    if name.has_suffix(".up.sql") {
      let stem = name[:name.length() - 7].to_owned()
      let (version, mig_name) = match stem.find("_") {
        Some(idx) => (stem[:idx].to_owned(), stem[idx + 1:].to_owned())
        None => (stem, stem)
      }
      let up_sql = @fs.read_text("\{dir}/\{name}")
      let down_path = "\{dir}/\{stem}.down.sql"
      let down_sql : String? = Some(@fs.read_text(down_path)) catch {
        _ => None
      }
      out.push({ version, name: mig_name, up_sql, down_sql, })
    }
  }
  out
}

///|
async fn load_seeds_from_dir(dir : String) -> Array[@migrate.SeedFile] {
  let entries = @fs.readdir(dir, sort=true)
  let out : Array[@migrate.SeedFile] = []
  for name in entries {
    if name.has_suffix(".sql") {
      let stem = name[:name.length() - 4].to_owned()
      let sql = @fs.read_text("\{dir}/\{name}")
      out.push({ name: stem, sql, })
    }
  }
  out
}

///|
fn slice_from(args : Array[String], start : Int32) -> Array[String] {
  let out : Array[String] = []
  for i = start; i < args.length(); i = i + 1 {
    out.push(args[i])
  }
  out
}

///|
fn build_migrate_cli() -> @cac.CAC {
  let cli = @cac.new(name="ciallo-migrate")
  cli
  .command(
    "status",
    description="Show applied/pending/drift migration status against a live database",
  )
  .option(
    "--url <dbUrl>",
    "Database URL (postgres://..., mysql://..., or sqlite://...; defaults to DATABASE_URL)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--dir <migrationsDir>",
    "Migrations directory",
    default=Json::string("migrations"),
    option_type=@cac.OptionType::String,
  )
  .example("ciallo-migrate status --url sqlite://./app.db --dir ./migrations")
  |> ignore

  cli
  .command(
    "apply",
    description="Apply pending SQL migrations transactionally against a live database",
  )
  .option(
    "--url <dbUrl>",
    "Database URL (postgres://..., mysql://..., or sqlite://...; defaults to DATABASE_URL)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--dir <migrationsDir>",
    "Migrations directory",
    default=Json::string("migrations"),
    option_type=@cac.OptionType::String,
  )
  .option("--dry-run", "Preview pending SQL without modifying the database")
  .example(
    "ciallo-migrate apply --url postgres://user:pass@localhost/app --dir ./migrations",
  )
  |> ignore

  cli
  .command(
    "down",
    description="Roll back the most recently applied migrations against a live database",
  )
  .option(
    "--url <dbUrl>",
    "Database URL (postgres://..., mysql://..., or sqlite://...; defaults to DATABASE_URL)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--dir <migrationsDir>",
    "Migrations directory",
    default=Json::string("migrations"),
    option_type=@cac.OptionType::String,
  )
  .option(
    "--steps <n>",
    "Number of migrations to roll back",
    default=Json::string("1"),
    option_type=@cac.OptionType::String,
  )
  .option("--dry-run", "Preview down SQL without modifying the database")
  .example(
    "ciallo-migrate down --url sqlite://./app.db --dir ./migrations --steps 1",
  )
  |> ignore

  cli
  .command(
    "verify",
    description="Verify SHA-256 checksums of applied migrations against a live database",
  )
  .option(
    "--url <dbUrl>",
    "Database URL (postgres://..., mysql://..., or sqlite://...; defaults to DATABASE_URL)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--dir <migrationsDir>",
    "Migrations directory",
    default=Json::string("migrations"),
    option_type=@cac.OptionType::String,
  )
  .example("ciallo-migrate verify --url sqlite://./app.db --dir ./migrations")
  |> ignore

  cli
  .command(
    "seed",
    description="Execute idempotent SQL seed files against a live database",
  )
  .option(
    "--url <dbUrl>",
    "Database URL (postgres://..., mysql://..., or sqlite://...; defaults to DATABASE_URL)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--dir <seedsDir>",
    "Seeds directory",
    default=Json::string("seeds"),
    option_type=@cac.OptionType::String,
  )
  .option(
    "--dry-run", "Preview SQL seed scripts without modifying the database",
  )
  .example("ciallo-migrate seed --url sqlite://./app.db --dir ./seeds")
  |> ignore

  cli.help() |> ignore
  cli.version("0.5.0") |> ignore
  cli
}

///|
fn parse_migrate_cli(
  argv : Array[String],
  env_url~ : String = "",
) -> Result[MigrateCliAction, String] {
  let cli = build_migrate_cli()
  if argv.is_empty() {
    return Ok(MigrateCliAction::PrintText(cli.render_help()))
  }
  let res = cli.parse(argv~, run=false) catch {
    err => return Err("ciallo-migrate argument error: \{err}")
  }
  match res {
    @cac.ParseOutcome::Help(text) | @cac.ParseOutcome::Version(text) =>
      Ok(MigrateCliAction::PrintText(text))
    @cac.ParseOutcome::Matched(ctx) => {
      let cmd = ctx.command_name
      if cmd.is_empty() {
        return Err(
          "ciallo-migrate: missing subcommand (status | apply | down | verify | seed)",
        )
      }
      let raw_url = match ctx.string("url") {
        Some(u) if !u.trim().is_empty() => u
        _ => env_url
      }
      match parse_database_url(raw_url) {
        Err(msg) => return Err(msg)
        Ok(_) => ()
      }
      let default_dir = if cmd == "seed" { "seeds" } else { "migrations" }
      let dir_path = ctx.string("dir").unwrap_or(default_dir)
      match cmd {
        "status" => Ok(MigrateCliAction::Status(url=raw_url, dir_path~))
        "apply" =>
          Ok(
            MigrateCliAction::Apply(
              url=raw_url,
              dir_path~,
              dry_run=ctx.bool("dryRun") || ctx.bool("dry-run"),
            ),
          )
        "down" => {
          let raw_steps = ctx.string("steps").unwrap_or("1")
          let steps = @string.parse_int(raw_steps) catch {
            _ =>
              return Err(
                "ciallo-migrate down: invalid --steps value '\{raw_steps}'",
              )
          }
          if steps < 1 {
            return Err("ciallo-migrate down: --steps must be >= 1")
          }
          Ok(
            MigrateCliAction::Down(
              url=raw_url,
              dir_path~,
              steps~,
              dry_run=ctx.bool("dryRun") || ctx.bool("dry-run"),
            ),
          )
        }
        "verify" => Ok(MigrateCliAction::Verify(url=raw_url, dir_path~))
        "seed" =>
          Ok(
            MigrateCliAction::Seed(
              url=raw_url,
              dir_path~,
              dry_run=ctx.bool("dryRun") || ctx.bool("dry-run"),
            ),
          )
        other => Err("unknown ciallo-migrate subcommand: \{other}")
      }
    }
  }
}

///|
async fn execute_action(action : MigrateCliAction) -> Array[String] {
  let lines : Array[String] = []
  match action {
    PrintText(text) => lines.push(text)
    Status(url~, dir_path~) => {
      let handle = open_live_driver(url)
      defer @async.protect_from_cancel(() => handle.close())
      let migrations = load_migrations_from_dir(dir_path)
      let entries = @migrate.migration_status(handle.as_driver(), migrations)
      for e in entries {
        let st = if e.applied {
          if e.checksum_matches {
            "APPLIED"
          } else {
            "DRIFT"
          }
        } else {
          "PENDING"
        }
        lines.push("[\{st}] \{e.version}_\{e.name}")
      }
    }
    Apply(url~, dir_path~, dry_run~) => {
      let migrations = load_migrations_from_dir(dir_path)
      if dry_run {
        // Strictly read-only: never creates files or DDL tables, and fails on checksum drift like real apply
        let applied = fetch_applied_migrations_readonly(url)
        verify_applied_checksums_local(applied, migrations)
        let applied_set : Map[String, Bool] = Map([])
        for rec in applied {
          applied_set[rec.version] = true
        }
        let mut pending_count : Int32 = 0
        for m in migrations {
          if !applied_set.contains(m.version) {
            pending_count = pending_count + 1
            lines.push("-- [DRY-RUN APPLY] \{m.version}_\{m.name}\n\{m.up_sql}")
          }
        }
        lines.push(
          "ciallo-migrate apply --dry-run: \{pending_count} pending migration(s)",
        )
      } else {
        let handle = open_live_driver(url)
        defer @async.protect_from_cancel(() => handle.close())
        let applied = @migrate.apply_migrations(handle.as_driver(), migrations)
        lines.push(
          "ciallo-migrate apply: applied \{applied.length()} migration(s)",
        )
      }
    }
    Down(url~, dir_path~, steps~, dry_run~) => {
      let migrations = load_migrations_from_dir(dir_path)
      if dry_run {
        // Strictly read-only: walk DB-applied versions in reverse and fail on checksum drift or missing down_sql
        let applied = fetch_applied_migrations_readonly(url)
        verify_applied_checksums_local(applied, migrations)
        let by_ver : Map[String, @migrate.MigrationFile] = Map([])
        for m in migrations {
          by_ver[m.version] = m
        }
        let mut count : Int32 = 0
        let mut pos = applied.length() - 1
        while pos >= 0 && count < steps {
          let rec = applied[pos]
          match by_ver.get(rec.version) {
            Some(m) =>
              match m.down_sql {
                Some(sql) =>
                  lines.push("-- [DRY-RUN DOWN] \{m.version}_\{m.name}\n\{sql}")
                None =>
                  raise @migrate.MigrateError::RollbackFailed(
                    version=rec.version,
                    message="missing down_sql for migration '\{rec.version}'",
                  )
              }
            None =>
              raise @migrate.MigrateError::RollbackFailed(
                version=rec.version,
                message="migration file for applied version '\{rec.version}' not found",
              )
          }
          count = count + 1
          pos = pos - 1
        }
        lines.push(
          "ciallo-migrate down --dry-run: would roll back \{count} migration(s)",
        )
      } else {
        let handle = open_live_driver(url)
        defer @async.protect_from_cancel(() => handle.close())
        let reverted = @migrate.rollback_migrations(
          handle.as_driver(),
          migrations,
          steps~,
        )
        lines.push(
          "ciallo-migrate down: rolled back \{reverted.length()} migration(s)",
        )
      }
    }
    Verify(url~, dir_path~) => {
      let handle = open_live_driver(url)
      defer @async.protect_from_cancel(() => handle.close())
      let migrations = load_migrations_from_dir(dir_path)
      @migrate.verify_migrations(handle.as_driver(), migrations)
      lines.push(
        "ciallo-migrate verify: OK (\{migrations.length()} migration(s))",
      )
    }
    Seed(url~, dir_path~, dry_run~) => {
      let seeds = load_seeds_from_dir(dir_path)
      if dry_run {
        // Strictly read-only: exclude seeds already recorded in `_ciallo_seeds`
        let applied_seeds = fetch_applied_seeds_readonly(url)
        let mut pending : Int32 = 0
        for s in seeds {
          if !applied_seeds.contains(s.name) {
            pending = pending + 1
            lines.push("-- [DRY-RUN SEED] \{s.name}\n\{s.sql}")
          }
        }
        lines.push("ciallo-migrate seed --dry-run: \{pending} pending seed(s)")
      } else {
        let handle = open_live_driver(url)
        defer @async.protect_from_cancel(() => handle.close())
        let ran = @migrate.run_seeds(handle.as_driver(), seeds)
        lines.push("ciallo-migrate seed: executed \{ran.length()} seed(s)")
      }
    }
  }
  lines
}

///|
async fn main {
  @async.pause()
  let raw_args = @env.args()
  let user_argv = if raw_args.length() > 1 {
    slice_from(raw_args, 1)
  } else {
    []
  }
  let env_url = @env.get_env_vars().get("DATABASE_URL").unwrap_or("")
  let action = match parse_migrate_cli(user_argv, env_url~) {
    Ok(a) => a
    Err(msg) => cli_fail(msg)
  }
  let output = execute_action(action) catch {
    err => cli_fail("ciallo-migrate error: \{Repr(err)}")
  }
  for line in output {
    println(line)
  }
}
