///|
fn out_parent_dir(path : String) -> String? {
  let sb = StringBuilder(capacity=path.length())
  for ch in path {
    if ch == '\\' {
      sb.write_char('/')
    } else {
      sb.write_char(ch)
    }
  }
  let mut norm = sb.to_string()
  while norm.length() > 1 && norm.has_suffix("/") {
    norm = norm[:norm.length() - 1].to_owned()
  }
  match norm.rev_find("/") {
    Some(idx) if idx > 0 => {
      let parent = norm[:idx].to_owned()
      if parent.length() == 2 && parent.code_unit_at(1) == ':' {
        None
      } else {
        Some(parent)
      }
    }
    _ => None
  }
}

///|
async fn write_or_check_result(
  out_path : String,
  generated : String,
  check_only : Bool,
) -> Result[Unit, String] {
  if check_only {
    let existing = @fs.read_text(out_path) catch {
      _ => return Err("ciallo-gen --check failed: missing file '\{out_path}'")
    }
    if existing != generated {
      return Err("ciallo-gen --check failed: drift detected in '\{out_path}'")
    }
    println("ciallo-gen: up-to-date \{out_path}")
    Ok(())
  } else {
    match out_parent_dir(out_path) {
      Some(parent) =>
        @fs.mkdir(parent, permission=0o755, recursive=true, allow_existing=true) catch {
          err =>
            return Err(
              "ciallo-gen failed to create parent directory '\{parent}': \{err}",
            )
        }
      None => ()
    }
    @fs.write_text(out_path, generated) catch {
      err => return Err("ciallo-gen failed to write '\{out_path}': \{err}")
    }
    Ok(())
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
async fn write_or_check(
  out_path : String,
  generated : String,
  check_only : Bool,
) -> Unit {
  match write_or_check_result(out_path, generated, check_only) {
    Ok(_) => ()
    Err(msg) => cli_fail(msg)
  }
}

///|
async fn run_migrate_embed(
  dir_path : String,
  out_path : String,
  fn_name : String,
  migrate_alias : String,
  check_only : Bool,
) -> Result[Unit, String] {
  let raw_entries = read_sql_input_files(dir_path) catch {
    err =>
      return Err(
        "ciallo-gen migrate embed failed to read '\{dir_path}': \{err}",
      )
  }
  let migrations = @ciallo_gen.collect_migration_files(raw_entries) catch {
    err => return Err("ciallo-gen migrate embed error: \{Repr(err)}")
  }
  let generated = @ciallo_gen.generate_migrations_embed_source(
    migrations,
    fn_name~,
    migrate_alias~,
  ) catch {
    err => return Err("ciallo-gen migrate embed error: \{Repr(err)}")
  }
  write_or_check_result(out_path, generated, check_only)
}

///|
fn parse_dialect_arg(raw : String) -> Result[@dialect.DialectKind, String] {
  match raw.trim().to_lower() {
    "pg" | "postgres" | "postgresql" => Ok(@dialect.DialectKind::Postgres)
    "sqlite" | "d1" => Ok(@dialect.DialectKind::Sqlite)
    "mysql" => Ok(@dialect.DialectKind::MySql)
    other =>
      Err(
        "ciallo-gen migrate diff: unknown --dialect '\{other}' (expected pg, postgres, postgresql, sqlite, d1, or mysql)",
      )
  }
}

///|
/// Reads all `.sql` files in a migration directory in sorted filename order.
async fn read_sql_input_files(dir : String) -> Array[(String, String)] {
  let entries = @fs.readdir(dir, sort=true)
  let out : Array[(String, String)] = []
  for name in entries {
    if name.has_suffix(".sql") {
      let content = @fs.read_text("\{dir}/\{name}")
      out.push((name, content))
    }
  }
  out
}

///|
/// Loads `<version>_<name>.up.sql` (and optional matching `.down.sql`) files from `dir`
/// in sorted order, preserving raw bytes to match `ciallo-migrate` checksums.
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
/// Offline checksum verification against a checked-in ledger JSON (never executes SQL against a database).
async fn verify_offline_ledger(dir_path : String, state_path : String) -> Int32 {
  let migrations = load_migrations_from_dir(dir_path)
  let by_version : Map[String, @migrate.MigrationFile] = Map([])
  for m in migrations {
    by_version[m.version] = m
  }
  let raw_ledger = @fs.read_text(state_path) catch {
    _ =>
      cli_fail(
        "ciallo-gen migrate verify-offline failed: cannot read ledger '\{state_path}'",
      )
  }
  let parsed = @json.parse(raw_ledger) catch {
    err =>
      cli_fail(
        "ciallo-gen migrate verify-offline failed: invalid JSON in '\{state_path}': \{err}",
      )
  }
  match parsed {
    Object(root) =>
      match root.get("migrations") {
        Some(Array(items)) =>
          for item in items {
            match item {
              Object(m) => {
                let ver = match m.get("version") {
                  Some(String(s)) => s
                  _ => ""
                }
                let expected = match m.get("checksum_sha256") {
                  Some(String(s)) => s
                  _ => ""
                }
                match by_version.get(ver) {
                  Some(file) => {
                    let actual = file.checksum()
                    if actual != expected {
                      cli_fail(
                        "ciallo-gen migrate verify-offline failed: ChecksumDrift(version=\"\{ver}\", expected=\"\{expected}\", actual=\"\{actual}\")",
                      )
                    }
                  }
                  None =>
                    cli_fail(
                      "ciallo-gen migrate verify-offline failed: recorded migration version '\{ver}' missing from '\{dir_path}'",
                    )
                }
              }
              _ => ()
            }
          }
        _ => ()
      }
    _ =>
      cli_fail(
        "ciallo-gen migrate verify-offline failed: expected JSON object in '\{state_path}'",
      )
  }
  migrations.length()
}

///|
fn is_ignored_mbt_input(name : String) -> Bool {
  name.has_suffix("_test.mbt") ||
  name.has_suffix("_wbtest.mbt") ||
  name.has_suffix(".gen.mbt") ||
  name.has_suffix(".schema.gen.mbt") ||
  name.has_suffix(".orm_gen.mbt") ||
  name.has_suffix(".wire_gen.mbt")
}

///|
/// Reads either a single `.mbt` file or all non-test, non-generated `.mbt` files in a package directory.
async fn read_mbt_input_files(path : String) -> Array[(String, String)] {
  if path.has_suffix(".mbt") {
    return [(path, @fs.read_text(path))]
  }
  let entries = @fs.readdir(path, sort=true)
  let files : Array[(String, String)] = []
  for name in entries {
    if name.has_suffix(".mbt") && !is_ignored_mbt_input(name) {
      let full = "\{path}/\{name}"
      let content = @fs.read_text(full)
      files.push((name, content))
    }
  }
  files
}

///|
priv enum GenCliAction {
  PrintText(String)
  ProbeIo(dir~ : String)
  Schema(input_path~ : String, out_path~ : String, check_only~ : Bool)
  Eden(
    from_path~ : String,
    target~ : String,
    out_path~ : String,
    with_runtime~ : Bool,
    check_only~ : Bool,
  )
  OrmIntrospect(from_path~ : String, out_path~ : String, check_only~ : Bool)
  Orm(input_path~ : String, out_path~ : String, check_only~ : Bool)
  Wire(pkg_dir~ : String, out_path~ : String, check_only~ : Bool)
  MigrateDiff(
    prev_path~ : String,
    schema_path~ : String,
    dialect_str~ : String,
    out_path~ : String,
    down_path~ : String,
    snapshot_out~ : String,
    check_only~ : Bool,
  )
  MigrateEmbed(
    dir_path~ : String,
    out_path~ : String,
    fn_name~ : String,
    migrate_alias~ : String,
    check_only~ : Bool,
  )
  MigrateVerifyOffline(dir_path~ : String, state_path~ : String)
}

///|
fn build_gen_root_cli() -> @cac.CAC {
  let cli = @cac.new(name="ciallo-gen")
  cli.option(
    "--probe-io <dir>",
    "Run toolchain filesystem I/O probe against directory",
    option_type=@cac.OptionType::String,
  )
  |> ignore

  cli
  .command("schema <input>", description="Generate #ciallo.schema bindings")
  .option(
    "-o, --out <output>",
    "Output generated .schema.gen.mbt file path",
    option_type=@cac.OptionType::String,
  )
  .option("--check", "Verify generated file matches disk without writing")
  .example("ciallo-gen schema dto.mbt -o dto.schema.gen.mbt --check")
  |> ignore

  cli
  .command(
    "eden",
    description="Generate typed TypeScript or MoonBit Eden client from OpenAPI JSON",
  )
  .option(
    "--from <openapi>",
    "Input OpenAPI 3.1 JSON file path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--target <target>",
    "Target language: ts | mbt (default: ts)",
    default=Json::string("ts"),
    option_type=@cac.OptionType::String,
  )
  .option(
    "-o, --out <output>",
    "Output generated SDK file path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--with-runtime", "Emit CSRF, RFC 9457 guards, request hooks, and createSsrFetch runtime helpers (--target ts only)",
  )
  .option("--check", "Verify generated file matches disk without writing")
  .example("ciallo-gen eden --from openapi.json --target ts -o api.client.ts")
  .example(
    "ciallo-gen eden --from openapi.json --target ts --with-runtime -o api.client.ts",
  )
  |> ignore

  cli
  .command(
    "orm <input>",
    description="Generate #orm.* bindings (or run `orm introspect`)",
  )
  .option(
    "-o, --out <output>",
    "Output generated .orm_gen.mbt file path",
    option_type=@cac.OptionType::String,
  )
  .option("--check", "Verify generated file matches disk without writing")
  .example("ciallo-gen orm models.mbt -o models.orm_gen.mbt")
  .example("ciallo-gen orm introspect --from snapshot.json -o models.mbt")
  |> ignore

  cli
  .command(
    "wire <pkgDir>",
    description="Generate compile-time DI wiring from package directory",
  )
  .option(
    "-o, --out <output>",
    "Output generated .wire_gen.mbt file path",
    option_type=@cac.OptionType::String,
  )
  .option("--check", "Verify generated file matches disk without writing")
  .example("ciallo-gen wire persistence -o persistence/providers.wire_gen.mbt")
  |> ignore

  cli
  .command(
    "migrate <subcommand>",
    description="Offline migration schema diff, SQL embedding & ledger verification (diff | embed | verify-offline; use ciallo-migrate for live DB execution)",
  )
  .example(
    "ciallo-gen migrate diff --schema models.mbt --dialect pg -o 0001_init.up.sql",
  )
  .example(
    "ciallo-gen migrate embed --dir migrations -o packages/repo/migrations.gen.mbt --check",
  )
  .example(
    "ciallo-gen migrate verify-offline --dir migrations --state ledger.json",
  )
  |> ignore

  cli.help().version("0.5.0", custom_flags="-V, --version") |> ignore
  cli
}

///|
fn build_orm_introspect_cli() -> @cac.CAC {
  let cli = @cac.new(name="ciallo-gen orm introspect")
  cli
  .command(
    "",
    description="Generate MoonBit #orm.table models from a schema snapshot JSON",
  )
  .usage("[options]")
  .option(
    "--from <snapshot>",
    "Input SchemaSnapshot JSON path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "-o, --out <output>",
    "Output MoonBit models file path",
    option_type=@cac.OptionType::String,
  )
  .option("--check", "Verify generated file matches disk without writing")
  |> ignore
  cli.help() |> ignore
  cli
}

///|
fn build_migrate_cli() -> @cac.CAC {
  let cli = @cac.new(name="ciallo-gen migrate")
  cli
  .command("diff", description="Generate up/down SQL diff from ORM models")
  .option(
    "--prev <prev>",
    "Previous SchemaSnapshot JSON path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--schema <models>",
    "Current MoonBit ORM models file path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--dialect <dialect>",
    "SQL dialect: pg | sqlite | d1 | mysql (default: pg)",
    default=Json::string("pg"),
    option_type=@cac.OptionType::String,
  )
  .option(
    "-o, --out <upSql>",
    "Output up migration SQL file path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--down <downSql>",
    "Optional output down migration SQL file path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--snapshot-out <snapshot>",
    "Optional output SchemaSnapshot JSON file path",
    option_type=@cac.OptionType::String,
  )
  .option("--check", "Verify generated files match disk without writing")
  |> ignore

  cli
  .command(
    "embed",
    description="Generate MoonBit source embedding SQL migrations from a directory (supports <ver>_<name>.sql and .up.sql/.down.sql)",
  )
  .option(
    "--dir <directory>",
    "Migrations directory containing .sql files",
    option_type=@cac.OptionType::String,
  )
  .option(
    "-o, --out <output>",
    "Output generated MoonBit .mbt file path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--fn-name <name>",
    "Generated MoonBit function name (default: app_migrations)",
    default=Json::string("app_migrations"),
    option_type=@cac.OptionType::String,
  )
  .option(
    "--migrate-alias <alias>",
    "Package alias for unmbt/ciallo-migrate (default: migrate)",
    default=Json::string("migrate"),
    option_type=@cac.OptionType::String,
  )
  .option("--check", "Verify generated file matches disk without writing")
  |> ignore

  cli
  .command(
    "verify-offline",
    description="Verify migration file SHA-256 checksums against an offline ledger JSON (does not connect to a database)",
  )
  .option(
    "--dir <directory>",
    "Migrations directory",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--state <state>",
    "Offline ledger JSON file path (default: .ciallo-migrate-state.json)",
    default=Json::string(".ciallo-migrate-state.json"),
    option_type=@cac.OptionType::String,
  )
  |> ignore

  cli.help() |> ignore
  cli
}

///|
fn slice_from(args : Array[String], start : Int32) -> Array[String] {
  let out : Array[String] = []
  for i in start..<args.length() {
    out.push(args[i])
  }
  out
}

///|
fn parse_orm_introspect_cli(
  argv : Array[String],
) -> Result[GenCliAction, String] {
  let cli = build_orm_introspect_cli()
  let outcome = cli.parse(argv~, run=false) catch {
    err => return Err("ciallo-gen orm introspect: \{err}")
  }
  match outcome {
    @cac.ParseOutcome::Help(text) | @cac.ParseOutcome::Version(text) =>
      Ok(GenCliAction::PrintText(text))
    @cac.ParseOutcome::Matched(ctx) => {
      let from_path = ctx.string("from").unwrap_or("")
      let out_path = ctx.string("out").unwrap_or("")
      if from_path.is_empty() || out_path.is_empty() {
        return Err(
          "ciallo-gen orm introspect requires --from <snapshot.json> and -o <out.mbt>",
        )
      }
      Ok(
        GenCliAction::OrmIntrospect(
          from_path~,
          out_path~,
          check_only=ctx.bool("check"),
        ),
      )
    }
  }
}

///|
fn parse_migrate_cli(argv : Array[String]) -> Result[GenCliAction, String] {
  if !argv.is_empty() {
    match argv[0] {
      "status" | "apply" | "down" | "verify" | "seed" =>
        return Err(
          "ciallo-gen is an offline Wasm code generator and does not connect to live databases. Run the native `ciallo-migrate \{argv[0]} --url <postgres://...|mysql://...|sqlite://...>` CLI instead (or `ciallo-gen migrate verify-offline --dir <dir> --state <ledger.json>` for offline checksum verification).",
        )
      _ => ()
    }
  }
  let cli = build_migrate_cli()
  let outcome = cli.parse(argv~, run=false) catch {
    err => return Err("ciallo-gen migrate: \{err}")
  }
  match outcome {
    @cac.ParseOutcome::Help(text) | @cac.ParseOutcome::Version(text) =>
      Ok(GenCliAction::PrintText(text))
    @cac.ParseOutcome::Matched(ctx) =>
      match ctx.command_name {
        "diff" => {
          let schema_path = ctx.string("schema").unwrap_or("")
          let out_path = ctx.string("out").unwrap_or("")
          if schema_path.is_empty() || out_path.is_empty() {
            return Err(
              "ciallo-gen migrate diff requires --schema <models.mbt|pkgDir> and -o <up.sql>",
            )
          }
          let dialect_str = ctx.string("dialect").unwrap_or("pg")
          match parse_dialect_arg(dialect_str) {
            Err(msg) => return Err(msg)
            Ok(_) => ()
          }
          Ok(
            GenCliAction::MigrateDiff(
              prev_path=ctx.string("prev").unwrap_or(""),
              schema_path~,
              dialect_str~,
              out_path~,
              down_path=ctx.string("down").unwrap_or(""),
              snapshot_out=ctx.string("snapshotOut").unwrap_or(""),
              check_only=ctx.bool("check"),
            ),
          )
        }
        "embed" => {
          let dir_path = ctx.string("dir").unwrap_or("")
          let out_path = ctx.string("out").unwrap_or("")
          if dir_path.is_empty() || out_path.is_empty() {
            return Err(
              "ciallo-gen migrate embed requires --dir <directory> and -o <output.gen.mbt>",
            )
          }
          Ok(
            GenCliAction::MigrateEmbed(
              dir_path~,
              out_path~,
              fn_name=ctx.string("fnName").unwrap_or("app_migrations"),
              migrate_alias=ctx.string("migrateAlias").unwrap_or("migrate"),
              check_only=ctx.bool("check"),
            ),
          )
        }
        "verify-offline" => {
          let dir_path = ctx.string("dir").unwrap_or("")
          if dir_path.is_empty() {
            return Err(
              "ciallo-gen migrate verify-offline requires --dir <directory>",
            )
          }
          Ok(
            GenCliAction::MigrateVerifyOffline(
              dir_path~,
              state_path=ctx
                .string("state")
                .unwrap_or(".ciallo-migrate-state.json"),
            ),
          )
        }
        _ =>
          if ctx.args.is_empty() {
            Err(
              "ciallo-gen migrate requires subcommand: diff | embed | verify-offline (for live DB execution use `ciallo-migrate status|apply|down|verify|seed --url ...`)",
            )
          } else {
            Err("unknown ciallo-gen migrate subcommand: \{ctx.args[0]}")
          }
      }
  }
}

///|
fn parse_gen_cli(argv : Array[String]) -> Result[GenCliAction, String] {
  if argv.is_empty() {
    return Ok(GenCliAction::PrintText(build_gen_root_cli().render_help()))
  }
  // Sub-CLIs for two-level commands so each subcommand gets strict option validation & dedicated help
  if argv[0] == "migrate" {
    return parse_migrate_cli(slice_from(argv, 1))
  }
  if argv.length() >= 2 && argv[0] == "orm" && argv[1] == "introspect" {
    return parse_orm_introspect_cli(slice_from(argv, 2))
  }

  let cli = build_gen_root_cli()
  let outcome = cli.parse(argv~, run=false) catch {
    err => return Err("ciallo-gen: \{err}")
  }
  match outcome {
    @cac.ParseOutcome::Help(text) | @cac.ParseOutcome::Version(text) =>
      Ok(GenCliAction::PrintText(text))
    @cac.ParseOutcome::Matched(ctx) => {
      if ctx.command_name.is_empty() {
        match ctx.string("probeIo") {
          Some(dir) if !dir.is_empty() => return Ok(GenCliAction::ProbeIo(dir~))
          Some(_) => return Err("ciallo-gen: --probe-io requires a directory")
          None => ()
        }
        if ctx.has("probeIo") {
          return Err("ciallo-gen: --probe-io requires a directory")
        }
        match ctx.options {
          Object(map) =>
            for k, _ in map {
              if k != "--" && k != "help" && k != "version" && k != "probeIo" {
                let flag = if k.length() > 1 { "--\{k}" } else { "-\{k}" }
                return Err("ciallo-gen: unknown option `\{flag}`")
              }
            }
          _ => ()
        }
        if ctx.args.is_empty() {
          return Ok(GenCliAction::PrintText(cli.render_help()))
        }
        return Err("unknown ciallo-gen subcommand: \{ctx.args[0]}")
      }
      match ctx.command_name {
        "schema" => {
          let input_path = ctx.arg("input").unwrap_or("")
          let out_path = ctx.string("out").unwrap_or("")
          if input_path.is_empty() || out_path.is_empty() {
            return Err(
              "ciallo-gen schema requires <input.mbt> and -o <output.gen.mbt>",
            )
          }
          Ok(
            GenCliAction::Schema(
              input_path~,
              out_path~,
              check_only=ctx.bool("check"),
            ),
          )
        }
        "eden" => {
          let from_path = ctx.string("from").unwrap_or("")
          let out_path = ctx.string("out").unwrap_or("")
          if from_path.is_empty() || out_path.is_empty() {
            return Err(
              "ciallo-gen eden requires --from <openapi.json> and -o <output>",
            )
          }
          let target = ctx.string("target").unwrap_or("ts")
          if target != "ts" && target != "mbt" {
            return Err(
              "ciallo-gen eden: invalid --target '\{target}' (expected 'ts' or 'mbt')",
            )
          }
          let with_runtime = ctx.bool("withRuntime")
          if with_runtime && target != "ts" {
            return Err(
              "ciallo-gen eden: --with-runtime is only supported with --target ts",
            )
          }
          Ok(
            GenCliAction::Eden(
              from_path~,
              target~,
              out_path~,
              with_runtime~,
              check_only=ctx.bool("check"),
            ),
          )
        }
        "orm" => {
          let input_path = ctx.arg("input").unwrap_or("")
          let out_path = ctx.string("out").unwrap_or("")
          if input_path.is_empty() || out_path.is_empty() {
            return Err(
              "ciallo-gen orm requires <input.mbt> and -o <output.orm_gen.mbt>",
            )
          }
          Ok(
            GenCliAction::Orm(
              input_path~,
              out_path~,
              check_only=ctx.bool("check"),
            ),
          )
        }
        "wire" => {
          let pkg_dir = ctx.arg("pkgDir").unwrap_or("")
          let out_path = ctx.string("out").unwrap_or("")
          if pkg_dir.is_empty() || out_path.is_empty() {
            return Err(
              "ciallo-gen wire requires <pkg-dir> and -o <output.wire_gen.mbt>",
            )
          }
          Ok(
            GenCliAction::Wire(
              pkg_dir~,
              out_path~,
              check_only=ctx.bool("check"),
            ),
          )
        }
        other => Err("unknown ciallo-gen subcommand: \{other}")
      }
    }
  }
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
  let action = match parse_gen_cli(user_argv) {
    Ok(a) => a
    Err(msg) => cli_fail(msg)
  }
  match action {
    PrintText(text) => println(text)
    ProbeIo(dir~) => {
      let entries = @fs.readdir(dir, sort=true)
      let probe_path = "\{dir}/_ciallo_probe.tmp"
      @fs.write_text(probe_path, "ciallo-wasm-probe:\{entries.length()}")
      let content = @fs.read_text(probe_path)
      @fs.remove(probe_path)
      println(content)
    }
    Schema(input_path~, out_path~, check_only~) => {
      let generated = if input_path.has_suffix(".mbt") {
        let src = @fs.read_text(input_path)
        @ciallo_gen.generate_schema_source(src, file_name=input_path) catch {
          err => cli_fail("ciallo-gen schema error: \{Repr(err)}")
        }
      } else {
        let files = read_mbt_input_files(input_path)
        @ciallo_gen.generate_schema_sources(files) catch {
          err => cli_fail("ciallo-gen schema error: \{Repr(err)}")
        }
      }
      write_or_check(out_path, generated, check_only)
    }
    Eden(from_path~, target~, out_path~, with_runtime~, check_only~) => {
      let raw = @fs.read_text(from_path)
      let parsed = @json.parse(raw)
      let generated = if target == "mbt" {
        @ciallo_gen.generate_eden_mbt(parsed) catch {
          err => cli_fail("ciallo-gen eden error: \{Repr(err)}")
        }
      } else {
        @ciallo_gen.generate_eden_ts(parsed, with_runtime~) catch {
          err => cli_fail("ciallo-gen eden error: \{Repr(err)}")
        }
      }
      write_or_check(out_path, generated, check_only)
    }
    OrmIntrospect(from_path~, out_path~, check_only~) => {
      let raw = @fs.read_text(from_path)
      let snap : @migrate.SchemaSnapshot = @json.from_json(@json.parse(raw))
      let generated = @ciallo_gen.introspect_snapshot_to_mbt(snap)
      write_or_check(out_path, generated, check_only)
    }
    Orm(input_path~, out_path~, check_only~) => {
      let generated = if input_path.has_suffix(".mbt") {
        let src = @fs.read_text(input_path)
        @ciallo_gen.generate_orm_source(src, file_name=input_path) catch {
          err => cli_fail("ciallo-gen orm error: \{Repr(err)}")
        }
      } else {
        let files = read_mbt_input_files(input_path)
        @ciallo_gen.generate_orm_sources(files) catch {
          err => cli_fail("ciallo-gen orm error: \{Repr(err)}")
        }
      }
      write_or_check(out_path, generated, check_only)
    }
    Wire(pkg_dir~, out_path~, check_only~) => {
      let files = read_mbt_input_files(pkg_dir)
      let generated = @ciallo_gen.generate_wire_source(files) catch {
        err => cli_fail("ciallo-gen wire error: \{Repr(err)}")
      }
      write_or_check(out_path, generated, check_only)
    }
    MigrateDiff(
      prev_path~,
      schema_path~,
      dialect_str~,
      out_path~,
      down_path~,
      snapshot_out~,
      check_only~,
    ) => {
      let dialect = match parse_dialect_arg(dialect_str) {
        Ok(d) => d
        Err(msg) => cli_fail(msg)
      }
      let prev_snap : @migrate.SchemaSnapshot = if prev_path.is_empty() {
        @migrate.SchemaSnapshot::empty()
      } else {
        @json.from_json(@json.parse(@fs.read_text(prev_path)))
      }
      let next_snap = if schema_path.has_suffix(".mbt") {
        let model_src = @fs.read_text(schema_path)
        @ciallo_gen.extract_orm_snapshot(model_src, file_name=schema_path) catch {
          err => cli_fail("ciallo-gen migrate diff error: \{Repr(err)}")
        }
      } else {
        let files = read_mbt_input_files(schema_path)
        @ciallo_gen.extract_orm_snapshot_from_files(files) catch {
          err => cli_fail("ciallo-gen migrate diff error: \{Repr(err)}")
        }
      }
      let diff = @migrate.diff_schemas(prev_snap, next_snap, dialect~)
      write_or_check(out_path, diff.up_sql, check_only)
      if !down_path.is_empty() {
        write_or_check(down_path, diff.down_sql, check_only)
      }
      if !snapshot_out.is_empty() {
        write_or_check(
          snapshot_out,
          next_snap.to_json().stringify(indent=2),
          check_only,
        )
      }
    }
    MigrateEmbed(dir_path~, out_path~, fn_name~, migrate_alias~, check_only~) =>
      match
        run_migrate_embed(
          dir_path, out_path, fn_name, migrate_alias, check_only,
        ) {
        Ok(_) => ()
        Err(msg) => cli_fail(msg)
      }
    MigrateVerifyOffline(dir_path~, state_path~) => {
      let count = verify_offline_ledger(dir_path, state_path)
      println("ciallo-gen migrate verify-offline: OK (\{count} migration(s))")
    }
  }
}
