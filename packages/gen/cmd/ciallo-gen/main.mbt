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
async fn main {
  @async.pause()
  let args = @env.args()
  if args.length() < 2 {
    println(
      "Usage:\n  ciallo-gen schema <input.mbt> -o <output.gen.mbt> [--check]\n  ciallo-gen eden --from <openapi.json> --target <ts|mbt> -o <output> [--check]\n  ciallo-gen orm <input.mbt> -o <output.orm_gen.mbt> [--check]\n  ciallo-gen orm introspect --from <snapshot.json> -o <models.mbt> [--check]\n  ciallo-gen wire <pkg-dir> -o <output.wire_gen.mbt> [--check]\n  ciallo-gen migrate diff --prev <prev.json> --schema <models.mbt> --dialect <pg|sqlite> -o <up.sql> [--down <down.sql>] [--snapshot-out <next.json>] [--check]\n  ciallo-gen migrate status --dir <migrations-dir> --state <state.json> [--dialect <pg|sqlite>]\n  ciallo-gen migrate apply --dir <migrations-dir> --state <state.json> [--dialect <pg|sqlite>]\n  ciallo-gen migrate down --dir <migrations-dir> --state <state.json> [--steps <N>] [--dialect <pg|sqlite>]\n  ciallo-gen migrate verify --dir <migrations-dir> --state <state.json> [--dialect <pg|sqlite>]\n  ciallo-gen migrate seed --dir <seeds-dir> --state <state.json> [--dialect <pg|sqlite>]",
    )
    return
  }
  let cmd = args[1]
  if cmd == "--probe-io" && args.length() >= 3 {
    let dir = args[2]
    let entries = @fs.readdir(dir, sort=true)
    let probe_path = "\{dir}/_ciallo_probe.tmp"
    @fs.write_text(probe_path, "ciallo-wasm-probe:\{entries.length()}")
    let content = @fs.read_text(probe_path)
    @fs.remove(probe_path)
    println(content)
    return
  }
  if cmd == "schema" {
    let mut input_path = ""
    let mut out_path = ""
    let mut check_only = false
    let mut i = 2
    while i < args.length() {
      let a = args[i]
      if (a == "-o" || a == "--out") && i + 1 < args.length() {
        out_path = args[i + 1]
        i = i + 2
      } else if a == "--check" {
        check_only = true
        i = i + 1
      } else if input_path.is_empty() {
        input_path = a
        i = i + 1
      } else {
        i = i + 1
      }
    }
    if input_path.is_empty() || out_path.is_empty() {
      abort("ciallo-gen schema requires <input.mbt> and -o <output.gen.mbt>")
    }
    let src = @fs.read_text(input_path)
    let generated = @ciallo_gen.generate_schema_source(
      src,
      file_name=input_path,
    ) catch {
      err => abort("ciallo-gen schema error: \{Repr(err)}")
    }
    write_or_check(out_path, generated, check_only)
  } else if cmd == "eden" {
    let mut from_path = ""
    let mut target = "ts"
    let mut out_path = ""
    let mut check_only = false
    let mut i = 2
    while i < args.length() {
      let a = args[i]
      if a == "--from" && i + 1 < args.length() {
        from_path = args[i + 1]
        i = i + 2
      } else if a == "--target" && i + 1 < args.length() {
        target = args[i + 1]
        i = i + 2
      } else if (a == "-o" || a == "--out") && i + 1 < args.length() {
        out_path = args[i + 1]
        i = i + 2
      } else if a == "--check" {
        check_only = true
        i = i + 1
      } else {
        i = i + 1
      }
    }
    if from_path.is_empty() || out_path.is_empty() {
      abort("ciallo-gen eden requires --from <openapi.json> and -o <output>")
    }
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
  } else if cmd == "orm" {
    if args.length() >= 3 && args[2] == "introspect" {
      let mut from_path = ""
      let mut out_path = ""
      let mut check_only = false
      let mut i = 3
      while i < args.length() {
        let a = args[i]
        if a == "--from" && i + 1 < args.length() {
          from_path = args[i + 1]
          i = i + 2
        } else if (a == "-o" || a == "--out") && i + 1 < args.length() {
          out_path = args[i + 1]
          i = i + 2
        } else if a == "--check" {
          check_only = true
          i = i + 1
        } else {
          i = i + 1
        }
      }
      if from_path.is_empty() || out_path.is_empty() {
        abort(
          "ciallo-gen orm introspect requires --from <snapshot.json> and -o <out.mbt>",
        )
      }
      let raw = @fs.read_text(from_path)
      let snap : @migrate.SchemaSnapshot = @json.from_json(@json.parse(raw))
      let generated = @ciallo_gen.introspect_snapshot_to_mbt(snap)
      write_or_check(out_path, generated, check_only)
    } else {
      let mut input_path = ""
      let mut out_path = ""
      let mut check_only = false
      let mut i = 2
      while i < args.length() {
        let a = args[i]
        if (a == "-o" || a == "--out") && i + 1 < args.length() {
          out_path = args[i + 1]
          i = i + 2
        } else if a == "--check" {
          check_only = true
          i = i + 1
        } else if input_path.is_empty() {
          input_path = a
          i = i + 1
        } else {
          i = i + 1
        }
      }
      if input_path.is_empty() || out_path.is_empty() {
        abort("ciallo-gen orm requires <input.mbt> and -o <output.orm_gen.mbt>")
      }
      let src = @fs.read_text(input_path)
      let generated = @ciallo_gen.generate_orm_source(src, file_name=input_path) catch {
        err => abort("ciallo-gen orm error: \{Repr(err)}")
      }
      write_or_check(out_path, generated, check_only)
    }
  } else if cmd == "wire" {
    let mut pkg_dir = ""
    let mut out_path = ""
    let mut check_only = false
    let mut i = 2
    while i < args.length() {
      let a = args[i]
      if (a == "-o" || a == "--out") && i + 1 < args.length() {
        out_path = args[i + 1]
        i = i + 2
      } else if a == "--check" {
        check_only = true
        i = i + 1
      } else if pkg_dir.is_empty() {
        pkg_dir = a
        i = i + 1
      } else {
        i = i + 1
      }
    }
    if pkg_dir.is_empty() || out_path.is_empty() {
      abort("ciallo-gen wire requires <pkg-dir> and -o <output.wire_gen.mbt>")
    }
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
  } else if cmd == "migrate" {
    if args.length() < 3 {
      abort(
        "ciallo-gen migrate requires subcommand: diff | status | apply | down | verify | seed",
      )
    }
    let sub = args[2]
    if sub == "diff" {
      let mut prev_path = ""
      let mut schema_path = ""
      let mut dialect_str = "pg"
      let mut out_path = ""
      let mut down_path = ""
      let mut snapshot_out = ""
      let mut check_only = false
      let mut i = 3
      while i < args.length() {
        let a = args[i]
        if a == "--prev" && i + 1 < args.length() {
          prev_path = args[i + 1]
          i = i + 2
        } else if a == "--schema" && i + 1 < args.length() {
          schema_path = args[i + 1]
          i = i + 2
        } else if a == "--dialect" && i + 1 < args.length() {
          dialect_str = args[i + 1]
          i = i + 2
        } else if (a == "-o" || a == "--out") && i + 1 < args.length() {
          out_path = args[i + 1]
          i = i + 2
        } else if a == "--down" && i + 1 < args.length() {
          down_path = args[i + 1]
          i = i + 2
        } else if a == "--snapshot-out" && i + 1 < args.length() {
          snapshot_out = args[i + 1]
          i = i + 2
        } else if a == "--check" {
          check_only = true
          i = i + 1
        } else {
          i = i + 1
        }
      }
      if schema_path.is_empty() || out_path.is_empty() {
        abort(
          "ciallo-gen migrate diff requires --schema <models.mbt> and -o <up.sql>",
        )
      }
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
    } else if sub == "status" ||
      sub == "apply" ||
      sub == "down" ||
      sub == "verify" ||
      sub == "seed" {
      let mut dir_path = ""
      let mut state_path = ".ciallo-migrate-state.json"
      let mut dialect_str = "pg"
      let mut steps : Int32 = 1
      let mut i = 3
      while i < args.length() {
        let a = args[i]
        if a == "--dir" && i + 1 < args.length() {
          dir_path = args[i + 1]
          i = i + 2
        } else if a == "--state" && i + 1 < args.length() {
          state_path = args[i + 1]
          i = i + 2
        } else if a == "--dialect" && i + 1 < args.length() {
          dialect_str = args[i + 1]
          i = i + 2
        } else if a == "--steps" && i + 1 < args.length() {
          steps = @string.parse_int(args[i + 1]) catch { _ => 1 }
          i = i + 2
        } else {
          i = i + 1
        }
      }
      if dir_path.is_empty() {
        abort("ciallo-gen migrate \{sub} requires --dir <directory>")
      }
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
    } else {
      abort("unknown ciallo-gen migrate subcommand: \{sub}")
    }
  } else {
    abort("unknown ciallo-gen subcommand: \{cmd}")
  }
}
