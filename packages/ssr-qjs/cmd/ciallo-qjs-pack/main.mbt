///|
priv enum CliAction {
  PrintText(String)
  PackEsm(
    dir~ : String,
    out_path~ : String,
    c_out_path~ : String?,
    options~ : @pack.EsmPackOptions,
    check_only~ : Bool,
  )
  PackAssets(
    dir~ : String,
    out_path~ : String,
    options~ : @pack.AssetsPackOptions,
    check_only~ : Bool,
  )
}

///|
fn build_cli() -> @cac.CAC {
  let cli = @cac.new(name="ciallo-qjs-pack")
  cli
  .command(
    "",
    description="Compile ESM modules to rom_data=true QuickJS bytecode or pack precompressed static assets",
  )
  .usage("[options]")
  .option(
    "--dir <dir>",
    "Input directory (.mjs/.js ESM dir or static assets dir)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "-o, --out <file>",
    "Output MoonBit .mbt file path",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--entry <specifier>",
    "Entry module specifier (e.g. /entry.mjs; auto-detected if omitted)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--c-out <file>",
    "Optional companion C .rodata bytecode file (static const uint8_t[])",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--c-prefix <prefix>",
    "C symbol prefix for --c-out (default: ciallo_qjs_pack)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--fn <name>",
    "Generated MoonBit function name",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--qjs-alias <alias>",
    "Package alias for unmbt/ciallo-ssr-qjs (default: ssr_qjs)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--assets-only", "Generate cross-target MemoryAssetSource .mbt from static directory",
  )
  .option(
    "--static-alias <alias>",
    "Package alias for unmbt/ciallo-static (default: static)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--min-gzip-bytes <n>",
    "Minimum raw size for automatic gzip precompression (default: 256)",
    option_type=@cac.OptionType::String,
  )
  .option(
    "--no-gzip",
    "Disable automatic gzip precompression (still attaches existing .br/.gz)",
    negate=false,
  )
  .option(
    "--check", "Verify generated output matches disk without modifying files",
  )
  .example("ciallo-qjs-pack --dir .output/server --out src/qjs_bundle.gen.mbt")
  .example(
    "ciallo-qjs-pack --dir .output/server --out src/qjs_bundle.gen.mbt --c-out src/qjs_bundle.gen.c --c-prefix app_qjs",
  )
  .example(
    "ciallo-qjs-pack --assets-only --dir dist/client --out src/public_assets.gen.mbt --check",
  )
  |> ignore
  cli.help().version("0.3.0", custom_flags="-V, --version") |> ignore
  cli
}

///|
fn normalize_cli_path(raw : String) -> String {
  let sb = StringBuilder(capacity=raw.length())
  for ch in raw {
    if ch == '\\' {
      sb.write_char('/')
    } else {
      sb.write_char(ch)
    }
  }
  let mut out = sb.to_string()
  while out.has_prefix("./") {
    out = out[2:].to_owned()
  }
  while out.length() > 1 && out.has_suffix("/") {
    out = out[:out.length() - 1].to_owned()
  }
  out
}

///|
fn parse_cli_args(argv? : Array[String]) -> Result[CliAction, String] {
  let cli = build_cli()
  let outcome = cli.parse(argv?, run=false) catch {
    err => return Err("ciallo-qjs-pack: \{err}")
  }
  match outcome {
    @cac.ParseOutcome::Help(text) | @cac.ParseOutcome::Version(text) =>
      return Ok(CliAction::PrintText(text))
    @cac.ParseOutcome::Matched(ctx) => {
      if cli.raw_args().is_empty() {
        return Ok(CliAction::PrintText(cli.render_help()))
      }
      let dir = ctx.string("dir").unwrap_or("")
      let out_path = ctx.string("out").unwrap_or("")
      if dir.is_empty() || out_path.is_empty() {
        return Err("ciallo-qjs-pack requires --dir <dir> and --out <file.mbt>")
      }

      let assets_only = ctx.bool("assetsOnly")
      let check_only = ctx.bool("check")
      let no_gzip_flag = ctx.has("noGzip") && ctx.bool("noGzip")
      let entry_opt = ctx.string("entry")
      let c_out_opt = ctx.string("cOut")
      let c_prefix_opt = ctx.string("cPrefix")
      let fn_name_opt = ctx.string("fn")
      let qjs_alias_opt = ctx.string("qjsAlias")
      let static_alias_opt = ctx.string("staticAlias")
      let min_gzip_bytes_opt : Int32? = match ctx.string("minGzipBytes") {
        Some(raw) => {
          let parsed = @string.parse_int(raw) catch {
            _ =>
              return Err(
                "ciallo-qjs-pack: invalid --min-gzip-bytes value '\{raw}'",
              )
          }
          if parsed < 0 {
            return Err("ciallo-qjs-pack: --min-gzip-bytes must be >= 0")
          }
          Some(parsed)
        }
        None => None
      }

      if assets_only {
        if c_out_opt is Some(_) ||
          c_prefix_opt is Some(_) ||
          entry_opt is Some(_) ||
          qjs_alias_opt is Some(_) {
          return Err(
            "ciallo-qjs-pack: --entry, --c-out, --c-prefix, and --qjs-alias are not supported with --assets-only",
          )
        }
        let fn_name = match fn_name_opt {
          Some(n) => n
          None => "embedded_public_assets"
        }
        let static_alias = match static_alias_opt {
          Some(a) => a
          None => "static"
        }
        let min_gzip_bytes = match min_gzip_bytes_opt {
          Some(n) => n
          None => 256
        }
        let options = @pack.AssetsPackOptions::AssetsPackOptions(
          fn_name~,
          static_alias~,
          precompress_gzip=!no_gzip_flag,
          min_gzip_bytes~,
        )
        return Ok(CliAction::PackAssets(dir~, out_path~, options~, check_only~))
      }

      if static_alias_opt is Some(_) ||
        no_gzip_flag ||
        min_gzip_bytes_opt is Some(_) {
        return Err(
          "ciallo-qjs-pack: --static-alias, --no-gzip, and --min-gzip-bytes require --assets-only",
        )
      }
      if c_prefix_opt is Some(_) && c_out_opt is None {
        return Err("ciallo-qjs-pack: --c-prefix requires --c-out <file.c>")
      }
      match c_out_opt {
        Some(c_path) => {
          if c_path.is_empty() {
            return Err("ciallo-qjs-pack: --c-out must not be empty")
          }
          if normalize_cli_path(c_path) == normalize_cli_path(out_path) {
            return Err(
              "ciallo-qjs-pack: --c-out path must differ from --out path ('\{out_path}')",
            )
          }
        }
        None => ()
      }
      let fn_name = match fn_name_opt {
        Some(n) => n
        None => "embedded_qjs_bundle"
      }
      let qjs_alias = match qjs_alias_opt {
        Some(a) => a
        None => "ssr_qjs"
      }
      let c_symbol_prefix : String? = match c_out_opt {
        Some(_) =>
          Some(
            match c_prefix_opt {
              Some(p) => p
              None => "ciallo_qjs_pack"
            },
          )
        None => None
      }
      let options = @pack.EsmPackOptions::EsmPackOptions(
        entry_specifier?=entry_opt,
        fn_name~,
        qjs_alias~,
        c_symbol_prefix?,
      )
      Ok(
        CliAction::PackEsm(
          dir~,
          out_path~,
          c_out_path=c_out_opt,
          options~,
          check_only~,
        ),
      )
    }
  }
}

///|
async fn main {
  @async.pause()
  let action = match parse_cli_args() {
    Ok(a) => a
    Err(msg) => abort(msg)
  }
  match action {
    PrintText(text) => println(text)
    PackAssets(dir~, out_path~, options~, check_only~) => {
      let generated = @pack.pack_assets_dir(dir~, options~) catch {
        err => abort("ciallo-qjs-pack error: \{@debug.to_string(err)}")
      }
      ignore(
        @pack.write_or_check_file(
          path=out_path,
          content=generated.mbt_source,
          check_only~,
        ) catch {
          err => abort("ciallo-qjs-pack error: \{@debug.to_string(err)}")
        },
      )
      if check_only {
        println(
          "ciallo-qjs-pack: up-to-date \{out_path} (\{generated.assets.length()} asset(s))",
        )
      } else {
        println(
          "ciallo-qjs-pack: wrote \{out_path} (\{generated.assets.length()} asset(s))",
        )
      }
    }
    PackEsm(dir~, out_path~, c_out_path~, options~, check_only~) => {
      let generated = @pack.pack_esm_dir(dir~, options~) catch {
        err => abort("ciallo-qjs-pack error: \{@debug.to_string(err)}")
      }
      ignore(
        @pack.write_or_check_file(
          path=out_path,
          content=generated.mbt_source,
          check_only~,
        ) catch {
          err => abort("ciallo-qjs-pack error: \{@debug.to_string(err)}")
        },
      )
      match (c_out_path, generated.c_source) {
        (Some(c_path), Some(c_src)) => {
          ignore(
            @pack.write_or_check_file(path=c_path, content=c_src, check_only~) catch {
              err => abort("ciallo-qjs-pack error: \{@debug.to_string(err)}")
            },
          )
          if check_only {
            println("ciallo-qjs-pack: up-to-date \{c_path}")
          } else {
            println("ciallo-qjs-pack: wrote \{c_path}")
          }
        }
        _ => ()
      }
      if check_only {
        println(
          "ciallo-qjs-pack: up-to-date \{out_path} (entry=\{generated.entry_specifier}, modules=\{generated.module_count}, bytecode=\{generated.total_bytecode_bytes}B)",
        )
      } else {
        println(
          "ciallo-qjs-pack: wrote \{out_path} (entry=\{generated.entry_specifier}, modules=\{generated.module_count}, bytecode=\{generated.total_bytecode_bytes}B)",
        )
      }
    }
  }
}
