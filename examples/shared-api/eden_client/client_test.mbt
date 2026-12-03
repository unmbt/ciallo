///|
priv struct AppTransport {
  app : @core.App
}

///|
impl @runtime.HttpClient for AppTransport with fn send(
  self,
  req : @http.Request,
) -> @http.Response raise @runtime.RuntimeError {
  self.app.fetch(req) catch {
    err => raise @runtime.RuntimeError::IoFailure(err.to_string())
  }
}

///|
async test "generated Eden MoonBit SDK roundtrips CRUD, PATCH tri-state, 204, and SSE against shared-api" {
  @async.pause()
  let app = @shared.build_app()
  let client = @eden_client.EdenClient::EdenClient(
    base_url="http://local.ciallo",
    transport=AppTransport::{ app, },
  )

  let created = client.create_todo(body={
    title: "Verify typed Eden SDK",
    note: Some("initial"),
    priority: Some(@eden_client.Priority::High),
  })
  assert_eq(created.id, "1")
  assert_eq(created.note, @schema.Nullable::Value("initial"))

  let patched = client.patch_todo(id=created.id, body={
    title: None,
    note: Some(@schema.Nullable::Null),
  })
  assert_eq(patched.title, "Verify typed Eden SDK")
  assert_eq(patched.note, @schema.Nullable::Null)

  let stream = client.stream_tokens()
  let tokens : Array[@eden_client.StreamToken] = []
  for ;; {
    match stream.next() {
      Some(tok) => tokens.push(tok)
      None => break
    }
  }
  assert_eq(tokens.length(), 2)
  assert_eq(tokens[0].text, "Ciallo")
  assert_eq(tokens[1].text, "World!")

  client.delete_todo(id=created.id)
}
