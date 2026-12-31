///|
test "Secret[T] always redacts in Show, Debug, and ToJson while expose returns plaintext" {
  let sec = @ciallo_config.Secret::Secret("super-secret-jwt-key")
  assert_eq(sec.to_string(), "[REDACTED]")
  assert_eq(sec.to_json().stringify(), "\"[REDACTED]\"")
  debug_inspect(sec, content="\"[REDACTED]\"")
  assert_eq(sec.expose(), "super-secret-jwt-key")
  assert_true(sec == @ciallo_config.Secret::Secret("super-secret-jwt-key"))
  assert_false(sec == @ciallo_config.Secret::Secret("other-key"))
}

///|
test "ConfigLoader layered precedence and Fail-Fast SchemaNode validation" {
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
          "api_key",
          @schema.SchemaNode::string(),
        ),
      ]),
    ),
  ])
  let env_vars : Map[String, String] = Map([
    ("APP_PORT", "9090"),
    ("APP_DEBUG", "true"),
    ("APP_DB__API_KEY", "sk-live-12345"),
  ])
  let cfg = @ciallo_config.ConfigLoader::ConfigLoader()
    .with_defaults(
      Json::object(
        Map([
          ("host", Json::string("127.0.0.1")),
          ("port", Json::number(3000.0)),
          ("debug", Json::boolean(false)),
        ]),
      ),
    )
    .with_toml(
      (
        #|host = "0.0.0.0"
        #|port = 8080
        #|
        #|[db]
        #|url = "postgres://localhost/app"
      ),
    )
    .with_env_vars(env_vars, prefix="APP_")
    .with_binding_json(
      Json::object(Map([("host", Json::string("edge.workers.dev"))])),
    )
    .load_json(schema)
  match cfg {
    Object(m) => {
      assert_eq(m.get("host"), Some(Json::string("edge.workers.dev")))
      assert_eq(m.get("port"), Some(Json::number(9090.0)))
      assert_eq(m.get("debug"), Some(Json::boolean(true)))
    }
    _ => fail("expected config object")
  }

  // Redacted snapshot masks db.api_key
  let redacted = @ciallo_config.redact_config_json(cfg)
  assert_false(redacted.stringify().contains("sk-live-12345"))
  assert_true(redacted.stringify().contains("[REDACTED]"))

  // Missing required field triggers Fail-Fast ValidationFailed
  let mut failed = false
  ignore(@ciallo_config.ConfigLoader::ConfigLoader().load_json(schema)) catch {
    @ciallo_config.ConfigError::ValidationFailed(issues~) =>
      failed = !issues.is_empty()
    _ => ()
  }
  assert_true(failed)
}

///|
test "TASK-01: coerce_env_json trims scalars, handles blank optional/nullable env strings, and splits CSV arrays only for env/dotenv" {
  let schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "port",
      @schema.SchemaNode::integer(min=1L, max=65535L),
    ),
    @schema.ObjectField::ObjectField("debug", @schema.SchemaNode::boolean()),
    @schema.ObjectField::ObjectField("ratio", @schema.SchemaNode::number()),
    @schema.ObjectField::ObjectField(
      "origins",
      @schema.SchemaNode::array(@schema.SchemaNode::string()),
    ),
    @schema.ObjectField::ObjectField(
      "opt_port",
      @schema.SchemaNode::integer(min=1L, max=65535L),
      required=false,
    ),
    @schema.ObjectField::ObjectField(
      "opt_name",
      @schema.SchemaNode::string(min_len=1),
      required=false,
    ),
    @schema.ObjectField::ObjectField(
      "nullable_tag",
      @schema.SchemaNode::nullable(@schema.SchemaNode::string(min_len=1)),
    ),
    @schema.ObjectField::ObjectField(
      "req_name",
      @schema.SchemaNode::string(min_len=1),
    ),
  ])
  let cfg = @ciallo_config.ConfigLoader::ConfigLoader()
    .with_dotenv(
      (
        #|APP_PORT=" 8080 "
        #|APP_DEBUG=" TRUE "
        #|APP_RATIO=" 0.75 "
        #|APP_ORIGINS="http://a, http://b , , https://c"
        #|APP_OPT_PORT=
        #|APP_OPT_NAME="   "
        #|APP_NULLABLE_TAG=
        #|APP_REQ_NAME=ciallo
      ),
      prefix="APP_",
    )
    .load_json(schema)
  match cfg {
    Object(m) => {
      assert_eq(m.get("port"), Some(Json::number(8080.0)))
      assert_eq(m.get("debug"), Some(Json::boolean(true)))
      assert_eq(m.get("ratio"), Some(Json::number(0.75)))
      assert_eq(
        m.get("origins"),
        Some(
          Json::array([
            Json::string("http://a"),
            Json::string("http://b"),
            Json::string("https://c"),
          ]),
        ),
      )
      assert_eq(m.get("opt_port"), None)
      assert_eq(m.get("opt_name"), None)
      assert_eq(m.get("nullable_tag"), Some(Json::null()))
      assert_eq(m.get("req_name"), Some(Json::string("ciallo")))
    }
    _ => fail("expected config object")
  }

  // Required non-empty String remains rejected on blank env value
  let mut req_failed = false
  ignore(
    @ciallo_config.ConfigLoader::ConfigLoader()
    .with_env_vars(
      Map([
        ("APP_PORT", "8080"),
        ("APP_DEBUG", "false"),
        ("APP_RATIO", "1.0"),
        ("APP_ORIGINS", ""),
        ("APP_NULLABLE_TAG", ""),
        ("APP_REQ_NAME", ""),
      ]),
      prefix="APP_",
    )
    .load_json(schema),
  ) catch {
    @ciallo_config.ConfigError::ValidationFailed(_) => req_failed = true
    _ => ()
  }
  assert_true(req_failed)

  // Non-env JSON string is NOT split as CSV for Array(String)
  let arr_schema = @schema.SchemaNode::object([
    @schema.ObjectField::ObjectField(
      "origins",
      @schema.SchemaNode::array(@schema.SchemaNode::string()),
    ),
  ])
  let mut json_csv_failed = false
  ignore(
    @ciallo_config.ConfigLoader::ConfigLoader()
    .with_json("{\"origins\":\"http://a,http://b\"}")
    .load_json(arr_schema),
  ) catch {
    @ciallo_config.ConfigError::ValidationFailed(_) => json_csv_failed = true
    _ => ()
  }
  assert_true(json_csv_failed)

  // Empty env CSV for required Array(String) yields []
  let empty_csv = @ciallo_config.ConfigLoader::ConfigLoader()
    .with_env_vars(Map([("APP_ORIGINS", " , ")]), prefix="APP_")
    .load_json(arr_schema)
  match empty_csv {
    Object(m) => assert_eq(m.get("origins"), Some(Json::array([])))
    _ => fail("expected config object")
  }
}

///|
test "parse_toml strips leading UTF-8 BOM from Windows editors" {
  let toml = "\u{FEFF}[daemon]\nhost = \"127.0.0.1\"\nport = 8080\n"
  let parsed = @ciallo_config.parse_toml(toml[:])
  match parsed {
    Object(root) =>
      match root.get("daemon") {
        Some(Object(d)) => {
          assert_eq(d.get("host"), Some(Json::string("127.0.0.1")))
          assert_eq(d.get("port"), Some(Json::number(8080.0)))
        }
        _ => fail("expected [daemon] table")
      }
    _ => fail("expected root object")
  }
}
