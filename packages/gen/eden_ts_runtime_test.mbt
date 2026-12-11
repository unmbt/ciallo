///|
test "generate_eden_ts with_runtime=false preserves lean pure output without runtime helpers" {
  let spec : Json = {
    "openapi": "3.1.0",
    "info": { "title": "Minimal API", "version": "1.0.0" },
    "paths": {
      "/api/health": {
        "get": {
          "operationId": "get_health",
          "responses": {
            "200": {
              "description": "OK",
              "content": {
                "application/json": {
                  "schema": {
                    "type": "object",
                    "properties": { "ok": { "type": "boolean" } },
                    "required": ["ok"],
                  },
                },
              },
            },
          },
        },
      },
    },
  }
  let lean = @ciallo_gen.generate_eden_ts(spec)
  assert_true(!lean.contains("isProblemDetails"))
  assert_true(!lean.contains("createSsrFetch"))
  assert_true(!lean.contains("createCialloClient"))
  assert_true(!lean.contains("readBrowserCookie"))
  assert_true(
    lean.contains("export function createClient(options: ClientOptions)"),
  )
}

///|
test "generate_eden_ts with_runtime=true emits RFC 9457 guards, CSRF, hooks, createCialloClient, and createSsrFetch" {
  let spec : Json = {
    "openapi": "3.1.0",
    "info": { "title": "Board API", "version": "1.0.0" },
    "components": {
      "schemas": {
        "Board": {
          "type": "object",
          "properties": {
            "id": { "type": "string" },
            "name": { "type": "string" },
          },
          "required": ["id", "name"],
        },
      },
    },
    "paths": {
      "/api/v1/boards": {
        "post": {
          "operationId": "create_board",
          "requestBody": {
            "required": true,
            "content": {
              "application/json": {
                "schema": {
                  "type": "object",
                  "properties": { "name": { "type": "string" } },
                  "required": ["name"],
                },
              },
            },
          },
          "responses": {
            "201": {
              "description": "Created",
              "content": {
                "application/json": {
                  "schema": { "$ref": "#/components/schemas/Board" },
                },
              },
            },
          },
        },
      },
    },
  }
  let ts = @ciallo_gen.generate_eden_ts(spec, with_runtime=true)
  assert_true(
    ts.contains(
      "export function isProblemDetails(value: unknown): value is ProblemDetails",
    ),
  )
  assert_true(
    ts.contains(
      "export function parseProblemDetails(value: unknown): ProblemDetails | null",
    ),
  )
  assert_true(
    ts.contains(
      "export async function readProblemDetails(resp: Response): Promise<ProblemDetails | null>",
    ),
  )
  assert_true(
    ts.contains(
      "export function isCialloHttpError(err: unknown): err is CialloHttpError",
    ),
  )
  assert_true(
    ts.contains(
      "export function readBrowserCookie(names: readonly string[], cookieSource?: string): string | null",
    ),
  )
  assert_true(ts.contains("export interface SsrFetchOptions"))
  assert_true(
    ts.contains(
      "export function createSsrFetch(options: SsrFetchOptions = {}): typeof globalThis.fetch",
    ),
  )
  assert_true(ts.contains("http://ciallo.internal"))
  assert_true(ts.contains("csrfCookieNames?: readonly string[];"))
  assert_true(ts.contains("csrfHeaderName?: string;"))
  assert_true(ts.contains("onRequest?: RequestHook;"))
  assert_true(ts.contains("onResponse?: ResponseHook;"))
  assert_true(ts.contains("credentials?: RequestCredentials;"))
  assert_true(ts.contains("export const createCialloClient = createClient;"))
  assert_true(ts.contains("async createBoard("))
  assert_true(ts.contains("const problem = await readProblemDetails(resp);"))
  assert_true(ts.contains("isSameOrigin"))
  assert_true(ts.contains("mergeHeadersCaseInsensitive"))
  assert_true(ts.contains("if (!k || map.has(k)) continue;"))
}
