///|
/// Static TypeScript stream helpers emitted for both `with_runtime=false` and `with_runtime=true`.
fn eden_ts_stream_helpers() -> String {
  let sse =
    #|export async function* parseSseStream<T>(resp: Response): AsyncGenerator<T> {
    #|  if (!resp.body) return;
    #|  const reader = resp.body.getReader();
    #|  const decoder = new TextDecoder();
    #|  let buf = "";
    #|  let done = false;
    #|  const sepRe = /\r?\n\r?\n/;
    #|  try {
    #|    while (true) {
    #|      const chunk = await reader.read();
    #|      done = chunk.done;
    #|      if (done) break;
    #|      buf += decoder.decode(chunk.value, { stream: true });
    #|      let match = sepRe.exec(buf);
    #|      while (match !== null) {
    #|        const raw = buf.slice(0, match.index);
    #|        buf = buf.slice(match.index + match[0].length);
    #|        const dataLines: string[] = [];
    #|        for (const line of raw.split(/\r?\n/)) {
    #|          if (line.startsWith("data:")) {
    #|            const rest = line.slice(5);
    #|            dataLines.push(rest.startsWith(" ") ? rest.slice(1) : rest);
    #|          }
    #|        }
    #|        if (dataLines.length > 0) {
    #|          yield JSON.parse(dataLines.join("\n")) as T;
    #|        }
    #|        match = sepRe.exec(buf);
    #|      }
    #|    }
    #|    buf += decoder.decode();
    #|    let match = sepRe.exec(buf);
    #|    while (match !== null) {
    #|      const raw = buf.slice(0, match.index);
    #|      buf = buf.slice(match.index + match[0].length);
    #|      const dataLines: string[] = [];
    #|      for (const line of raw.split(/\r?\n/)) {
    #|        if (line.startsWith("data:")) {
    #|          const rest = line.slice(5);
    #|          dataLines.push(rest.startsWith(" ") ? rest.slice(1) : rest);
    #|        }
    #|      }
    #|      if (dataLines.length > 0) {
    #|        yield JSON.parse(dataLines.join("\n")) as T;
    #|      }
    #|      match = sepRe.exec(buf);
    #|    }
    #|  } finally {
    #|    if (!done) {
    #|      await reader.cancel().catch(() => {});
    #|    }
    #|    reader.releaseLock();
    #|  }
    #|}
    #|
    #|
  let ndjson =
    #|export async function* parseNdjsonStream<T>(resp: Response): AsyncGenerator<T> {
    #|  if (!resp.body) return;
    #|  const reader = resp.body.getReader();
    #|  const decoder = new TextDecoder();
    #|  let buf = "";
    #|  let done = false;
    #|  try {
    #|    while (true) {
    #|      const chunk = await reader.read();
    #|      done = chunk.done;
    #|      if (done) break;
    #|      buf += decoder.decode(chunk.value, { stream: true });
    #|      const lines = buf.split(/\r?\n/);
    #|      buf = lines.pop() ?? "";
    #|      for (const line of lines) {
    #|        const trimmed = line.trim();
    #|        if (trimmed.length > 0) {
    #|          yield JSON.parse(trimmed) as T;
    #|        }
    #|      }
    #|    }
    #|    buf += decoder.decode();
    #|    if (buf.trim().length > 0) {
    #|      yield JSON.parse(buf.trim()) as T;
    #|    }
    #|  } finally {
    #|    if (!done) {
    #|      await reader.cancel().catch(() => {});
    #|    }
    #|    reader.releaseLock();
    #|  }
    #|}
    #|
    #|
  sse + ndjson
}

///|
/// Static TypeScript runtime prologue emitted before dynamic operation maps when `with_runtime=true`.
fn eden_ts_runtime_prologue() -> String {
  let request_context =
    #|export interface RequestContext {
    #|  method: string;
    #|  path: string;
    #|  url: string;
    #|  headers: Record<string, string>;
    #|  signal?: AbortSignal;
    #|  meta?: Record<string, unknown>;
    #|}
    #|
    #|
  let error_context =
    #|export interface ErrorContext {
    #|  request: RequestContext;
    #|  status: number;
    #|  problem: ProblemDetails | null;
    #|  response?: Response;
    #|  error: unknown;
    #|  attempt: number;
    #|  handled?: boolean;
    #|}
    #|
    #|
  let request_hooks =
    #|export type RequestHook = (ctx: RequestContext) => void | Promise<void>;
    #|export type ResponseHook = (resp: Response, ctx: RequestContext) => void | Promise<void>;
    #|export type ErrorHook = (ctx: ErrorContext) => void | Promise<void>;
    #|export type RetryHook = (ctx: ErrorContext) => boolean | Promise<boolean>;
    #|
    #|
  let client_options =
    #|export interface ClientOptions {
    #|  baseUrl: string;
    #|  headers?: Record<string, string>;
    #|  fetch?: typeof globalThis.fetch;
    #|  credentials?: RequestCredentials;
    #|  getAuthToken?: () => string | null | undefined | Promise<string | null | undefined>;
    #|  authHeaderName?: string;
    #|  authScheme?: string;
    #|  filterQueryValue?: (key: string, value: unknown) => boolean;
    #|  timeoutMs?: number;
    #|  maxRetries?: number;
    #|  csrfCookieNames?: readonly string[];
    #|  csrfHeaderName?: string;
    #|  csrfEndpoint?: string;
    #|  csrfTokenField?: string;
    #|  getCsrfToken?: () => string | null | undefined | Promise<string | null | undefined>;
    #|  onRequest?: RequestHook;
    #|  onResponse?: ResponseHook;
    #|  onUnauthorized?: ErrorHook;
    #|  suppressOnErrorWhenUnauthorized?: boolean;
    #|  onError?: ErrorHook;
    #|  shouldRetry?: RetryHook;
    #|}
    #|
    #|
  let to_api_error =
    #|export function toApiError(err: unknown): { ok: false; status: number; problem: ProblemDetails } {
    #|  if (err instanceof CialloHttpError) {
    #|    const problem: ProblemDetails = err.problem ?? {
    #|      type: "about:blank",
    #|      title: err.status > 0 ? `HTTP ${err.status}` : "HTTP Error",
    #|      status: err.status,
    #|      detail: err.message || `HTTP ${err.status}`,
    #|      code: err.status > 0 ? `HTTP_${err.status}` : "HTTP_ERROR",
    #|    };
    #|    return { ok: false, status: err.status, problem };
    #|  }
    #|  const isTimeout = typeof DOMException !== "undefined" && err instanceof DOMException && err.name === "TimeoutError";
    #|  const isAbort = typeof DOMException !== "undefined" && err instanceof DOMException && err.name === "AbortError";
    #|  const detail = err instanceof Error ? err.message : String(err);
    #|  return {
    #|    ok: false,
    #|    status: 0,
    #|    problem: {
    #|      type: "about:blank",
    #|      title: isTimeout ? "Request Timeout" : (isAbort ? "Request Aborted" : "Network Error"),
    #|      status: 0,
    #|      detail,
    #|      code: isTimeout ? "TIMEOUT" : (isAbort ? "ABORTED" : "NETWORK_ERROR"),
    #|    },
    #|  };
    #|}
    #|
    #|
  let has_header_case_insensitive =
    #|function hasHeaderCaseInsensitive(headers: Record<string, string>, name: string): boolean {
    #|  const target = name.toLowerCase();
    #|  return Object.keys(headers).some((k) => k.toLowerCase() === target);
    #|}
    #|
    #|
  let set_header_case_insensitive =
    #|function setHeaderCaseInsensitive(headers: Record<string, string>, name: string, value: string): void {
    #|  const target = name.toLowerCase();
    #|  for (const k of Object.keys(headers)) {
    #|    if (k.toLowerCase() === target) delete headers[k];
    #|  }
    #|  headers[name] = value;
    #|}
    #|
    #|
  let merge_headers_case_insensitive =
    #|function mergeHeadersCaseInsensitive(...sources: Array<Record<string, string> | undefined>): Record<string, string> {
    #|  const out: Record<string, string> = {};
    #|  for (const src of sources) {
    #|    if (!src) continue;
    #|    for (const [k, v] of Object.entries(src)) {
    #|      setHeaderCaseInsensitive(out, k, v);
    #|    }
    #|  }
    #|  return out;
    #|}
    #|
    #|
  let read_json_or_throw =
    #|export async function readJsonOrThrow<T>(resp: Response): Promise<T> {
    #|  if (resp.status === 204 || resp.status === 205) {
    #|    return undefined as T;
    #|  }
    #|  try {
    #|    return (await resp.json()) as T;
    #|  } catch (err) {
    #|    const detail = err instanceof Error ? err.message : String(err);
    #|    const problem: ProblemDetails = {
    #|      type: "about:blank",
    #|      title: "Invalid JSON Response",
    #|      status: resp.status,
    #|      detail,
    #|      code: "INVALID_JSON_RESPONSE",
    #|    };
    #|    throw new CialloHttpError(resp.status, problem, detail);
    #|  }
    #|}
    #|
    #|
  let create_client_runtime =
    #|export function createClient(options: ClientOptions) {
    #|  const fetchImpl = options.fetch ?? globalThis.fetch;
    #|  const base = options.baseUrl.replace(/\/+$/, "");
    #|  const authHeaderName = options.authHeaderName ?? "Authorization";
    #|  const authScheme = options.authScheme ?? (authHeaderName.toLowerCase() === "authorization" ? "Bearer" : "");
    #|  const maxRetries = Math.max(0, options.maxRetries ?? 1);
    #|  const csrfHeaderName = options.csrfHeaderName ?? "x-csrf-token";
    #|  const csrfTokenField = options.csrfTokenField ?? "csrf_token";
    #|  let cachedCsrfToken: string | null = null;
    #|  let csrfCacheGen = 0;
    #|  let csrfInflight: Promise<string | null> | null = null;
    #|  function setCachedCsrfToken(token: string | null): void {
    #|    csrfCacheGen += 1;
    #|    csrfInflight = null;
    #|    cachedCsrfToken = token && token.length > 0 ? token : null;
    #|  }
    #|  async function fetchCsrfToken(): Promise<string | null> {
    #|    if (!options.csrfEndpoint) return null;
    #|    if (options.csrfEndpoint.startsWith("//")) return null;
    #|    if (csrfInflight) return csrfInflight;
    #|    const isAbs = /^https?:\/\//i.test(options.csrfEndpoint);
    #|    const csrfPath = isAbs
    #|      ? options.csrfEndpoint
    #|      : (options.csrfEndpoint.startsWith("/") ? options.csrfEndpoint : `/${options.csrfEndpoint}`);
    #|    const csrfUrl = isAbs ? options.csrfEndpoint : `${base}${csrfPath}`;
    #|    const gen = csrfCacheGen;
    #|    let pending: Promise<string | null> | null = null;
    #|    pending = (async () => {
    #|      try {
    #|        const csrfHeaders = mergeHeadersCaseInsensitive(options.headers);
    #|        const reqCtx: RequestContext = { method: "GET", path: csrfPath, url: csrfUrl, headers: csrfHeaders };
    #|        if (options.onRequest) {
    #|          await options.onRequest(reqCtx);
    #|        }
    #|        const init: RequestInit = { method: reqCtx.method, headers: reqCtx.headers };
    #|        if (options.credentials !== undefined) {
    #|          init.credentials = options.credentials;
    #|        }
    #|        const resp = await fetchImpl(reqCtx.url, init);
    #|        if (options.onResponse) {
    #|          await options.onResponse(resp, reqCtx);
    #|        }
    #|        if (!resp.ok) return null;
    #|        let token: string | null = null;
    #|        try {
    #|          const data: unknown = await resp.json();
    #|          if (typeof data === "object" && data !== null) {
    #|            const val = (data as Record<string, unknown>)[csrfTokenField];
    #|            if (typeof val === "string" && val.length > 0) {
    #|              token = val;
    #|            }
    #|          }
    #|        } catch {}
    #|        if (!token && options.csrfCookieNames && options.csrfCookieNames.length > 0) {
    #|          token = readBrowserCookie(options.csrfCookieNames);
    #|        }
    #|        if (token && gen === csrfCacheGen) {
    #|          cachedCsrfToken = token;
    #|        }
    #|        return token;
    #|      } catch {
    #|        return null;
    #|      } finally {
    #|        if (csrfInflight === pending) {
    #|          csrfInflight = null;
    #|        }
    #|      }
    #|    })();
    #|    csrfInflight = pending;
    #|    return pending;
    #|  }
    #|  async function requestRaw(method: string, path: string, query?: Record<string, unknown>, body?: unknown, reqOpts?: RequestOptions, bodyContentType?: string, credentialsOverride?: RequestCredentials): Promise<Response> {
    #|    const normMethod = method.toUpperCase();
    #|    const isAbsPath = /^https?:\/\//i.test(path);
    #|    let url = isAbsPath ? path : `${base}${path.startsWith("/") ? path : `/${path}`}`;
    #|    if (query) {
    #|      const usp = new URLSearchParams();
    #|      for (const [k, v] of Object.entries(query)) {
    #|        if (v === undefined || v === null) continue;
    #|        if (Array.isArray(v)) {
    #|          for (const item of v) {
    #|            if (item === undefined || item === null) continue;
    #|            if (options.filterQueryValue && !options.filterQueryValue(k, item)) continue;
    #|            usp.append(k, String(item));
    #|          }
    #|        } else {
    #|          if (options.filterQueryValue && !options.filterQueryValue(k, v)) continue;
    #|          usp.set(k, String(v));
    #|        }
    #|      }
    #|      const qs = usp.toString();
    #|      if (qs.length > 0) url += (url.includes("?") ? "&" : "?") + qs;
    #|    }
    #|    const isNonReplayableStream = typeof ReadableStream !== "undefined" && body instanceof ReadableStream;
    #|    const effectiveTimeoutMs = reqOpts?.timeoutMs ?? options.timeoutMs;
    #|    const effectiveCredentials = credentialsOverride ?? options.credentials;
    #|    for (let attempt = 0; ; attempt++) {
    #|      const headers = mergeHeadersCaseInsensitive(options.headers, reqOpts?.headers);
    #|      if (options.getAuthToken && !hasHeaderCaseInsensitive(headers, authHeaderName)) {
    #|        const authToken = await options.getAuthToken();
    #|        if (authToken && authToken.length > 0) {
    #|          const headerVal = authScheme.length > 0 && !authToken.startsWith(`${authScheme} `)
    #|            ? `${authScheme} ${authToken}`
    #|            : authToken;
    #|          setHeaderCaseInsensitive(headers, authHeaderName, headerVal);
    #|        }
    #|      }
    #|      if ((normMethod === "POST" || normMethod === "PUT" || normMethod === "PATCH" || normMethod === "DELETE") && !hasHeaderCaseInsensitive(headers, csrfHeaderName)) {
    #|        let csrfToken: string | null | undefined = undefined;
    #|        if (options.getCsrfToken) {
    #|          csrfToken = await options.getCsrfToken();
    #|        }
    #|        if (!csrfToken && options.csrfCookieNames && options.csrfCookieNames.length > 0) {
    #|          csrfToken = readBrowserCookie(options.csrfCookieNames);
    #|        }
    #|        if (!csrfToken && cachedCsrfToken) {
    #|          csrfToken = cachedCsrfToken;
    #|        }
    #|        if (!csrfToken && options.csrfEndpoint) {
    #|          csrfToken = await fetchCsrfToken();
    #|        }
    #|        if (csrfToken) {
    #|          setHeaderCaseInsensitive(headers, csrfHeaderName, csrfToken);
    #|        }
    #|      }
    #|      let payload: BodyInit | undefined = undefined;
    #|      if (body !== undefined) {
    #|        if (typeof FormData !== "undefined" && body instanceof FormData) {
    #|          for (const k of Object.keys(headers)) {
    #|            if (k.toLowerCase() === "content-type") delete headers[k];
    #|          }
    #|          payload = body;
    #|        } else if (body instanceof URLSearchParams) {
    #|          setHeaderCaseInsensitive(headers, "content-type", "application/x-www-form-urlencoded");
    #|          payload = body;
    #|        } else if (
    #|          (typeof Blob !== "undefined" && body instanceof Blob) ||
    #|          body instanceof ArrayBuffer ||
    #|          ArrayBuffer.isView(body) ||
    #|          isNonReplayableStream
    #|        ) {
    #|          if (bodyContentType && !hasHeaderCaseInsensitive(headers, "content-type")) {
    #|            setHeaderCaseInsensitive(headers, "content-type", bodyContentType);
    #|          }
    #|          payload = body as BodyInit;
    #|        } else if (typeof body === "string" && (bodyContentType !== undefined || hasHeaderCaseInsensitive(headers, "content-type"))) {
    #|          if (bodyContentType && !hasHeaderCaseInsensitive(headers, "content-type")) {
    #|            setHeaderCaseInsensitive(headers, "content-type", bodyContentType);
    #|          }
    #|          payload = body;
    #|        } else {
    #|          setHeaderCaseInsensitive(headers, "content-type", "application/json");
    #|          payload = JSON.stringify(body);
    #|        }
    #|      }
    #|      const reqCtx: RequestContext = { method: normMethod, path, url, headers };
    #|      if (reqOpts?.meta !== undefined) {
    #|        reqCtx.meta = { ...reqOpts.meta };
    #|      }
    #|      let timeoutId: ReturnType<typeof setTimeout> | undefined = undefined;
    #|      let cleanupSignal: (() => void) | undefined = undefined;
    #|      let keepSignalForBody = false;
    #|      if (effectiveTimeoutMs !== undefined && effectiveTimeoutMs > 0) {
    #|        const ctrl = new AbortController();
    #|        const outer = reqOpts?.signal;
    #|        const abortSignalAny = typeof AbortSignal !== "undefined" ? (AbortSignal as unknown as { any?: (signals: AbortSignal[]) => AbortSignal }).any : undefined;
    #|        timeoutId = setTimeout(() => {
    #|          ctrl.abort(typeof DOMException !== "undefined" ? new DOMException("Request timed out", "TimeoutError") : new Error("Request timed out"));
    #|        }, effectiveTimeoutMs);
    #|        if (outer) {
    #|          if (typeof abortSignalAny === "function") {
    #|            reqCtx.signal = abortSignalAny([outer, ctrl.signal]);
    #|          } else if (outer.aborted) {
    #|            ctrl.abort(outer.reason);
    #|            reqCtx.signal = ctrl.signal;
    #|          } else {
    #|            const onOuterAbort = () => ctrl.abort(outer.reason);
    #|            outer.addEventListener("abort", onOuterAbort, { once: true });
    #|            cleanupSignal = () => outer.removeEventListener("abort", onOuterAbort);
    #|            reqCtx.signal = ctrl.signal;
    #|          }
    #|        } else {
    #|          reqCtx.signal = ctrl.signal;
    #|        }
    #|      } else if (reqOpts?.signal !== undefined) {
    #|        reqCtx.signal = reqOpts.signal;
    #|      }
    #|      try {
    #|        if (options.onRequest) {
    #|          await options.onRequest(reqCtx);
    #|        }
    #|        const retryAllowed = attempt < maxRetries && reqCtx.meta?.disableRetry !== true && !isNonReplayableStream && !(reqOpts?.signal?.aborted);
    #|        const fetchInit: RequestInit = {
    #|          method: reqCtx.method,
    #|          headers: reqCtx.headers,
    #|        };
    #|        if (payload !== undefined) {
    #|          fetchInit.body = payload;
    #|          if (isNonReplayableStream) {
    #|            (fetchInit as RequestInit & { duplex?: string }).duplex = "half";
    #|          }
    #|        }
    #|        if (reqCtx.signal !== undefined) {
    #|          fetchInit.signal = reqCtx.signal;
    #|        }
    #|        if (effectiveCredentials !== undefined) {
    #|          fetchInit.credentials = effectiveCredentials;
    #|        }
    #|        let resp: Response;
    #|        try {
    #|          resp = await fetchImpl(reqCtx.url, fetchInit);
    #|        } catch (err) {
    #|          const errCtx: ErrorContext = { request: reqCtx, status: 0, problem: null, error: err, attempt };
    #|          if (retryAllowed && !(reqOpts?.signal?.aborted) && options.shouldRetry && (await options.shouldRetry(errCtx))) {
    #|            continue;
    #|          }
    #|          if (options.onError && !errCtx.handled) {
    #|            await options.onError(errCtx);
    #|          }
    #|          throw err;
    #|        }
    #|        if (options.onResponse) {
    #|          await options.onResponse(resp, reqCtx);
    #|        }
    #|        if (!resp.ok) {
    #|          const problem = await readProblemDetails(typeof resp.clone === "function" ? resp.clone() : resp);
    #|          const httpErr = new CialloHttpError(resp.status, problem, `HTTP ${resp.status}`);
    #|          const errCtx: ErrorContext = { request: reqCtx, status: resp.status, problem, response: resp, error: httpErr, attempt };
    #|          if (retryAllowed && !(reqOpts?.signal?.aborted) && options.shouldRetry && (await options.shouldRetry(errCtx))) {
    #|            continue;
    #|          }
    #|          if (resp.status === 401 && options.onUnauthorized) {
    #|            await options.onUnauthorized(errCtx);
    #|            if (options.suppressOnErrorWhenUnauthorized !== false) {
    #|              errCtx.handled = true;
    #|            }
    #|          }
    #|          if (options.onError && !errCtx.handled) {
    #|            await options.onError(errCtx);
    #|          }
    #|          throw httpErr;
    #|        }
    #|        keepSignalForBody = true;
    #|        return resp;
    #|      } finally {
    #|        if (timeoutId !== undefined) clearTimeout(timeoutId);
    #|        if (!keepSignalForBody && cleanupSignal) cleanupSignal();
    #|      }
    #|    }
    #|  }
    #|  function raw(method: string, path: string, init?: RawRequestInit): Promise<Response> {
    #|    const reqOpts: RequestOptions | undefined = init
    #|      ? { signal: init.signal, headers: init.headers, meta: init.meta, timeoutMs: init.timeoutMs }
    #|      : undefined;
    #|    return requestRaw(method, path, init?.query, init?.body, reqOpts, init?.contentType, init?.credentials);
    #|  }
    #|
  let sb = StringBuilder()
  sb.write_string(request_context)
  sb.write_string(error_context)
  sb.write_string(request_hooks)
  sb.write_string(client_options)
  sb.write_string(to_api_error)
  sb.write_string(has_header_case_insensitive)
  sb.write_string(set_header_case_insensitive)
  sb.write_string(merge_headers_case_insensitive)
  sb.write_string(read_json_or_throw)
  sb.write_string(create_client_runtime)
  sb.to_string()
}
