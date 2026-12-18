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
  assert_true(
    ts.contains(
      "const problem = await readProblemDetails(typeof resp.clone === \"function\" ? resp.clone() : resp);",
    ),
  )
  assert_true(ts.contains("isSameOrigin"))
  assert_true(ts.contains("mergeHeadersCaseInsensitive"))
  assert_true(ts.contains("if (!k || map.has(k)) continue;"))
  assert_true(ts.contains("export type ApiResult<T>"))
  assert_true(ts.contains("csrfEndpoint?: string;"))
  assert_true(ts.contains("csrfTokenField?: string;"))
  assert_true(ts.contains("setCachedCsrfToken,"))
  assert_true(ts.contains("safe: {"))
  assert_true(ts.contains("Promise<ApiResult<Board>>"))
}

///|
test "generate_eden_ts handles safe Result client, csrfEndpoint dedup, multipart upload, and binary download" {
  let spec : Json = {
    "openapi": "3.1.0",
    "info": { "title": "Files API", "version": "1.0.0" },
    "components": {
      "schemas": {
        "AttachmentDto": {
          "type": "object",
          "properties": { "id": { "type": "string" } },
          "required": ["id"],
        },
      },
    },
    "paths": {
      "/api/v1/tasks/{task_id}/attachments": {
        "post": {
          "operationId": "uploadAttachment",
          "parameters": [
            {
              "name": "task_id",
              "in": "path",
              "required": true,
              "schema": { "type": "string" },
            },
          ],
          "requestBody": {
            "required": true,
            "content": {
              "multipart/form-data": {
                "schema": {
                  "type": "object",
                  "properties": {
                    "file": { "type": "string", "format": "binary" },
                  },
                },
              },
            },
          },
          "responses": {
            "201": {
              "description": "Created",
              "content": {
                "application/json": {
                  "schema": { "$ref": "#/components/schemas/AttachmentDto" },
                },
              },
            },
          },
        },
      },
      "/api/v1/attachments/{attachment_id}/download": {
        "get": {
          "operationId": "downloadAttachment",
          "parameters": [
            {
              "name": "attachment_id",
              "in": "path",
              "required": true,
              "schema": { "type": "string" },
            },
          ],
          "responses": {
            "200": {
              "description": "Binary attachment",
              "content": {
                "application/octet-stream": {
                  "schema": { "type": "string", "format": "binary" },
                },
              },
            },
          },
        },
      },
      "/api/v1/attachments/{attachment_id}": {
        "delete": {
          "operationId": "deleteAttachment",
          "parameters": [
            {
              "name": "attachment_id",
              "in": "path",
              "required": true,
              "schema": { "type": "string" },
            },
          ],
          "responses": { "204": { "description": "No Content" } },
        },
      },
    },
  }
  let ts = @ciallo_gen.generate_eden_ts(spec, with_runtime=true)
  // Multipart upload takes FormData and returns AttachmentDto (and ApiResult<AttachmentDto> on safe)
  assert_true(
    ts.contains(
      "async uploadAttachment(input: { params: { taskId: string }; body: FormData }, requestOptions?: RequestOptions): Promise<AttachmentDto>",
    ),
  )
  assert_true(
    ts.contains(
      "async uploadAttachment(input: { params: { taskId: string }; body: FormData }, requestOptions?: RequestOptions): Promise<ApiResult<AttachmentDto>>",
    ),
  )
  // Binary download returns Response directly (no resp.json()) and ApiResult<Response> on safe
  assert_true(
    ts.contains(
      "async downloadAttachment(input: { params: { attachmentId: string } }, requestOptions?: RequestOptions): Promise<Response>",
    ),
  )
  assert_true(
    ts.contains(
      "async downloadAttachment(input: { params: { attachmentId: string } }, requestOptions?: RequestOptions): Promise<ApiResult<Response>>",
    ),
  )
  // 204 void returns Promise<void> and Promise<ApiResult<void>>
  assert_true(
    ts.contains(
      "async deleteAttachment(input: { params: { attachmentId: string } }, requestOptions?: RequestOptions): Promise<void>",
    ),
  )
  assert_true(
    ts.contains(
      "async deleteAttachment(input: { params: { attachmentId: string } }, requestOptions?: RequestOptions): Promise<ApiResult<void>>",
    ),
  )
  // CSRF auto-fetch & concurrent deduplication
  assert_true(ts.contains("if (csrfInflight) return csrfInflight;"))
  assert_true(ts.contains("csrfInflight = null;"))
  assert_true(ts.contains("function setCachedCsrfToken(token: string | null)"))
  // Lean mode omits ApiResult & safe namespace while still supporting FormData & Response
  let lean = @ciallo_gen.generate_eden_ts(spec)
  assert_false(lean.contains("ApiResult"))
  assert_false(lean.contains("csrfInflight"))
  assert_true(lean.contains("body: FormData"))
  assert_true(lean.contains("Promise<Response>"))
}

///|
test "generate_eden_ts disambiguates reserved keys, guards stale CSRF cache writes, and wraps JSON parse errors" {
  let spec : Json = {
    "openapi": "3.1.0",
    "info": { "title": "Edge API", "version": "1.0.0" },
    "paths": {
      "/safe": {
        "get": {
          "operationId": "safe",
          "responses": {
            "200": {
              "description": "OK",
              "content": {
                "application/json": { "schema": { "type": "string" } },
              },
            },
          },
        },
      },
      "/text": {
        "post": {
          "operationId": "postText",
          "requestBody": {
            "required": true,
            "content": { "text/plain": { "schema": { "type": "string" } } },
          },
          "responses": { "204": { "description": "No Content" } },
        },
      },
      "/raw-json": {
        "post": {
          "operationId": "postRawJson",
          "requestBody": {
            "required": true,
            "content": { "application/json": {} },
          },
          "responses": { "204": { "description": "No Content" } },
        },
      },
    },
  }
  let ts = @ciallo_gen.generate_eden_ts(spec, with_runtime=true)
  assert_true(ts.contains("async safeOp("))
  assert_true(ts.contains("readJsonOrThrow"))
  assert_true(ts.contains("INVALID_JSON_RESPONSE"))
  assert_true(ts.contains("let csrfCacheGen = 0;"))
  assert_true(ts.contains("if (token && gen === csrfCacheGen)"))
  assert_true(
    ts.contains("if (options.csrfEndpoint.startsWith(\"//\")) return null;"),
  )
  assert_true(ts.contains("body: string"))
  assert_true(ts.contains("\"text/plain; charset=utf-8\""))
  assert_true(ts.contains("body: unknown"))
}

///|
test "generate_eden_ts exposes client.raw, problem helpers, content-disposition parser, and reserves raw key" {
  let spec : Json = {
    "openapi": "3.1.0",
    "info": { "title": "Raw API", "version": "1.0.0" },
    "paths": {
      "/raw": {
        "get": {
          "operationId": "raw",
          "responses": { "204": { "description": "No Content" } },
        },
      },
    },
  }
  let ts = @ciallo_gen.generate_eden_ts(spec, with_runtime=true)
  assert_true(
    ts.contains("export interface RawRequestInit extends RequestOptions"),
  )
  assert_true(
    ts.contains(
      "export function extractProblemDetails(input: unknown): ProblemDetails | null",
    ),
  )
  assert_true(
    ts.contains(
      "export function extractProblemMessage(input: unknown, fallback = \"Request failed\"): string",
    ),
  )
  assert_true(
    ts.contains(
      "export function parseContentDispositionFilename(headerValue: string | null | undefined): string | null",
    ),
  )
  assert_true(
    ts.contains(
      "function raw(method: string, path: string, init?: RawRequestInit): Promise<Response>",
    ),
  )
  assert_true(ts.contains("    setCachedCsrfToken,\n    raw,\n    ...ops,\n"))
  assert_true(ts.contains("async rawOp("))
  assert_true(ts.contains("duplex = \"half\""))
  assert_true(ts.contains("url.includes(\"?\") ? \"&\" : \"?\""))

  let lean = @ciallo_gen.generate_eden_ts(spec)
  assert_false(lean.contains("RawRequestInit"))
  assert_false(lean.contains("extractProblemDetails"))
  assert_false(lean.contains("extractProblemMessage"))
  assert_false(lean.contains("parseContentDispositionFilename"))
  assert_true(lean.contains("async raw("))
}
