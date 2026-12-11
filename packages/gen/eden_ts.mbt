///|
fn ts_ident(raw : String) -> String {
  let sb = StringBuilder()
  let mut capitalize_next = true
  for ch in raw {
    let c = ch.to_int()
    let is_alnum = (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57)
    if is_alnum {
      if capitalize_next && c >= 97 && c <= 122 {
        sb.write_char((c - 32).unsafe_to_char())
      } else {
        sb.write_char(ch)
      }
      capitalize_next = false
    } else {
      capitalize_next = true
    }
  }
  let res = sb.to_string()
  if res.is_empty() {
    "Unnamed"
  } else if starts_with_ascii_digit(res) {
    "T\{res}"
  } else {
    res
  }
}

///|
/// Converts arbitrary OpenAPI operationId / parameter names (including hyphens like `x-request-id`)
/// into valid camelCase TypeScript identifiers.
fn ts_method_name(op_id : String) -> String {
  let sb = StringBuilder()
  let mut cap = false
  let mut first = true
  for ch in op_id {
    let c = ch.to_int()
    let is_alnum = (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      (c >= 48 && c <= 57)
    if !is_alnum {
      if !first {
        cap = true
      }
    } else if first {
      if c >= 48 && c <= 57 {
        sb.write_char('_')
      }
      if c >= 65 && c <= 90 {
        sb.write_char((c + 32).unsafe_to_char())
      } else {
        sb.write_char(ch)
      }
      first = false
      cap = false
    } else if cap {
      if c >= 97 && c <= 122 {
        sb.write_char((c - 32).unsafe_to_char())
      } else {
        sb.write_char(ch)
      }
      cap = false
    } else {
      sb.write_char(ch)
    }
  }
  let out = sb.to_string()
  if out.is_empty() {
    "call"
  } else {
    out
  }
}

///|
fn oa_schema_to_ts(schema : Json) -> String {
  match schema {
    Object(map) => {
      match map.get("$ref") {
        Some(String(r)) =>
          if r.has_prefix("#/components/schemas/") {
            return ts_ident(r[21:].to_owned())
          } else {
            return "unknown"
          }
        _ => ()
      }
      match map.get("allOf") {
        Some(Array(members)) => {
          if members.is_empty() {
            return "unknown"
          }
          let parts = members.map(m => oa_schema_to_ts(m))
          let joined = parts.join(" & ")
          return "(\{joined})"
        }
        _ => ()
      }
      match map.get("oneOf") {
        Some(Array(variants)) => {
          if variants.is_empty() {
            return "never"
          }
          let parts = variants.map(v => oa_schema_to_ts(v))
          let joined = parts.join(" | ")
          return "(\{joined})"
        }
        _ => ()
      }
      match map.get("anyOf") {
        Some(Array(variants)) => {
          if variants.is_empty() {
            return "never"
          }
          let parts = variants.map(v => oa_schema_to_ts(v))
          let joined = parts.join(" | ")
          return "(\{joined})"
        }
        _ => ()
      }
      match map.get("const") {
        Some(String(s)) => return "\"\{escape_mbt_string(s)}\""
        _ => ()
      }
      match map.get("enum") {
        Some(Array(vals)) => {
          let lits : Array[String] = []
          for v in vals {
            match v {
              String(s) => lits.push("\"\{escape_mbt_string(s)}\"")
              _ => ()
            }
          }
          if !lits.is_empty() {
            return lits.join(" | ")
          }
        }
        _ => ()
      }
      match map.get("type") {
        Some(String("null")) => "null"
        Some(String("boolean")) => "boolean"
        Some(String("integer")) | Some(String("number")) => "number"
        Some(String("string")) => "string"
        Some(String("array")) =>
          match map.get("items") {
            Some(items) => "Array<\{oa_schema_to_ts(items)}>"
            None => "Array<unknown>"
          }
        Some(String("object")) =>
          match map.get("properties") {
            Some(Object(props)) => {
              let req_set : Map[String, Bool] = Map([])
              match map.get("required") {
                Some(Array(reqs)) =>
                  for r in reqs {
                    match r {
                      String(rk) => req_set[rk] = true
                      _ => ()
                    }
                  }
                _ => ()
              }
              let lines : Array[String] = []
              props.each((k, v) => {
                let opt = if req_set.contains(k) { "" } else { "?" }
                let vty = oa_schema_to_ts(v)
                lines.push("  \"\{escape_mbt_string(k)}\"\{opt}: \{vty};")
              })
              if lines.is_empty() {
                "Record<string, never>"
              } else {
                let body = lines.join("\n")
                "{\n\{body}\n}"
              }
            }
            _ =>
              match map.get("additionalProperties") {
                Some(Object(ap)) =>
                  "Record<string, \{oa_schema_to_ts(Json::object(ap))}>"
                _ => "Record<string, unknown>"
              }
          }
        _ => "unknown"
      }
    }
    _ => "unknown"
  }
}

///|
pub fn generate_eden_ts(
  openapi_json : Json,
  with_runtime~ : Bool = false,
) -> String raise GenError {
  guard openapi_json is Object(root) else {
    raise GenError::InvalidOpenApi("OpenAPI root must be a JSON object")
  }
  let sb = StringBuilder()
  sb.write_string("// Generated by unmbt/ciallo-gen eden; DO NOT EDIT.\n")
  sb.write_string("/* eslint-disable */\n\n")
  sb.write_string(
    "export interface ProblemDetails {\n  type: string;\n  title: string;\n  status: number;\n  detail: string;\n  instance?: string;\n  code: string;\n  trace_id?: string;\n  errors?: Array<{ path: string; message: string; expected: string }>;\n  source_loc?: string;\n  [key: string]: unknown;\n}\n\n",
  )
  sb.write_string(
    "export class CialloHttpError extends Error {\n  readonly status: number;\n  readonly problem: ProblemDetails | null;\n  constructor(status: number, problem: ProblemDetails | null, fallback: string) {\n    super(problem?.detail ?? fallback);\n    this.name = \"CialloHttpError\";\n    this.status = status;\n    this.problem = problem;\n  }\n}\n\n",
  )
  sb.write_string(
    "export interface RequestOptions {\n  signal?: AbortSignal;\n  headers?: Record<string, string>;\n}\n\n",
  )

  if with_runtime {
    sb.write_string(
      "export function isProblemDetails(value: unknown): value is ProblemDetails {\n  if (typeof value !== \"object\" || value === null) return false;\n  const v = value as Record<string, unknown>;\n  return (\n    typeof v.type === \"string\" &&\n    typeof v.title === \"string\" &&\n    typeof v.status === \"number\" &&\n    typeof v.detail === \"string\" &&\n    typeof v.code === \"string\"\n  );\n}\n\n",
    )
    sb.write_string(
      "export function parseProblemDetails(value: unknown): ProblemDetails | null {\n  return isProblemDetails(value) ? value : null;\n}\n\n",
    )
    sb.write_string(
      "export async function readProblemDetails(resp: Response): Promise<ProblemDetails | null> {\n  try {\n    const data: unknown = await resp.json();\n    return parseProblemDetails(data);\n  } catch {\n    return null;\n  }\n}\n\n",
    )
    sb.write_string(
      "export function isCialloHttpError(err: unknown): err is CialloHttpError {\n  return err instanceof CialloHttpError;\n}\n\n",
    )
    sb.write_string(
      "export function readBrowserCookie(names: readonly string[], cookieSource?: string): string | null {\n  const raw = cookieSource ?? (typeof document !== \"undefined\" ? document.cookie : \"\");\n  if (!raw) return null;\n  const map = new Map<string, string>();\n  for (const part of raw.split(\";\")) {\n    const idx = part.indexOf(\"=\");\n    if (idx <= 0) continue;\n    const k = part.slice(0, idx).trim();\n    const v = part.slice(idx + 1).trim();\n    if (!k || map.has(k)) continue;\n    map.set(k, v);\n  }\n  for (const name of names) {\n    const val = map.get(name);\n    if (val && val.length > 0) return val;\n  }\n  return null;\n}\n\n",
    )
    sb.write_string(
      "export interface SsrFetchOptions {\n  baseUrl?: string;\n  getCookie?: () => string | null | undefined | Promise<string | null | undefined>;\n  defaultHeaders?: Record<string, string>;\n  fetch?: typeof globalThis.fetch;\n}\n\n",
    )
    sb.write_string(
      "export function createSsrFetch(options: SsrFetchOptions = {}): typeof globalThis.fetch {\n  const fetchImpl = options.fetch ?? globalThis.fetch;\n  const base = (options.baseUrl ?? \"http://ciallo.internal\").replace(/\\/+$/, \"\");\n  let baseOrigin: string | null = null;\n  try {\n    baseOrigin = new URL(base).origin;\n  } catch {\n    baseOrigin = null;\n  }\n  return (async (input: RequestInfo | URL, init?: RequestInit): Promise<Response> => {\n    const rawUrl = input instanceof Request\n      ? input.url\n      : (input instanceof URL ? input.toString() : String(input));\n    const resolved = /^https?:\\/\\//i.test(rawUrl)\n      ? rawUrl\n      : `${base}${rawUrl.startsWith(\"/\") ? rawUrl : `/${rawUrl}`}`;\n    let isSameOrigin = false;\n    if (baseOrigin !== null) {\n      try {\n        isSameOrigin = new URL(resolved).origin === baseOrigin;\n      } catch {\n        isSameOrigin = false;\n      }\n    }\n    const headers = new Headers(options.defaultHeaders);\n    if (input instanceof Request) {\n      input.headers.forEach((v, k) => headers.set(k, v));\n    }\n    if (init?.headers) {\n      new Headers(init.headers).forEach((v, k) => headers.set(k, v));\n    }\n    if (isSameOrigin && !headers.has(\"cookie\") && options.getCookie) {\n      const cookie = await options.getCookie();\n      if (cookie && cookie.length > 0) {\n        headers.set(\"cookie\", cookie);\n      }\n    }\n    if (input instanceof Request) {\n      if (resolved === rawUrl) {\n        return fetchImpl(input, { ...init, headers });\n      }\n      return fetchImpl(new Request(resolved, input), { ...init, headers });\n    }\n    return fetchImpl(resolved, { ...init, headers });\n  }) as typeof globalThis.fetch;\n}\n\n",
    )
  }

  // Emit components.schemas
  match root.get("components") {
    Some(Object(comps)) =>
      match comps.get("schemas") {
        Some(Object(schemas)) =>
          schemas.each((name, s_json) => {
            let tname = ts_ident(name)
            let ts_ty = oa_schema_to_ts(s_json)
            sb.write_string("export type \{tname} = \{ts_ty};\n\n")
          })
        _ => ()
      }
    _ => ()
  }

  // Helpers for SSE (CRLF-compatible /\r?\n\r?\n/) & NDJSON
  sb.write_string(
    "async function* parseSseStream<T>(resp: Response): AsyncGenerator<T> {\n  if (!resp.body) return;\n  const reader = resp.body.getReader();\n  const decoder = new TextDecoder();\n  let buf = \"\";\n  let done = false;\n  const sepRe = /\\r?\\n\\r?\\n/;\n  try {\n    while (true) {\n      const chunk = await reader.read();\n      done = chunk.done;\n      if (done) break;\n      buf += decoder.decode(chunk.value, { stream: true });\n      let match = sepRe.exec(buf);\n      while (match !== null) {\n        const raw = buf.slice(0, match.index);\n        buf = buf.slice(match.index + match[0].length);\n        const dataLines: string[] = [];\n        for (const line of raw.split(/\\r?\\n/)) {\n          if (line.startsWith(\"data:\")) {\n            const rest = line.slice(5);\n            dataLines.push(rest.startsWith(\" \") ? rest.slice(1) : rest);\n          }\n        }\n        if (dataLines.length > 0) {\n          yield JSON.parse(dataLines.join(\"\\n\")) as T;\n        }\n        match = sepRe.exec(buf);\n      }\n    }\n    buf += decoder.decode();\n    let match = sepRe.exec(buf);\n    while (match !== null) {\n      const raw = buf.slice(0, match.index);\n      buf = buf.slice(match.index + match[0].length);\n      const dataLines: string[] = [];\n      for (const line of raw.split(/\\r?\\n/)) {\n        if (line.startsWith(\"data:\")) {\n          const rest = line.slice(5);\n          dataLines.push(rest.startsWith(\" \") ? rest.slice(1) : rest);\n        }\n      }\n      if (dataLines.length > 0) {\n        yield JSON.parse(dataLines.join(\"\\n\")) as T;\n      }\n      match = sepRe.exec(buf);\n    }\n  } finally {\n    if (!done) {\n      await reader.cancel().catch(() => {});\n    }\n    reader.releaseLock();\n  }\n}\n\n",
  )
  sb.write_string(
    "async function* parseNdjsonStream<T>(resp: Response): AsyncGenerator<T> {\n  if (!resp.body) return;\n  const reader = resp.body.getReader();\n  const decoder = new TextDecoder();\n  let buf = \"\";\n  let done = false;\n  try {\n    while (true) {\n      const chunk = await reader.read();\n      done = chunk.done;\n      if (done) break;\n      buf += decoder.decode(chunk.value, { stream: true });\n      const lines = buf.split(/\\r?\\n/);\n      buf = lines.pop() ?? \"\";\n      for (const line of lines) {\n        const trimmed = line.trim();\n        if (trimmed.length > 0) {\n          yield JSON.parse(trimmed) as T;\n        }\n      }\n    }\n    buf += decoder.decode();\n    if (buf.trim().length > 0) {\n      yield JSON.parse(buf.trim()) as T;\n    }\n  } finally {\n    if (!done) {\n      await reader.cancel().catch(() => {});\n    }\n    reader.releaseLock();\n  }\n}\n\n",
  )
  if with_runtime {
    sb.write_string(
      "export interface RequestContext {\n  method: string;\n  path: string;\n  url: string;\n  headers: Record<string, string>;\n  signal?: AbortSignal;\n}\n\n",
    )
    sb.write_string(
      "export type RequestHook = (ctx: RequestContext) => void | Promise<void>;\nexport type ResponseHook = (resp: Response, ctx: RequestContext) => void | Promise<void>;\n\n",
    )
    sb.write_string(
      "export interface ClientOptions {\n  baseUrl: string;\n  headers?: Record<string, string>;\n  fetch?: typeof globalThis.fetch;\n  credentials?: RequestCredentials;\n  csrfCookieNames?: readonly string[];\n  csrfHeaderName?: string;\n  getCsrfToken?: () => string | null | undefined | Promise<string | null | undefined>;\n  onRequest?: RequestHook;\n  onResponse?: ResponseHook;\n}\n\n",
    )
    sb.write_string(
      "function hasHeaderCaseInsensitive(headers: Record<string, string>, name: string): boolean {\n  const target = name.toLowerCase();\n  return Object.keys(headers).some((k) => k.toLowerCase() === target);\n}\n\n",
    )
    sb.write_string(
      "function setHeaderCaseInsensitive(headers: Record<string, string>, name: string, value: string): void {\n  const target = name.toLowerCase();\n  for (const k of Object.keys(headers)) {\n    if (k.toLowerCase() === target) delete headers[k];\n  }\n  headers[name] = value;\n}\n\n",
    )
    sb.write_string(
      "function mergeHeadersCaseInsensitive(...sources: Array<Record<string, string> | undefined>): Record<string, string> {\n  const out: Record<string, string> = {};\n  for (const src of sources) {\n    if (!src) continue;\n    for (const [k, v] of Object.entries(src)) {\n      setHeaderCaseInsensitive(out, k, v);\n    }\n  }\n  return out;\n}\n\n",
    )
    sb.write_string(
      "export function createClient(options: ClientOptions) {\n  const fetchImpl = options.fetch ?? globalThis.fetch;\n  const base = options.baseUrl.replace(/\\/+$/, \"\");\n  const csrfHeaderName = options.csrfHeaderName ?? \"x-csrf-token\";\n  async function requestRaw(method: string, path: string, query?: Record<string, unknown>, body?: unknown, reqOpts?: RequestOptions): Promise<Response> {\n    let url = base + path;\n    if (query) {\n      const usp = new URLSearchParams();\n      for (const [k, v] of Object.entries(query)) {\n        if (v === undefined || v === null) continue;\n        if (Array.isArray(v)) {\n          for (const item of v) {\n            if (item !== undefined && item !== null) usp.append(k, String(item));\n          }\n        } else {\n          usp.set(k, String(v));\n        }\n      }\n      const qs = usp.toString();\n      if (qs.length > 0) url += \"?\" + qs;\n    }\n    const headers = mergeHeadersCaseInsensitive(options.headers, reqOpts?.headers);\n    if ((method === \"POST\" || method === \"PUT\" || method === \"PATCH\" || method === \"DELETE\") && !hasHeaderCaseInsensitive(headers, csrfHeaderName)) {\n      let csrfToken: string | null | undefined = undefined;\n      if (options.getCsrfToken) {\n        csrfToken = await options.getCsrfToken();\n      } else if (options.csrfCookieNames && options.csrfCookieNames.length > 0) {\n        csrfToken = readBrowserCookie(options.csrfCookieNames);\n      }\n      if (csrfToken) {\n        setHeaderCaseInsensitive(headers, csrfHeaderName, csrfToken);\n      }\n    }\n    let payload: BodyInit | undefined = undefined;\n    if (body !== undefined) {\n      if (typeof FormData !== \"undefined\" && body instanceof FormData) {\n        for (const k of Object.keys(headers)) {\n          if (k.toLowerCase() === \"content-type\") delete headers[k];\n        }\n        payload = body;\n      } else if (body instanceof URLSearchParams) {\n        setHeaderCaseInsensitive(headers, \"content-type\", \"application/x-www-form-urlencoded\");\n        payload = body;\n      } else {\n        setHeaderCaseInsensitive(headers, \"content-type\", \"application/json\");\n        payload = JSON.stringify(body);\n      }\n    }\n    const reqCtx: RequestContext = { method, path, url, headers };\n    if (reqOpts?.signal !== undefined) {\n      reqCtx.signal = reqOpts.signal;\n    }\n    if (options.onRequest) {\n      await options.onRequest(reqCtx);\n    }\n    const fetchInit: RequestInit = {\n      method: reqCtx.method,\n      headers: reqCtx.headers,\n    };\n    if (payload !== undefined) {\n      fetchInit.body = payload;\n    }\n    if (reqCtx.signal !== undefined) {\n      fetchInit.signal = reqCtx.signal;\n    }\n    if (options.credentials !== undefined) {\n      fetchInit.credentials = options.credentials;\n    }\n    const resp = await fetchImpl(reqCtx.url, fetchInit);\n    if (options.onResponse) {\n      await options.onResponse(resp, reqCtx);\n    }\n    if (!resp.ok) {\n      const problem = await readProblemDetails(resp);\n      throw new CialloHttpError(resp.status, problem, `HTTP ${resp.status}`);\n    }\n    return resp;\n  }\n  return {\n",
    )
  } else {
    sb.write_string(
      "export interface ClientOptions {\n  baseUrl: string;\n  headers?: Record<string, string>;\n  fetch?: typeof globalThis.fetch;\n}\n\n",
    )
    sb.write_string(
      "export function createClient(options: ClientOptions) {\n  const fetchImpl = options.fetch ?? globalThis.fetch;\n  const base = options.baseUrl.replace(/\\/+$/, \"\");\n  async function requestRaw(method: string, path: string, query?: Record<string, unknown>, body?: unknown, reqOpts?: RequestOptions): Promise<Response> {\n    let url = base + path;\n    if (query) {\n      const usp = new URLSearchParams();\n      for (const [k, v] of Object.entries(query)) {\n        if (v === undefined || v === null) continue;\n        if (Array.isArray(v)) {\n          for (const item of v) {\n            if (item !== undefined && item !== null) usp.append(k, String(item));\n          }\n        } else {\n          usp.set(k, String(v));\n        }\n      }\n      const qs = usp.toString();\n      if (qs.length > 0) url += \"?\" + qs;\n    }\n    const headers: Record<string, string> = { ...(options.headers ?? {}), ...(reqOpts?.headers ?? {}) };\n    let payload: BodyInit | undefined = undefined;\n    if (body !== undefined) {\n      if (typeof FormData !== \"undefined\" && body instanceof FormData) {\n        for (const k of Object.keys(headers)) {\n          if (k.toLowerCase() === \"content-type\") delete headers[k];\n        }\n        payload = body;\n      } else if (body instanceof URLSearchParams) {\n        headers[\"content-type\"] = \"application/x-www-form-urlencoded\";\n        payload = body;\n      } else {\n        headers[\"content-type\"] = \"application/json\";\n        payload = JSON.stringify(body);\n      }\n    }\n    const resp = await fetchImpl(url, { method, headers, body: payload, signal: reqOpts?.signal });\n    if (!resp.ok) {\n      let problem: ProblemDetails | null = null;\n      try { problem = (await resp.json()) as ProblemDetails; } catch {}\n      throw new CialloHttpError(resp.status, problem, `HTTP ${resp.status}`);\n    }\n    return resp;\n  }\n  return {\n",
    )
  }

  // Emit one method per operation
  match root.get("paths") {
    Some(Object(paths)) =>
      paths.each((oa_path, path_val) => {
        match path_val {
          Object(methods) =>
            methods.each((meth_lower, op_val) => {
              match op_val {
                Object(op) => {
                  let op_id = match op.get("operationId") {
                    Some(String(id)) => id
                    _ => "\{meth_lower}_\{oa_path}"
                  }
                  let mname = ts_method_name(op_id)
                  let meth_upper = meth_lower.to_upper()

                  // Path & query params
                  let path_params : Array[(String, String, String)] = []
                  let query_params : Array[(String, String, String, Bool)] = []
                  match op.get("parameters") {
                    Some(Array(plist)) =>
                      for p in plist {
                        match p {
                          Object(pm) => {
                            let pname = match pm.get("name") {
                              Some(String(s)) => s
                              _ => ""
                            }
                            let pin = match pm.get("in") {
                              Some(String(s)) => s
                              _ => ""
                            }
                            let req = match pm.get("required") {
                              Some(True) => true
                              _ => false
                            }
                            let pty = match pm.get("schema") {
                              Some(ps) => oa_schema_to_ts(ps)
                              None => "string"
                            }
                            if pin == "path" && !pname.is_empty() {
                              path_params.push(
                                (pname, ts_method_name(pname), pty),
                              )
                            } else if pin == "query" && !pname.is_empty() {
                              query_params.push(
                                (pname, ts_method_name(pname), pty, req),
                              )
                            }
                          }
                          _ => ()
                        }
                      }
                    _ => ()
                  }

                  // Body schema (JSON, multipart/form-data, or application/x-www-form-urlencoded)
                  let body_ts : String? = match op.get("requestBody") {
                    Some(Object(rb)) =>
                      match rb.get("content") {
                        Some(Object(ct)) =>
                          match ct.get("application/json") {
                            Some(Object(aj)) =>
                              match aj.get("schema") {
                                Some(bs) => Some(oa_schema_to_ts(bs))
                                None => None
                              }
                            _ =>
                              if ct.contains("multipart/form-data") {
                                Some("FormData")
                              } else if ct.contains(
                                  "application/x-www-form-urlencoded",
                                ) {
                                Some("URLSearchParams")
                              } else {
                                None
                              }
                          }
                        _ => None
                      }
                    _ => None
                  }

                  // Determine response kind (void / json / sse / ndjson)
                  let mut is_sse = false
                  let mut is_ndjson = false
                  let mut is_void = false
                  let mut resp_ts = "unknown"
                  match op.get("responses") {
                    Some(Object(resps)) => {
                      let mut picked : Json? = None
                      for code in ["200", "201", "202", "204"] {
                        match resps.get(code) {
                          Some(r) => {
                            picked = Some(r)
                            if code == "204" {
                              is_void = true
                            }
                            break
                          }
                          None => ()
                        }
                      }
                      match picked {
                        Some(Object(rm)) =>
                          match rm.get("content") {
                            None => is_void = true
                            Some(Object(ct)) =>
                              match ct.get("text/event-stream") {
                                Some(Object(se)) => {
                                  is_sse = true
                                  resp_ts = match se.get("schema") {
                                    Some(s) => oa_schema_to_ts(s)
                                    None => "unknown"
                                  }
                                }
                                _ =>
                                  match ct.get("application/x-ndjson") {
                                    Some(Object(nd)) => {
                                      is_ndjson = true
                                      resp_ts = match nd.get("schema") {
                                        Some(s) => oa_schema_to_ts(s)
                                        None => "unknown"
                                      }
                                    }
                                    _ =>
                                      match ct.get("application/json") {
                                        Some(Object(aj)) =>
                                          resp_ts = match aj.get("schema") {
                                            Some(s) => oa_schema_to_ts(s)
                                            None => "unknown"
                                          }
                                        _ => is_void = true
                                      }
                                  }
                              }
                            _ => is_void = true
                          }
                        _ => is_void = true
                      }
                    }
                    _ => is_void = true
                  }

                  // Build input signature + optional RequestOptions
                  let arg_fields : Array[String] = []
                  if !path_params.is_empty() {
                    let pf = path_params.map(p => "\{p.1}: \{p.2}").join("; ")
                    arg_fields.push("params: { \{pf} }")
                  }
                  if !query_params.is_empty() {
                    let any_req = query_params.iter().any(q => q.3)
                    let qf = query_params
                      .map(q => {
                        let opt = if q.3 { "" } else { "?" }
                        "\{q.1}\{opt}: \{q.2}"
                      })
                      .join("; ")
                    let q_opt = if any_req { "" } else { "?" }
                    arg_fields.push("query\{q_opt}: { \{qf} }")
                  }
                  match body_ts {
                    Some(bt) => arg_fields.push("body: \{bt}")
                    None => ()
                  }
                  let sig_arg = if arg_fields.is_empty() {
                    "requestOptions?: RequestOptions"
                  } else {
                    let all_opt = path_params.is_empty() &&
                      body_ts is None &&
                      !query_params.iter().any(q => q.3)
                    let opt_mark = if all_opt { "?" } else { "" }
                    let fields_joined = arg_fields.join("; ")
                    "input\{opt_mark}: { \{fields_joined} }, requestOptions?: RequestOptions"
                  }

                  // Build path expression with encodeURIComponent using camelCase identifier
                  let mut path_expr = "\"\{escape_mbt_string(oa_path)}\""
                  for pp in path_params {
                    let placeholder = "{\{pp.0}}"
                    path_expr = "\{path_expr}.replace(\"\{placeholder}\", encodeURIComponent(String(input.params.\{pp.1})))"
                  }
                  // Map camelCase query property names back to original wire query parameter names
                  let q_arg = if query_params.is_empty() {
                    "undefined"
                  } else {
                    let has_renamed = query_params.iter().any(q => q.0 != q.1)
                    if has_renamed {
                      let pairs = query_params
                        .map(q => {
                          "\"\{escape_mbt_string(q.0)}\": input?.query?.\{q.1}"
                        })
                        .join(", ")
                      "input?.query ? { \{pairs} } : undefined"
                    } else {
                      "input?.query as Record<string, unknown> | undefined"
                    }
                  }
                  let b_arg = match body_ts {
                    Some(_) => "input.body"
                    None => "undefined"
                  }

                  if is_sse {
                    sb.write_string(
                      "    async *\{mname}(\{sig_arg}): AsyncGenerator<\{resp_ts}> {\n      const resp = await requestRaw(\"\{meth_upper}\", \{path_expr}, \{q_arg}, \{b_arg}, requestOptions);\n      yield* parseSseStream<\{resp_ts}>(resp);\n    },\n",
                    )
                  } else if is_ndjson {
                    sb.write_string(
                      "    async *\{mname}(\{sig_arg}): AsyncGenerator<\{resp_ts}> {\n      const resp = await requestRaw(\"\{meth_upper}\", \{path_expr}, \{q_arg}, \{b_arg}, requestOptions);\n      yield* parseNdjsonStream<\{resp_ts}>(resp);\n    },\n",
                    )
                  } else if is_void {
                    sb.write_string(
                      "    async \{mname}(\{sig_arg}): Promise<void> {\n      await requestRaw(\"\{meth_upper}\", \{path_expr}, \{q_arg}, \{b_arg}, requestOptions);\n    },\n",
                    )
                  } else {
                    sb.write_string(
                      "    async \{mname}(\{sig_arg}): Promise<\{resp_ts}> {\n      const resp = await requestRaw(\"\{meth_upper}\", \{path_expr}, \{q_arg}, \{b_arg}, requestOptions);\n      return (await resp.json()) as \{resp_ts};\n    },\n",
                    )
                  }
                }
                _ => ()
              }
            })
          _ => ()
        }
      })
    _ => ()
  }
  sb.write_string("  };\n}\n")
  if with_runtime {
    sb.write_string("\nexport const createCialloClient = createClient;\n")
  }
  sb.to_string()
}
