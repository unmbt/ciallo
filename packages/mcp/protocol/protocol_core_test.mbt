///|
test "4-target (including wasm-gc) pure MCP protocol core: UriTemplate, RequestStateCodec, Origin/Host, SEP-2106, SubscriptionFilter" {
  // 1. RFC 6570 UriTemplate adjacent expressions & %XX preservation
  let tpl = @mcp_protocol.UriTemplate::parse("file:///{id}{?format}")
  let m1 = tpl.match_uri("file:///report-42?format=json").unwrap()
  assert_eq(m1.get("id"), Some("report-42"))
  assert_eq(m1.get("format"), Some("json"))
  let m2 = tpl.match_uri("file:///report-42").unwrap()
  assert_eq(m2.get("id"), Some("report-42"))
  assert_eq(m2.get("format"), None)

  let reserved_tpl = @mcp_protocol.UriTemplate::parse("file:///{+path}")
  assert_eq(
    reserved_tpl.expand(Map([("path", "docs/my%20file.md")])),
    "file:///docs/my%20file.md",
  )

  // 2. RequestStateCodec HMAC-SHA256 mint/verify/expire/bind
  let codec = @mcp_protocol.RequestStateCodec::from_secret(
    secret="0123456789abcdef0123456789abcdef",
    ttl_seconds=60L,
    has_bind=true,
  )
  let tok = codec.mint(
    Json::object(Map([("step", Json::number(1.0))])),
    now_seconds=1000L,
    bind_value="user:alice",
  )
  let decoded = codec.verify(tok, now_seconds=1030L, bind_value="user:alice")
  assert_eq(decoded, Json::object(Map([("step", Json::number(1.0))])))
  let expired_ok = try {
    ignore(codec.verify(tok, now_seconds=2000L, bind_value="user:alice"))
    false
  } catch {
    @mcp_protocol.RequestStateError::Expired => true
    _ => false
  }
  assert_true(expired_ok)

  // 3. Protocol date validation & Origin/Host DNS rebinding protection
  assert_true(@mcp_protocol.is_modern_protocol_version("2026-07-28"))
  assert_false(@mcp_protocol.is_modern_protocol_version("foo"))
  assert_false(@mcp_protocol.is_modern_protocol_version("2026-13-01"))
  let localhost = @mcp_protocol.localhost_allowed_origins()
  assert_eq(
    @mcp_protocol.validate_origin_header(
      Some("http://localhost:8080"),
      localhost,
    ),
    None,
  )
  assert_true(
    @mcp_protocol.validate_origin_header(Some("file://localhost"), localhost)
    is Some(_),
  )
  assert_true(
    @mcp_protocol.validate_origin_header(
      Some("http://localhost/path?q=1"),
      localhost,
    )
    is Some(_),
  )

  // 4. SEP-2106 union outputSchema & CallToolResult legacy projection
  let union_schema = Json::object(
    Map([
      (
        "anyOf",
        Json::array([
          Json::object(Map([("type", Json::string("object"))])),
          Json::object(Map([("type", Json::string("string"))])),
        ]),
      ),
    ]),
  )
  let wrapped_schema = @mcp_protocol.wrap_output_schema_for_legacy(union_schema)
  assert_true(wrapped_schema.stringify().contains("\"properties\":{\"result\""))
  let res = @mcp_protocol.CallToolResult::CallToolResult(
    [@mcp_protocol.ContentBlock::text("ok")],
    structured_content=Json::object(Map([("a", Json::number(1.0))])),
  )
  let leg_json = res.to_json_for_era(
    is_modern=false,
    output_schema=union_schema,
  )
  assert_true(leg_json.stringify().contains("\"result\":{\"a\":1}"))

  // 5. SEP-1865 SubscriptionFilter narrowing
  let caps = Json::object(
    Map([("tools", Json::object(Map([("listChanged", Json::boolean(true))])))]),
  )
  let req_filter = @mcp_protocol.SubscriptionFilter::SubscriptionFilter(
    tools_list_changed=true,
    prompts_list_changed=true,
  )
  let honored = @mcp_protocol.honored_subscription_filter(req_filter, caps)
  assert_true(honored.tools_list_changed)
  assert_false(honored.prompts_list_changed)
}

///|
test "flatten_portable_schema inlines $defs, flattens nullable anyOf, merges allOf, and strips vendor keys" {
  let raw = Json::object(
    Map([
      ("type", Json::string("object")),
      ("x-ciallo-schema-id", Json::string("MemContextInput")),
      (
        "$defs",
        Json::object(
          Map([
            (
              "LinkItem",
              Json::object(
                Map([
                  ("type", Json::string("object")),
                  (
                    "properties",
                    Json::object(
                      Map([
                        (
                          "rel",
                          Json::object(Map([("type", Json::string("string"))])),
                        ),
                        (
                          "target",
                          Json::object(Map([("type", Json::string("string"))])),
                        ),
                      ]),
                    ),
                  ),
                  (
                    "required",
                    Json::array([Json::string("rel"), Json::string("target")]),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
      (
        "properties",
        Json::object(
          Map([
            (
              "scope",
              Json::object(
                Map([
                  ("description", Json::string("Optional path prefix")),
                  (
                    "anyOf",
                    Json::array([
                      Json::object(Map([("type", Json::string("string"))])),
                      Json::object(Map([("type", Json::string("null"))])),
                    ]),
                  ),
                ]),
              ),
            ),
            (
              "links",
              Json::object(
                Map([
                  ("type", Json::string("array")),
                  (
                    "items",
                    Json::object(
                      Map([("$ref", Json::string("#/$defs/LinkItem"))]),
                    ),
                  ),
                ]),
              ),
            ),
            (
              "merged",
              Json::object(
                Map([
                  (
                    "allOf",
                    Json::array([
                      Json::object(
                        Map([
                          ("type", Json::string("object")),
                          (
                            "properties",
                            Json::object(
                              Map([
                                (
                                  "a",
                                  Json::object(
                                    Map([("type", Json::string("string"))]),
                                  ),
                                ),
                              ]),
                            ),
                          ),
                          ("required", Json::array([Json::string("a")])),
                        ]),
                      ),
                      Json::object(
                        Map([
                          ("type", Json::string("object")),
                          (
                            "properties",
                            Json::object(
                              Map([
                                (
                                  "b",
                                  Json::object(
                                    Map([("type", Json::string("integer"))]),
                                  ),
                                ),
                              ]),
                            ),
                          ),
                        ]),
                      ),
                    ]),
                  ),
                ]),
              ),
            ),
          ]),
        ),
      ),
      ("required", Json::array([Json::string("merged")])),
    ]),
  )
  let flat = @mcp_protocol.flatten_portable_schema(raw)
  let s = flat.stringify()
  assert_false(s.contains("$defs"))
  assert_false(s.contains("$ref"))
  assert_false(s.contains("anyOf"))
  assert_false(s.contains("allOf"))
  assert_false(s.contains("x-ciallo-schema-id"))
  assert_true(s.contains("\"description\":\"Optional path prefix\""))
  assert_true(s.contains("\"rel\":{\"type\":\"string\"}"))
  // Verify flattened schema validates concrete tool arguments cleanly
  let valid_args : Map[String, Json] = Map([
    ("scope", Json::string("mem://~/memories")),
    (
      "links",
      Json::array([
        Json::object(
          Map([
            ("rel", Json::string("fixes")),
            ("target", Json::string("mem://~/memories/a.md")),
          ]),
        ),
      ]),
    ),
    (
      "merged",
      Json::object(Map([("a", Json::string("ok")), ("b", Json::number(2.0))])),
    ),
  ])
  assert_eq(@mcp_protocol.validate_tool_arguments(valid_args, flat), None)
}
