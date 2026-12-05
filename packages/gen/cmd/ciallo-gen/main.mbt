///|
async fn write_or_check(
  out_path : String,
  generated : String,
  check_only : Bool,
) -> Unit {
  if check_only {
    let existing = @fs.read_text(out_path) catch {
      _ => abort("ciallo-gen --check failed: missing file '\{out_path}'")
    }
    if existing != generated {
      abort("ciallo-gen --check failed: drift detected in '\{out_path}'")
    }
    println("ciallo-gen: up-to-date \{out_path}")
  } else {
    @fs.write_text(out_path, generated)
  }
}

///|
fn parse_dialect_arg(raw : String) -> @dialect.DialectKind {
  match raw {
    "sqlite" | "d1" => @dialect.DialectKind::Sqlite
    "mysql" => @dialect.DialectKind::MySql
    _ => @dialect.DialectKind::Postgres
  }
}

///|
/// Loads `<version>_<name>.up.sql` (and optional matching `.down.sql`) files from `dir` in sorted order.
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
/// Loads sorted `.sql` seed files from `dir`.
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
/// Portable JSON-file-backed ledger driver for `ciallo-gen migrate status|apply|down|verify|seed`.
async fn load_state_driver(
  state_path : String,
  dialect : @dialect.DialectKind,
) -> @driver.MemoryMockDriver {
  let mock = @driver.MemoryMockDriver::MemoryMockDriver(dialect~)
  let existing_text : String? = Some(@fs.read_text(state_path)) catch {
    _ => None
  }
  match existing_text {
    Some(txt) => {
      let parsed_opt : Json? = Some(@json.parse(txt)) catch { _ => None }
      match parsed_opt {
        Some(Object(root)) => {
          match root.get("migrations") {
            Some(Array(items)) => {
              let rows : Array[@orm_schema.SqlRow] = []
              for item in items {
                match item {
                  Object(m) => {
                    let ver = match m.get("version") {
                      Some(String(s)) => s
                      _ => ""
                    }
                    let nm = match m.get("name") {
                      Some(String(s)) => s
                      _ => ""
                    }
                    let cs = match m.get("checksum_sha256") {
                      Some(String(s)) => s
                      _ => ""
                    }
                    let ts = match m.get("applied_at_ms") {
                      Some(Number(n, ..)) => n.to_int64()
                      _ => 0L
                    }
                    rows.push(
                      @orm_schema.SqlRow::SqlRow(
                        columns=[
                          "version", "name", "checksum_sha256", "applied_at_ms",
                        ],
                        values=[
                          @orm_schema.SqlValue::Text(ver),
                          @orm_schema.SqlValue::Text(nm),
                          @orm_schema.SqlValue::Text(cs),
                          @orm_schema.SqlValue::Int64(ts),
                        ],
                      ),
                    )
                  }
                  _ => ()
                }
              }
              mock.set_table_rows("_ciallo_migrations", rows)
            }
            _ => ()
          }
          match root.get("seeds") {
            Some(Array(items)) => {
              let rows : Array[@orm_schema.SqlRow] = []
              for item in items {
                match item {
                  Object(m) => {
                    let nm = match m.get("name") {
                      Some(String(s)) => s
                      _ => ""
                    }
                    let cs = match m.get("checksum_sha256") {
                      Some(String(s)) => s
                      _ => ""
                    }
                    let ts = match m.get("applied_at_ms") {
                      Some(Number(n, ..)) => n.to_int64()
                      _ => 0L
                    }
                    rows.push(
                      @orm_schema.SqlRow::SqlRow(
                        columns=["name", "checksum_sha256", "applied_at_ms"],
                        values=[
                          @orm_schema.SqlValue::Text(nm),
                          @orm_schema.SqlValue::Text(cs),
                          @orm_schema.SqlValue::Int64(ts),
                        ],
                      ),
                    )
                  }
                  _ => ()
                }
              }
              mock.set_table_rows("_ciallo_seeds", rows)
            }
            _ => ()
          }
        }
        _ => ()
      }
    }
    None => ()
  }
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
  mock
}

///|
async fn save_state_driver(
  state_path : String,
  mock : @driver.MemoryMockDriver,
) -> Unit {
  let migs : Array[Json] = []
  for r in mock.table_rows("_ciallo_migrations") {
    let ver : String = r.decode_at(0) catch { _ => "" }
    let nm : String = r.decode_at(1) catch { _ => "" }
    let cs : String = r.decode_at(2) catch { _ => "" }
    let ts : Int64 = r.decode_at(3) catch { _ => 0L }
    migs.push(
      Json::object(
        Map([
          ("version", Json::string(ver)),
          ("name", Json::string(nm)),
          ("checksum_sha256", Json::string(cs)),
          ("applied_at_ms", Json::number(ts.to_double())),
        ]),
      ),
    )
  }
  let seeds : Array[Json] = []
  for r in mock.table_rows("_ciallo_seeds") {
    let nm : String = r.decode_at(0) catch { _ => "" }
    let cs : String = r.decode_at(1) catch { _ => "" }
    let ts : Int64 = r.decode_at(2) catch { _ => 0L }
    seeds.push(
      Json::object(
        Map([
          ("name", Json::string(nm)),
          ("checksum_sha256", Json::string(cs)),
          ("applied_at_ms", Json::number(ts.to_double())),
        ]),
      ),
    )
  }
  let doc = Json::object(
    Map([("migrations", Json::array(migs)), ("seeds", Json::array(seeds))]),
  )
  @fs.write_text(state_path, doc.stringify(indent=2))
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
  MigrateLedger(
    sub~ : String,
    dir_path~ : String,
    state_path~ : String,
    dialect_str~ : String,
    steps~ : Int32,
  )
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
  .option("--check", "Verify generated file matches disk without writing")
  .example("ciallo-gen eden --from openapi.json --target ts -o api.client.ts")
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
    description="Database migration CLI (diff | status | apply | down | verify | seed)",
  )
  .example(
    "ciallo-gen migrate diff --schema models.mbt --dialect pg -o 0001_init.up.sql",
  )
  .example(
    "ciallo-gen migrate verify --dir migrations --state ledger.json --dialect pg",
  )
  |> ignore

  cli.help().version("0.3.0", custom_flags="-V, --version") |> ignore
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

  for
    spec in [
      ("status", "Show applied/pending/drift migration status"),
      ("apply", "Apply pending migrations"),
      ("verify", "Verify applied migration checksums against directory"),
      ("seed", "Execute SQL seed files"),
    ] {
    cli
    .command(spec.0, description=spec.1)
    .option(
      "--dir <directory>",
      "Migrations or seeds directory",
      option_type=@cac.OptionType::String,
    )
    .option(
      "--state <state>",
      "Ledger JSON state file path (default: .ciallo-migrate-state.json)",
      default=Json::string(".ciallo-migrate-state.json"),
      option_type=@cac.OptionType::String,
    )
    .option(
      "--dialect <dialect>",
      "SQL dialect: pg | sqlite | d1 | mysql (default: pg)",
      default=Json::string("pg"),
      option_type=@cac.OptionType::String,
    )
    |> ignore
  }

  cli
  .command("down", description="Roll back applied migrations")
  .option(
    "--dir <directory>",
    "Migrations directory",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--state <state>",
    "Ledger JSON state file path (default: .ciallo-migrate-state.json)",
    default=Json::string(".ciallo-migrate-state.json"),
    option_type=@cac.OptionType::String,
  )
  .option(
    "--dialect <dialect>",
    "SQL dialect: pg | sqlite | d1 | mysql (default: pg)",
    default=Json::string("pg"),
    option_type=@cac.OptionType::String,
  )
  .option(
    "--steps <n>",
    "Number of migrations to roll back (default: 1)",
    default=Json::string("1"),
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
              "ciallo-gen migrate diff requires --schema <models.mbt> and -o <up.sql>",
            )
          }
          Ok(
            GenCliAction::MigrateDiff(
              prev_path=ctx.string("prev").unwrap_or(""),
              schema_path~,
              dialect_str=ctx.string("dialect").unwrap_or("pg"),
              out_path~,
              down_path=ctx.string("down").unwrap_or(""),
              snapshot_out=ctx.string("snapshotOut").unwrap_or(""),
              check_only=ctx.bool("check"),
            ),
          )
        }
        "status" | "apply" | "down" | "verify" | "seed" => {
          let sub = ctx.command_name
          let dir_path = ctx.string("dir").unwrap_or("")
          if dir_path.is_empty() {
            return Err("ciallo-gen migrate \{sub} requires --dir <directory>")
          }
          let steps : Int32 = if sub == "down" {
            let raw_steps = ctx.string("steps").unwrap_or("1")
            let parsed = @string.parse_int(raw_steps) catch {
              _ =>
                return Err(
                  "ciallo-gen migrate down: invalid --steps value '\{raw_steps}'",
                )
            }
            if parsed < 1 {
              return Err("ciallo-gen migrate down: --steps must be >= 1")
            }
            parsed
          } else {
            1
          }
          Ok(
            GenCliAction::MigrateLedger(
              sub~,
              dir_path~,
              state_path=ctx
                .string("state")
                .unwrap_or(".ciallo-migrate-state.json"),
              dialect_str=ctx.string("dialect").unwrap_or("pg"),
              steps~,
            ),
          )
        }
        _ =>
          if ctx.args.is_empty() {
            Err(
              "ciallo-gen migrate requires subcommand: diff | status | apply | down | verify | seed",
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
          Ok(
            GenCliAction::Eden(
              from_path~,
              target~,
              out_path~,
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
    Err(msg) => abort(msg)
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
      let src = @fs.read_text(input_path)
      let generated = @ciallo_gen.generate_schema_source(
        src,
        file_name=input_path,
      ) catch {
        err => abort("ciallo-gen schema error: \{Repr(err)}")
      }
      write_or_check(out_path, generated, check_only)
    }
    Eden(from_path~, target~, out_path~, check_only~) => {
      let raw = @fs.read_text(from_path)
      let parsed = @json.parse(raw)
      let generated = if target == "mbt" {
        @ciallo_gen.generate_eden_mbt(parsed) catch {
          err => abort("ciallo-gen eden error: \{Repr(err)}")
        }
      } else {
        @ciallo_gen.generate_eden_ts(parsed) catch {
          err => abort("ciallo-gen eden error: \{Repr(err)}")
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
      let src = @fs.read_text(input_path)
      let generated = @ciallo_gen.generate_orm_source(src, file_name=input_path) catch {
        err => abort("ciallo-gen orm error: \{Repr(err)}")
      }
      write_or_check(out_path, generated, check_only)
    }
    Wire(pkg_dir~, out_path~, check_only~) => {
      let entries = @fs.readdir(pkg_dir, sort=true)
      let files : Array[(String, String)] = []
      for name in entries {
        if name.has_suffix(".mbt") {
          let full = "\{pkg_dir}/\{name}"
          let content = @fs.read_text(full)
          files.push((name, content))
        }
      }
      let generated = @ciallo_gen.generate_wire_source(files) catch {
        err => abort("ciallo-gen wire error: \{Repr(err)}")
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
      let prev_snap : @migrate.SchemaSnapshot = if prev_path.is_empty() {
        @migrate.SchemaSnapshot::empty()
      } else {
        @json.from_json(@json.parse(@fs.read_text(prev_path)))
      }
      let model_src = @fs.read_text(schema_path)
      let next_snap = @ciallo_gen.extract_orm_snapshot(
        model_src,
        file_name=schema_path,
      ) catch {
        err => abort("ciallo-gen migrate diff error: \{Repr(err)}")
      }
      let diff = @migrate.diff_schemas(
        prev_snap,
        next_snap,
        dialect=parse_dialect_arg(dialect_str),
      )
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
    MigrateLedger(sub~, dir_path~, state_path~, dialect_str~, steps~) => {
      let dialect = parse_dialect_arg(dialect_str)
      let mock = load_state_driver(state_path, dialect)
      if sub == "seed" {
        let seeds = load_seeds_from_dir(dir_path)
        let ran = @migrate.run_seeds(mock, seeds)
        save_state_driver(state_path, mock)
        println("ciallo-gen migrate seed: executed \{ran.length()} seed(s)")
      } else {
        let migrations = load_migrations_from_dir(dir_path)
        if sub == "status" {
          let entries = @migrate.migration_status(mock, migrations)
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
            println("[\{st}] \{e.version}_\{e.name}")
          }
        } else if sub == "verify" {
          @migrate.verify_migrations(mock, migrations) catch {
            err => abort("ciallo-gen migrate verify failed: \{Repr(err)}")
          }
          println(
            "ciallo-gen migrate verify: OK (\{migrations.length()} migration(s))",
          )
        } else if sub == "apply" {
          let applied = @migrate.apply_migrations(mock, migrations) catch {
            err => abort("ciallo-gen migrate apply failed: \{Repr(err)}")
          }
          save_state_driver(state_path, mock)
          println(
            "ciallo-gen migrate apply: applied \{applied.length()} migration(s)",
          )
        } else if sub == "down" {
          let reverted = @migrate.rollback_migrations(mock, migrations, steps~) catch {
            err => abort("ciallo-gen migrate down failed: \{Repr(err)}")
          }
          save_state_driver(state_path, mock)
          println(
            "ciallo-gen migrate down: rolled back \{reverted.length()} migration(s)",
          )
        }
      }
    }
  }
}
