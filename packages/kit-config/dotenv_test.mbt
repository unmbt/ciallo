///|
test "parse_dotenv parses comments, blank lines, export prefix, quotes, escapes, equals in values, and unicode" {
  let content =
    #|\u{FEFF}# Top comment
    #|
    #|   # Indented comment
    #|PLAIN=hello
    #|SPACED_KEY =  trimmed value   # inline comment
    #|export EXPORTED_KEY=from_export
    #|export   MULTI_SPACE_EXPORT="quoted export" # trailing comment
    #|export_dir=/var/data
    #|DATABASE_URL=mysql://demo:p=ss==word@127.0.0.1:3306/demo?charset=utf8mb4&parseTime=true
    #|BASE64_TOKEN=YWJjZGVm==
    #|URL_FRAGMENT=https://example.com/docs#section-1
    #|EMPTY_VAL=
    #|EMPTY_WITH_COMMENT= # nothing here
    #|COMMENT_ONLY_VAL=# treated as comment
    #|SINGLE_LITERAL='line1\nline2 # not comment' # comment after single quote
    #|DOUBLE_ESCAPED="hello\nworld\t\"quoted\" \\ \$ \' # keep" # comment after double quote
    #|UNICODE_TITLE="你好世界🚀"
    #|DUPLICATE=first
    #|DUPLICATE=second
    #|
  // Prepend actual UTF-8 BOM + mix CRLF and multiline quoted entries
  let with_bom = "\u{FEFF}" +
    content[8:].to_owned() +
    "CRLF_KEY=crlf_val\r\n" +
    "MULTI_DOUBLE=\"alpha\r\nbeta\"\r\n" +
    "MULTI_SINGLE='one\ntwo'\n"
  let parsed = @ciallo_config.parse_dotenv(with_bom)
  assert_eq(parsed.get("PLAIN"), Some("hello"))
  assert_eq(parsed.get("SPACED_KEY"), Some("trimmed value"))
  assert_eq(parsed.get("EXPORTED_KEY"), Some("from_export"))
  assert_eq(parsed.get("MULTI_SPACE_EXPORT"), Some("quoted export"))
  assert_eq(parsed.get("export_dir"), Some("/var/data"))
  assert_eq(
    parsed.get("DATABASE_URL"),
    Some(
      "mysql://demo:p=ss==word@127.0.0.1:3306/demo?charset=utf8mb4&parseTime=true",
    ),
  )
  assert_eq(parsed.get("BASE64_TOKEN"), Some("YWJjZGVm=="))
  assert_eq(
    parsed.get("URL_FRAGMENT"),
    Some("https://example.com/docs#section-1"),
  )
  assert_eq(parsed.get("EMPTY_VAL"), Some(""))
  assert_eq(parsed.get("EMPTY_WITH_COMMENT"), Some(""))
  assert_eq(parsed.get("COMMENT_ONLY_VAL"), Some(""))
  assert_eq(parsed.get("SINGLE_LITERAL"), Some("line1\\nline2 # not comment"))
  assert_eq(
    parsed.get("DOUBLE_ESCAPED"),
    Some("hello\nworld\t\"quoted\" \\ $ ' # keep"),
  )
  assert_eq(parsed.get("UNICODE_TITLE"), Some("你好世界🚀"))
  assert_eq(parsed.get("DUPLICATE"), Some("second"))
  assert_eq(parsed.get("CRLF_KEY"), Some("crlf_val"))
  assert_eq(parsed.get("MULTI_DOUBLE"), Some("alpha\nbeta"))
  assert_eq(parsed.get("MULTI_SINGLE"), Some("one\ntwo"))
}

///|
test "parse_dotenv rejects malformed lines, invalid keys, and unterminated or trailing-garbage quotes" {
  let bad_inputs : Array[String] = [
    "NO_EQUALS_LINE", "=missing_key", "BAD KEY=value", "123INVALID=value", "UNTERM_DOUBLE=\"abc",
    "UNTERM_SINGLE='abc", "TRAILING_DOUBLE=\"abc\" extra", "TRAILING_SINGLE='abc' extra",
  ]
  for raw in bad_inputs {
    let mut got_parse_err = false
    ignore(@ciallo_config.parse_dotenv(raw)) catch {
      @ciallo_config.ConfigError::ParseError(source~, ..) =>
        got_parse_err = source == "dotenv"
      _ => ()
    }
    assert_true(got_parse_err)
  }
}

///|
test "ConfigLoader::with_dotenv applies prefix, nested __ keys, and keeps env vars higher precedence regardless of call order" {
  let schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField("host", @schema.SchemaNode::string()),
    @schema.ObjectField::ObjectField(
      "port",
      @schema.SchemaNode::integer(min=1L, max=65535L),
    ),
    @schema.ObjectField::ObjectField("debug", @schema.SchemaNode::boolean()),
    @schema.ObjectField::ObjectField(
      "db",
      @schema.SchemaNode::object([
        @schema.ObjectField::ObjectField("url", @schema.SchemaNode::string()),
        @schema.ObjectField::ObjectField(
          "pool_size",
          @schema.SchemaNode::integer(min=1L, max=100L),
        ),
      ]),
    ),
  ])
  let dotenv_text =
    #|# Local development .env
    #|export APP_HOST="0.0.0.0"
    #|APP_PORT=8080
    #|APP_DEBUG=true
    #|APP_DB__URL="mysql://demo:123456@127.0.0.1:3306/demo?parseTime=true"
    #|APP_DB__POOL_SIZE=16
    #|UNRELATED_KEY=ignored
  let proc_env : Map[String, String] = Map([
    ("APP_PORT", "9090"),
    ("APP_DEBUG", "false"),
  ])
  let defaults = Json::object(
    Map([
      ("host", Json::string("127.0.0.1")),
      ("port", Json::number(3000.0)),
      ("debug", Json::boolean(false)),
      (
        "db",
        Json::object(
          Map([
            ("url", Json::string("sqlite://:memory:")),
            ("pool_size", Json::number(4.0)),
          ]),
        ),
      ),
    ]),
  )

  // Order 1: defaults -> dotenv -> env vars (standard order)
  let cfg1 = @ciallo_config.ConfigLoader::ConfigLoader()
    .with_defaults(defaults)
    .with_dotenv(dotenv_text, prefix="APP_")
    .with_env_vars(proc_env, prefix="APP_")
    .load_json(schema)
  match cfg1 {
    Object(m) => {
      assert_eq(m.get("host"), Some(Json::string("0.0.0.0")))
      assert_eq(m.get("port"), Some(Json::number(9090.0)))
      assert_eq(m.get("debug"), Some(Json::boolean(false)))
      match m.get("db") {
        Some(Object(db)) => {
          assert_eq(
            db.get("url"),
            Some(
              Json::string(
                "mysql://demo:123456@127.0.0.1:3306/demo?parseTime=true",
              ),
            ),
          )
          assert_eq(db.get("pool_size"), Some(Json::number(16.0)))
        }
        _ => fail("expected db object")
      }
    }
    _ => fail("expected root object")
  }

  // Order 2: defaults -> env vars -> dotenv (env vars MUST STILL take higher precedence!)
  let cfg2 = @ciallo_config.ConfigLoader::ConfigLoader()
    .with_defaults(defaults)
    .with_env_vars(proc_env, prefix="APP_")
    .with_dotenv(dotenv_text, prefix="APP_")
    .load_json(schema)
  assert_eq(cfg2, cfg1)

  // Order 3: multiple dotenv layers (.env then .env.local) still keep env vars highest
  let dotenv_local =
    #|APP_HOST=127.0.0.2
    #|APP_PORT=7070
  let cfg3 = @ciallo_config.ConfigLoader::ConfigLoader()
    .with_defaults(defaults)
    .with_env_vars(proc_env, prefix="APP_")
    .with_dotenv(dotenv_text, prefix="APP_")
    .with_dotenv(dotenv_local, prefix="APP_")
    .load_json(schema)
  match cfg3 {
    Object(m) => {
      // .env.local overrides .env for APP_HOST
      assert_eq(m.get("host"), Some(Json::string("127.0.0.2")))
      // process env STILL overrides both .env and .env.local for APP_PORT
      assert_eq(m.get("port"), Some(Json::number(9090.0)))
    }
    _ => fail("expected root object")
  }
}
