///|
test "ciallo-gen CLI parsing via unmbt/cac: help, version, probe-io, schema, eden, orm, wire" {
  match parse_gen_cli([]) {
    Ok(GenCliAction::PrintText(txt)) => assert_true(txt.contains("ciallo-gen"))
    _ => abort("expected help for empty argv")
  }
  match parse_gen_cli(["--help"]) {
    Ok(GenCliAction::PrintText(txt)) => {
      assert_true(txt.contains("schema"))
      assert_true(txt.contains("migrate"))
    }
    _ => abort("expected help for --help")
  }
  match parse_gen_cli(["--version"]) {
    Ok(GenCliAction::PrintText(txt)) => assert_true(txt.contains("0.4.0"))
    _ => abort("expected version for --version")
  }
  match parse_gen_cli(["--probe-io", "tmp/dir"]) {
    Ok(GenCliAction::ProbeIo(dir="tmp/dir")) => ()
    _ => abort("expected ProbeIo")
  }

  match
    parse_gen_cli([
      "schema", "examples/shared-api/dto.mbt", "-o", "examples/shared-api/dto.schema.gen.mbt",
      "--check",
    ]) {
    Ok(
      GenCliAction::Schema(
        input_path="examples/shared-api/dto.mbt",
        out_path="examples/shared-api/dto.schema.gen.mbt",
        check_only=true,
      ),
    ) => ()
    _ => abort("expected Schema")
  }

  match
    parse_gen_cli([
      "eden", "--from", "openapi.json", "--target", "mbt", "-o", "client.gen.mbt",
      "--check",
    ]) {
    Ok(
      GenCliAction::Eden(
        from_path="openapi.json",
        target="mbt",
        out_path="client.gen.mbt",
        with_runtime=false,
        check_only=true,
      ),
    ) => ()
    _ => abort("expected Eden")
  }

  match
    parse_gen_cli([
      "eden", "--from", "openapi.json", "--target", "ts", "--with-runtime", "-o",
      "api.client.ts",
    ]) {
    Ok(
      GenCliAction::Eden(
        from_path="openapi.json",
        target="ts",
        out_path="api.client.ts",
        with_runtime=true,
        check_only=false,
      ),
    ) => ()
    _ => abort("expected Eden with --with-runtime")
  }

  assert_true(
    parse_gen_cli([
      "eden", "--from", "openapi.json", "--target", "mbt", "--with-runtime", "-o",
      "client.gen.mbt",
    ])
    is Err(_),
  )

  match parse_gen_cli(["orm", "models.mbt", "--out=models.orm_gen.mbt"]) {
    Ok(
      GenCliAction::Orm(
        input_path="models.mbt",
        out_path="models.orm_gen.mbt",
        check_only=false,
      ),
    ) => ()
    _ => abort("expected Orm")
  }

  match
    parse_gen_cli([
      "orm", "introspect", "--from", "snap.json", "-o", "models.mbt", "--check",
    ]) {
    Ok(
      GenCliAction::OrmIntrospect(
        from_path="snap.json",
        out_path="models.mbt",
        check_only=true,
      ),
    ) => ()
    _ => abort("expected OrmIntrospect")
  }

  match
    parse_gen_cli([
      "wire", "persistence", "-o", "persistence/providers.wire_gen.mbt", "--check",
    ]) {
    Ok(
      GenCliAction::Wire(
        pkg_dir="persistence",
        out_path="persistence/providers.wire_gen.mbt",
        check_only=true,
      ),
    ) => ()
    _ => abort("expected Wire")
  }
}

///|
test "ciallo-gen migrate subcommands via unmbt/cac and error validation" {
  match
    parse_gen_cli([
      "migrate", "diff", "--prev", "prev.json", "--schema", "models.mbt", "--dialect",
      "sqlite", "-o", "0001.up.sql", "--down", "0001.down.sql", "--snapshot-out",
      "next.json", "--check",
    ]) {
    Ok(
      GenCliAction::MigrateDiff(
        prev_path="prev.json",
        schema_path="models.mbt",
        dialect_str="sqlite",
        out_path="0001.up.sql",
        down_path="0001.down.sql",
        snapshot_out="next.json",
        check_only=true,
      ),
    ) => ()
    _ => abort("expected MigrateDiff")
  }

  match
    parse_gen_cli([
      "migrate", "embed", "--dir", "migrations", "-o", "packages/repo/migrations.gen.mbt",
      "--fn-name", "my_migrations", "--migrate-alias", "mig", "--check",
    ]) {
    Ok(
      GenCliAction::MigrateEmbed(
        dir_path="migrations",
        out_path="packages/repo/migrations.gen.mbt",
        fn_name="my_migrations",
        migrate_alias="mig",
        check_only=true,
      ),
    ) => ()
    _ => abort("expected MigrateEmbed")
  }

  match
    parse_gen_cli([
      "migrate", "embed", "--dir", "migrations", "-o", "out.gen.mbt",
    ]) {
    Ok(
      GenCliAction::MigrateEmbed(
        dir_path="migrations",
        out_path="out.gen.mbt",
        fn_name="app_migrations",
        migrate_alias="migrate",
        check_only=false,
      ),
    ) => ()
    _ => abort("expected MigrateEmbed with defaults")
  }

  assert_true(
    parse_gen_cli(["migrate", "embed", "--dir", "migrations"]) is Err(_),
  )
  assert_true(
    parse_gen_cli(["migrate", "embed", "-o", "out.gen.mbt"]) is Err(_),
  )

  match
    parse_gen_cli([
      "migrate", "verify-offline", "--dir", "migrations", "--state", "ledger.json",
    ]) {
    Ok(
      GenCliAction::MigrateVerifyOffline(
        dir_path="migrations",
        state_path="ledger.json",
      ),
    ) => ()
    _ => abort("expected MigrateVerifyOffline")
  }

  // Live DB execution commands must fail closed and direct users to native ciallo-migrate
  for live_sub in ["status", "apply", "down", "verify", "seed"] {
    match parse_gen_cli(["migrate", live_sub, "--dir", "migrations"]) {
      Err(msg) => assert_true(msg.contains("ciallo-migrate"))
      Ok(_) => abort("expected Err for offline ciallo-gen migrate \{live_sub}")
    }
  }

  match parse_gen_cli(["migrate", "--help"]) {
    Ok(GenCliAction::PrintText(txt)) => {
      assert_true(txt.contains("ciallo-gen migrate"))
      assert_true(txt.contains("diff"))
      assert_true(txt.contains("embed"))
      assert_true(txt.contains("verify-offline"))
    }
    _ => abort("expected migrate help")
  }

  // Error cases
  assert_true(parse_gen_cli(["unknown"]) is Err(_))
  assert_true(parse_gen_cli(["--bogus"]) is Err(_))
  assert_true(parse_gen_cli(["schema", "dto.mbt"]) is Err(_))
  assert_true(
    parse_gen_cli(["schema", "dto.mbt", "-o", "out.mbt", "--bogus"]) is Err(_),
  )
  assert_true(
    parse_gen_cli([
      "eden", "--from", "openapi.json", "--target", "rust", "-o", "out.rs",
    ])
    is Err(_),
  )
  assert_true(parse_gen_cli(["migrate"]) is Err(_))
  assert_true(parse_gen_cli(["migrate", "bogus"]) is Err(_))
}

///|
async test "ciallo-gen migrate embed end-to-end generation and --check drift detection" {
  let base = "_build/tmp_ciallo_gen_migrate_embed_wbtest"
  let mig_dir = "\{base}/migrations"
  let out_file = "\{base}/migrations.gen.mbt"
  @fs.remove(base, recursive=true, allow_missing=true) catch {
    _ => ()
  }
  defer @async.protect_from_cancel(() => {
    @fs.remove(base, recursive=true, allow_missing=true) catch {
      _ => ()
    }
  })
  @fs.mkdir(mig_dir, permission=0o755, recursive=true, allow_existing=true)
  @fs.write_text(
    "\{mig_dir}/0001_init.sql",
    "CREATE TABLE users (id TEXT PRIMARY KEY);\n",
  )
  @fs.write_text(
    "\{mig_dir}/0002_tasks.up.sql",
    "CREATE TABLE tasks (id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT 'hi');\n",
  )
  @fs.write_text("\{mig_dir}/0002_tasks.down.sql", "DROP TABLE tasks;\n")

  // Initial --check fails with missing file
  match
    run_migrate_embed(mig_dir, out_file, "app_migrations", "migrate", true) {
    Err(msg) => assert_true(msg.contains("missing file"))
    Ok(_) => abort("expected missing file error before initial generation")
  }

  // Generate file
  match
    run_migrate_embed(mig_dir, out_file, "app_migrations", "migrate", false) {
    Ok(_) => ()
    Err(msg) => abort("unexpected generate error: \{msg}")
  }

  // --check passes when up-to-date
  match
    run_migrate_embed(mig_dir, out_file, "app_migrations", "migrate", true) {
    Ok(_) => ()
    Err(msg) => abort("expected --check pass: \{msg}")
  }

  // Modify SQL -> --check detects drift
  @fs.write_text(
    "\{mig_dir}/0001_init.sql",
    "CREATE TABLE users (id TEXT PRIMARY KEY, email TEXT);\n",
  )
  match
    run_migrate_embed(mig_dir, out_file, "app_migrations", "migrate", true) {
    Err(msg) => assert_true(msg.contains("drift detected"))
    Ok(_) => abort("expected drift detected error after SQL edit")
  }
}

///|
test "R5 TASK-10: parse_dialect_arg rejects unknown dialects and is_ignored_mbt_input skips tests/generated" {
  assert_true(parse_dialect_arg("pg") is Ok(@dialect.DialectKind::Postgres))
  assert_true(
    parse_dialect_arg("postgres") is Ok(@dialect.DialectKind::Postgres),
  )
  assert_true(
    parse_dialect_arg("postgresql") is Ok(@dialect.DialectKind::Postgres),
  )
  assert_true(parse_dialect_arg("sqlite") is Ok(@dialect.DialectKind::Sqlite))
  assert_true(parse_dialect_arg("d1") is Ok(@dialect.DialectKind::Sqlite))
  assert_true(parse_dialect_arg("mysql") is Ok(@dialect.DialectKind::MySql))
  assert_true(parse_dialect_arg("msyql") is Err(_))
  assert_true(
    parse_gen_cli([
      "migrate", "diff", "--schema", "models.mbt", "--dialect", "msyql", "-o", "up.sql",
    ])
    is Err(_),
  )

  assert_true(is_ignored_mbt_input("foo_test.mbt"))
  assert_true(is_ignored_mbt_input("foo_wbtest.mbt"))
  assert_true(is_ignored_mbt_input("dto.gen.mbt"))
  assert_true(is_ignored_mbt_input("dto.schema.gen.mbt"))
  assert_true(is_ignored_mbt_input("models.orm_gen.mbt"))
  assert_true(is_ignored_mbt_input("di.wire_gen.mbt"))
  assert_false(is_ignored_mbt_input("dto.mbt"))
}
