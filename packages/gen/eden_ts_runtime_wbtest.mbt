///|
test "eden_ts runtime resources keep byte-exact layout after extraction" {
  let helpers = eden_ts_stream_helpers()
  assert_eq(helpers.length(), 2557)
  assert_true(
    helpers.has_prefix(
      "export async function* parseSseStream<T>(resp: Response): AsyncGenerator<T> {",
    ),
  )
  assert_true(helpers.contains("export async function* parseNdjsonStream<T>"))
  assert_true(helpers.has_suffix("}\n\n"))

  let prologue = eden_ts_runtime_prologue()
  assert_eq(prologue.length(), 15541)
  assert_true(prologue.has_prefix("export interface RequestContext {"))
  assert_true(prologue.contains("export interface RequestContext {\n"))
  assert_true(prologue.contains("\n\n"))
  assert_true(
    prologue.contains("export function createClient(options: ClientOptions)"),
  )
  assert_true(prologue.has_suffix("  }\n"))
}
