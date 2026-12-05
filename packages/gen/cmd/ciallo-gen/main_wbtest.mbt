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
    Ok(GenCliAction::PrintText(txt)) => assert_true(txt.contains("0.3.0"))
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
        check_only=true,
      ),
    ) => ()
    _ => abort("expected Eden")
  }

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
      "migrate", "verify", "--dir", "migrations", "--state", "ledger.json", "--dialect",
      "pg",
    ]) {
    Ok(
      GenCliAction::MigrateLedger(
        sub="verify",
        dir_path="migrations",
        state_path="ledger.json",
        dialect_str="pg",
        steps=1,
      ),
    ) => ()
    _ => abort("expected MigrateLedger verify")
  }

  match
    parse_gen_cli(["migrate", "down", "--dir", "migrations", "--steps", "3"]) {
    Ok(
      GenCliAction::MigrateLedger(
        sub="down",
        dir_path="migrations",
        state_path=".ciallo-migrate-state.json",
        dialect_str="pg",
        steps=3,
      ),
    ) => ()
    _ => abort("expected MigrateLedger down")
  }

  match parse_gen_cli(["migrate", "--help"]) {
    Ok(GenCliAction::PrintText(txt)) => {
      assert_true(txt.contains("ciallo-gen migrate"))
      assert_true(txt.contains("diff"))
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
  assert_true(
    parse_gen_cli(["migrate", "down", "--dir", "m", "--steps", "0"]) is Err(_),
  )
  assert_true(
    parse_gen_cli(["migrate", "down", "--dir", "m", "--steps", "abc"]) is Err(_),
  )
}
