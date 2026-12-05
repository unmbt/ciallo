///|
test "ciallo-qjs-pack CLI arg parsing via unmbt/cac: help, version, ESM, C rodata, and --assets-only" {
  match parse_cli_args(argv=[]) {
    Ok(CliAction::PrintText(txt)) => {
      assert_true(txt.contains("ciallo-qjs-pack"))
      assert_true(txt.contains("--assets-only"))
    }
    _ => abort("expected help text for empty argv")
  }
  match parse_cli_args(argv=["--help"]) {
    Ok(CliAction::PrintText(txt)) =>
      assert_true(txt.contains("ciallo-qjs-pack"))
    _ => abort("expected help text for --help")
  }
  match parse_cli_args(argv=["--version"]) {
    Ok(CliAction::PrintText(txt)) => assert_true(txt.contains("0.3.0"))
    _ => abort("expected version text for --version")
  }

  match
    parse_cli_args(argv=[
      "--dir", "dist/server", "-o", "gen/bundle.mbt", "--entry", "/index.mjs", "--c-out",
      "gen/bundle.c", "--c-prefix", "MyAppQjs", "--fn", "my_bundle", "--qjs-alias",
      "qjs", "--check",
    ]) {
    Ok(
      CliAction::PackEsm(
        dir="dist/server",
        out_path="gen/bundle.mbt",
        c_out_path=Some("gen/bundle.c"),
        options~,
        check_only=true,
      ),
    ) => {
      assert_eq(options.entry_specifier, Some("/index.mjs"))
      assert_eq(options.fn_name, "my_bundle")
      assert_eq(options.qjs_alias, "qjs")
      assert_eq(options.c_symbol_prefix, Some("MyAppQjs"))
    }
    _ => abort("expected PackEsm action")
  }

  match
    parse_cli_args(argv=[
      "--assets-only", "--dir=public", "--out=gen/assets.mbt", "--static-alias",
      "vfs", "--min-gzip-bytes=512", "--no-gzip",
    ]) {
    Ok(
      CliAction::PackAssets(
        dir="public",
        out_path="gen/assets.mbt",
        options~,
        check_only=false,
      ),
    ) => {
      assert_eq(options.fn_name, "embedded_public_assets")
      assert_eq(options.static_alias, "vfs")
      assert_eq(options.min_gzip_bytes, 512)
      assert_eq(options.precompress_gzip, false)
    }
    _ => abort("expected PackAssets action")
  }
}

///|
test "ciallo-qjs-pack CLI arg parsing via unmbt/cac rejects invalid and conflicting flags" {
  // Missing required flags
  assert_true(parse_cli_args(argv=["--dir", "a"]) is Err(_))
  // --out == --c-out collision (including separator normalization)
  assert_true(
    parse_cli_args(argv=[
      "--dir", "a", "--out", "gen/same.mbt", "--c-out", "./gen\\same.mbt",
    ])
    is Err(_),
  )
  // Empty --c-out
  assert_true(
    parse_cli_args(argv=["--dir", "a", "--out", "gen/a.mbt", "--c-out", ""])
    is Err(_),
  )
  // --c-prefix without --c-out
  assert_true(
    parse_cli_args(argv=[
      "--dir", "a", "--out", "gen/a.mbt", "--c-prefix", "foo",
    ])
    is Err(_),
  )
  // Mutually exclusive flags in --assets-only
  assert_true(
    parse_cli_args(argv=[
      "--assets-only", "--dir", "p", "--out", "a.mbt", "--c-out", "a.c",
    ])
    is Err(_),
  )
  assert_true(
    parse_cli_args(argv=[
      "--assets-only", "--dir", "p", "--out", "a.mbt", "--entry", "/index.mjs",
    ])
    is Err(_),
  )
  // Mutually exclusive flags in ESM mode
  assert_true(
    parse_cli_args(argv=["--dir", "s", "--out", "a.mbt", "--no-gzip"]) is Err(_),
  )
  // Negative --min-gzip-bytes (both space-separated and =)
  assert_true(
    parse_cli_args(argv=[
      "--assets-only", "--dir", "p", "--out", "a.mbt", "--min-gzip-bytes", "-1",
    ])
    is Err(_),
  )
  assert_true(
    parse_cli_args(argv=[
      "--assets-only", "--dir", "p", "--out", "a.mbt", "--min-gzip-bytes=-1",
    ])
    is Err(_),
  )
  // Unknown flag and unexpected positional arg
  assert_true(
    parse_cli_args(argv=["--dir", "s", "--out", "a.mbt", "--bogus"]) is Err(_),
  )
  assert_true(
    parse_cli_args(argv=["extra-arg", "--dir", "s", "--out", "a.mbt"]) is Err(_),
  )
}
