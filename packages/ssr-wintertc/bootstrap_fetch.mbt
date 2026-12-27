///|
const WINTERTC_BOOTSTRAP_FETCH_JS : String =
  #|  // --- Blob ---
  #|  class Blob {
  #|    constructor(parts = [], options = {}) {
  #|      const chunks = [];
  #|      let total = 0;
  #|      for (const p of parts || []) {
  #|        const u8 = p instanceof Blob ? p._bytes : toUint8Array(p);
  #|        chunks.push(u8);
  #|        total += u8.byteLength;
  #|      }
  #|      this._bytes = new Uint8Array(total);
  #|      let off = 0;
  #|      for (const c of chunks) {
  #|        this._bytes.set(c, off);
  #|        off += c.byteLength;
  #|      }
  #|      this.type = options && options.type ? String(options.type).toLowerCase() : "";
  #|    }
  #|    get size() {
  #|      return this._bytes.byteLength;
  #|    }
  #|    async bytes() {
  #|      return this._bytes.slice();
  #|    }
  #|    async arrayBuffer() {
  #|      const b = this._bytes.slice();
  #|      return b.buffer;
  #|    }
  #|    async text() {
  #|      return host.utf8_decode(this._bytes, false);
  #|    }
  #|    stream() {
  #|      return bytesToStream(this._bytes);
  #|    }
  #|    slice(start = 0, end = this._bytes.byteLength, contentType = "") {
  #|      return new Blob([this._bytes.slice(start, end)], { type: contentType });
  #|    }
  #|  }
  #|  globalThis.Blob = Blob;
  #|
  #|  // --- Body Helpers ---
  #|  async function readAllFromStream(stream) {
  #|    const reader = stream.getReader();
  #|    const chunks = [];
  #|    let total = 0;
  #|    try {
  #|      while (true) {
  #|        const { done, value } = await reader.read();
  #|        if (done) break;
  #|        const u8 = toUint8Array(value);
  #|        chunks.push(u8);
  #|        total += u8.byteLength;
  #|      }
  #|    } finally {
  #|      reader.releaseLock();
  #|    }
  #|    const out = new Uint8Array(total);
  #|    let offset = 0;
  #|    for (const c of chunks) {
  #|      out.set(c, offset);
  #|      offset += c.byteLength;
  #|    }
  #|    return out;
  #|  }
  #|
  #|  function bytesToStream(bytes) {
  #|    return new ReadableStream({
  #|      start(controller) {
  #|        if (bytes.byteLength > 0) controller.enqueue(bytes);
  #|        controller.close();
  #|      },
  #|    });
  #|  }
  #|
  #|  // --- Request & Response ---
  #|  class Request {
  #|    constructor(input, init = {}) {
  #|      if (input instanceof Request) {
  #|        this.url = input.url;
  #|        this.method = (init.method || input.method || "GET").toUpperCase();
  #|        this.headers = new Headers(init.headers || input.headers);
  #|        this.signal = init.signal || input.signal || new AbortController().signal;
  #|        this._rawBytes = init.body !== undefined ? null : input._rawBytes;
  #|        this._stream = init.body !== undefined ? null : input._stream;
  #|      } else {
  #|        this.url = String(input);
  #|        this.method = String((init && init.method) || "GET").toUpperCase();
  #|        this.headers = new Headers(init && init.headers);
  #|        this.signal = (init && init.signal) || new AbortController().signal;
  #|        this._rawBytes = null;
  #|        this._stream = null;
  #|      }
  #|      this.bodyUsed = false;
  #|      if (init && init.body != null) {
  #|        if (init.body instanceof ReadableStream) {
  #|          this._stream = init.body;
  #|        } else if (init.body instanceof URLSearchParams) {
  #|          this._rawBytes = host.utf8_encode(init.body.toString());
  #|          if (!this.headers.has("content-type")) {
  #|            this.headers.set("content-type", "application/x-www-form-urlencoded;charset=UTF-8");
  #|          }
  #|        } else if (typeof init.body === "string") {
  #|          this._rawBytes = host.utf8_encode(init.body);
  #|          if (!this.headers.has("content-type")) {
  #|            this.headers.set("content-type", "text/plain;charset=UTF-8");
  #|          }
  #|        } else {
  #|          this._rawBytes = toUint8Array(init.body);
  #|        }
  #|      }
  #|    }
  #|    get body() {
  #|      if (this._stream) return this._stream;
  #|      if (this._rawBytes && this._rawBytes.byteLength > 0) {
  #|        this._stream = bytesToStream(this._rawBytes);
  #|        return this._stream;
  #|      }
  #|      return null;
  #|    }
  #|    async bytes() {
  #|      if (this.bodyUsed) throw new TypeError("Body has already been consumed");
  #|      this.bodyUsed = true;
  #|      if (this._stream) return readAllFromStream(this._stream);
  #|      return this._rawBytes ? this._rawBytes.slice() : new Uint8Array(0);
  #|    }
  #|    async arrayBuffer() {
  #|      const b = await this.bytes();
  #|      return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);
  #|    }
  #|    async text() {
  #|      return host.utf8_decode(await this.bytes(), false);
  #|    }
  #|    async json() {
  #|      return JSON.parse(await this.text());
  #|    }
  #|    clone() {
  #|      if (this.bodyUsed) throw new TypeError("Cannot clone consumed Request");
  #|      let clonedBody = this._rawBytes ? this._rawBytes.slice() : null;
  #|      if (this._stream) {
  #|        const [s1, s2] = this._stream.tee();
  #|        this._stream = s1;
  #|        clonedBody = s2;
  #|      }
  #|      return new Request(this.url, {
  #|        method: this.method,
  #|        headers: this.headers,
  #|        body: clonedBody,
  #|        signal: this.signal,
  #|      });
  #|    }
  #|  }
  #|
  #|  class Response {
  #|    constructor(body = null, init = {}) {
  #|      this.status = init && init.status !== undefined ? Number(init.status) : 200;
  #|      this.statusText = init && init.statusText !== undefined ? String(init.statusText) : "";
  #|      this.ok = this.status >= 200 && this.status < 300;
  #|      this.headers = new Headers(init && init.headers);
  #|      this.redirected = false;
  #|      this.type = "default";
  #|      this.url = "";
  #|      this.bodyUsed = false;
  #|      this._isStream = false;
  #|      this._stream = null;
  #|      this._rawBytes = null;
  #|      if (body != null) {
  #|        if (body instanceof ReadableStream) {
  #|          this._isStream = true;
  #|          this._stream = body;
  #|        } else if (body instanceof URLSearchParams) {
  #|          this._rawBytes = host.utf8_encode(body.toString());
  #|          if (!this.headers.has("content-type")) {
  #|            this.headers.set("content-type", "application/x-www-form-urlencoded;charset=UTF-8");
  #|          }
  #|        } else if (typeof body === "string") {
  #|          this._rawBytes = host.utf8_encode(body);
  #|          if (!this.headers.has("content-type")) {
  #|            this.headers.set("content-type", "text/plain;charset=UTF-8");
  #|          }
  #|        } else {
  #|          this._rawBytes = toUint8Array(body);
  #|        }
  #|      }
  #|    }
  #|    get body() {
  #|      if (this._stream) return this._stream;
  #|      if (this._rawBytes !== null) {
  #|        this._stream = bytesToStream(this._rawBytes);
  #|        return this._stream;
  #|      }
  #|      return null;
  #|    }
  #|    async bytes() {
  #|      if (this.bodyUsed) throw new TypeError("Body has already been consumed");
  #|      this.bodyUsed = true;
  #|      if (this._stream) return readAllFromStream(this._stream);
  #|      return this._rawBytes ? this._rawBytes.slice() : new Uint8Array(0);
  #|    }
  #|    async arrayBuffer() {
  #|      const b = await this.bytes();
  #|      return b.buffer.slice(b.byteOffset, b.byteOffset + b.byteLength);
  #|    }
  #|    async text() {
  #|      return host.utf8_decode(await this.bytes(), false);
  #|    }
  #|    async json() {
  #|      return JSON.parse(await this.text());
  #|    }
  #|    clone() {
  #|      if (this.bodyUsed) throw new TypeError("Cannot clone consumed Response");
  #|      let clonedBody = this._rawBytes ? this._rawBytes.slice() : null;
  #|      if (this._stream) {
  #|        const [s1, s2] = this._stream.tee();
  #|        this._stream = s1;
  #|        clonedBody = s2;
  #|      }
  #|      return new Response(clonedBody, {
  #|        status: this.status,
  #|        statusText: this.statusText,
  #|        headers: this.headers,
  #|      });
  #|    }
  #|    static json(data, init = {}) {
  #|      const headers = new Headers(init && init.headers);
  #|      if (!headers.has("content-type")) {
  #|        headers.set("content-type", "application/json");
  #|      }
  #|      return new Response(JSON.stringify(data), {
  #|        status: init && init.status !== undefined ? init.status : 200,
  #|        statusText: init && init.statusText ? init.statusText : "",
  #|        headers,
  #|      });
  #|    }
  #|    static redirect(url, status = 302) {
  #|      const headers = new Headers({ location: String(url) });
  #|      return new Response(null, { status, headers });
  #|    }
  #|    static error() {
  #|      const r = new Response(null, { status: 0 });
  #|      r.type = "error";
  #|      return r;
  #|    }
  #|  }
  #|  globalThis.Request = Request;
  #|  globalThis.Response = Response;
  #|
  #|  // --- Web Crypto (host-accelerated via unmbt/webstd/crypto + OS CSPRNG) ---
  #|  function isIntegerTypedArray(v) {
  #|    return (
  #|      v instanceof Int8Array ||
  #|      v instanceof Uint8Array ||
  #|      v instanceof Uint8ClampedArray ||
  #|      v instanceof Int16Array ||
  #|      v instanceof Uint16Array ||
  #|      v instanceof Int32Array ||
  #|      v instanceof Uint32Array ||
  #|      (typeof BigInt64Array === "function" && v instanceof BigInt64Array) ||
  #|      (typeof BigUint64Array === "function" && v instanceof BigUint64Array)
  #|    );
  #|  }
  #|
  #|  function normalizeAlgName(alg) {
  #|    if (typeof alg === "string") return alg.toUpperCase();
  #|    if (alg && typeof alg === "object" && alg.name) return String(alg.name).toUpperCase();
  #|    return "";
  #|  }
  #|
  #|  function computeHmacSha256(key, data) {
  #|    if (!key || !(key._raw instanceof Uint8Array) || key._alg !== "HMAC" || key._hash !== "SHA-256") {
  #|      throw new TypeError("InvalidAccessError: invalid HMAC-SHA256 CryptoKey");
  #|    }
  #|    return host.hmac_sha256(key._raw, toUint8Array(data));
  #|  }
  #|
  #|  globalThis.crypto = {
  #|    getRandomValues(typedArray) {
  #|      if (!isIntegerTypedArray(typedArray)) {
  #|        throw new TypeError("TypeMismatchError: getRandomValues requires an integer TypedArray");
  #|      }
  #|      const rand = host.random_bytes(typedArray.byteLength);
  #|      new Uint8Array(
  #|        typedArray.buffer,
  #|        typedArray.byteOffset,
  #|        typedArray.byteLength
  #|      ).set(rand);
  #|      return typedArray;
  #|    },
  #|    randomUUID() {
  #|      return host.random_uuid();
  #|    },
  #|    subtle: {
  #|      async digest(algorithm, data) {
  #|        const name = normalizeAlgName(algorithm);
  #|        const res = host.digest(name, toUint8Array(data));
  #|        return res.buffer.slice(res.byteOffset, res.byteOffset + res.byteLength);
  #|      },
  #|      async importKey(format, keyData, algorithm, extractable, usages) {
  #|        if (format !== "raw") {
  #|          throw new Error("NotSupportedError: only raw key import is supported");
  #|        }
  #|        const algName = normalizeAlgName(algorithm);
  #|        if (algName !== "HMAC") {
  #|          throw new Error("NotSupportedError: only HMAC key import is supported");
  #|        }
  #|        const hashName =
  #|          algorithm && typeof algorithm === "object" && algorithm.hash
  #|            ? normalizeAlgName(algorithm.hash)
  #|            : "";
  #|        if (hashName !== "SHA-256") {
  #|          throw new Error("NotSupportedError: HMAC hash must be SHA-256");
  #|        }
  #|        if (!Array.isArray(usages) || usages.length === 0) {
  #|          throw new SyntaxError("Key usages must be a non-empty array");
  #|        }
  #|        const normUsages = [];
  #|        for (const u of usages) {
  #|          if (u !== "sign" && u !== "verify") {
  #|            throw new SyntaxError("Unsupported HMAC key usage: " + String(u));
  #|          }
  #|          if (!normUsages.includes(u)) normUsages.push(u);
  #|        }
  #|        return Object.freeze({
  #|          type: "secret",
  #|          extractable: Boolean(extractable),
  #|          algorithm: Object.freeze({ name: "HMAC", hash: Object.freeze({ name: "SHA-256" }) }),
  #|          usages: Object.freeze(normUsages),
  #|          _alg: "HMAC",
  #|          _hash: "SHA-256",
  #|          _raw: toUint8Array(keyData).slice(),
  #|        });
  #|      },
  #|      async sign(algorithm, key, data) {
  #|        if (normalizeAlgName(algorithm) !== "HMAC") {
  #|          throw new Error("NotSupportedError: only HMAC sign is supported");
  #|        }
  #|        if (!key || !Array.isArray(key.usages) || !key.usages.includes("sign")) {
  #|          throw new Error("InvalidAccessError: key does not permit 'sign' usage");
  #|        }
  #|        const sig = computeHmacSha256(key, data);
  #|        return sig.buffer.slice(sig.byteOffset, sig.byteOffset + sig.byteLength);
  #|      },
  #|      async verify(algorithm, key, signature, data) {
  #|        if (normalizeAlgName(algorithm) !== "HMAC") {
  #|          throw new Error("NotSupportedError: only HMAC verify is supported");
  #|        }
  #|        if (!key || !Array.isArray(key.usages) || !key.usages.includes("verify")) {
  #|          throw new Error("InvalidAccessError: key does not permit 'verify' usage");
  #|        }
  #|        const expected = computeHmacSha256(key, data);
  #|        return host.ct_equal(expected, toUint8Array(signature));
  #|      },
  #|    },
  #|  };
  #|
  #|  // --- Console / Performance / structuredClone ---
  #|  globalThis.console = {
  #|    log: (...a) => host.console_log("log", a.map(String).join(" ")),
  #|    info: (...a) => host.console_log("info", a.map(String).join(" ")),
  #|    warn: (...a) => host.console_log("warn", a.map(String).join(" ")),
  #|    error: (...a) => host.console_log("error", a.map(String).join(" ")),
  #|    debug: (...a) => host.console_log("debug", a.map(String).join(" ")),
  #|  };
  #|  globalThis.performance = {
  #|    now: () => host.now_ms(),
  #|  };
  #|  if (typeof globalThis.structuredClone !== "function") {
  #|    globalThis.structuredClone = (v) =>
  #|      v instanceof Uint8Array ? v.slice() : JSON.parse(JSON.stringify(v));
  #|  }
  #|
  #|  // --- Per-Request Fetch Queue & Host Runtime Bridge ---
  #|  P.acAbort = AbortController.prototype.abort;
  #|  P.rsGetReader = ReadableStream.prototype.getReader;
  #|  P.rdrRead = ReadableStreamDefaultReader.prototype.read;
  #|  P.rdrCancel = ReadableStreamDefaultReader.prototype.cancel;
  #|  P.ofz(P);
  #|
  #|  let __nextFetchId = 1;
  #|  const __pendingFetches = [];
  #|  const __inflightFetches = new P.Map();
  #|  const __requestAborts = new P.Map();
  #|
  #|  globalThis.fetch = function fetch(input, init) {
  #|    const req = input instanceof Request ? (init ? new Request(input, init) : input) : new Request(input, init);
  #|    if (req.signal && req.signal.aborted) {
  #|      return P.prej(req.signal.reason || new P.Err("AbortError"));
  #|    }
  #|    const id = __nextFetchId++;
  #|    const capturedAls = effectiveAlsSnapshot();
  #|    return new P.Pr((resolve, reject) => {
  #|      const onAbort = () => {
  #|        const entry = P.apply(P.mget, __inflightFetches, [id]);
  #|        if (entry) {
  #|          P.apply(P.mdel, __inflightFetches, [id]);
  #|          const prev = __alsSnapshot;
  #|          __alsSnapshot = entry.als;
  #|          try {
  #|            entry.reject(req.signal.reason || new P.Err("AbortError"));
  #|          } finally {
  #|            __alsSnapshot = prev;
  #|          }
  #|        }
  #|      };
  #|      if (req.signal) req.signal.addEventListener("abort", onAbort);
  #|      P.apply(P.mset, __inflightFetches, [id, { resolve, reject, als: capturedAls, signal: req.signal, onAbort }]);
  #|      const enqueue = (bodyBytes) => {
  #|        if (!P.apply(P.mhas, __inflightFetches, [id])) return;
  #|        const rec = P.oc(null);
  #|        rec.id = id;
  #|        rec.method = P.Str(req.method);
  #|        rec.url = P.Str(req.url);
  #|        rec.headersJson = P.js(P.apply(P.hdrEnt, req.headers, []));
  #|        rec.bodyBytes = bodyBytes || new P.U8(0);
  #|        P.apply(P.apush, __pendingFetches, [rec]);
  #|      };
  #|      if (req._stream) {
  #|        P.apply(P.then, readAllFromStream(req._stream), [
  #|          enqueue,
  #|          (err) => {
  #|            const entry = P.apply(P.mget, __inflightFetches, [id]);
  #|            if (entry) {
  #|              P.apply(P.mdel, __inflightFetches, [id]);
  #|              entry.reject(err);
  #|            }
  #|          },
  #|        ]);
  #|      } else {
  #|        enqueue(req._rawBytes);
  #|      }
  #|    });
  #|  };
  #|
  #|  const __cialloRuntime = {
  #|    invokeFetch(entryFetch, entryThis, method, url, headersJson, bodyBytes, reqId, envJson) {
  #|      __alsSnapshot = null;
  #|      clearAllActiveAsyncAls();
  #|      P.apply(P.mclr, __timers, []);
  #|      __pendingFetches.length = 0;
  #|      P.apply(P.mclr, __inflightFetches, []);
  #|      const ac = new AbortController();
  #|      P.apply(P.mset, __requestAborts, [reqId, ac]);
  #|      const headers = new Headers(headersJson ? P.jp(headersJson) : []);
  #|      const hasBody =
  #|        bodyBytes &&
  #|        bodyBytes.byteLength > 0 &&
  #|        method !== "GET" &&
  #|        method !== "HEAD";
  #|      const req = new Request(url, {
  #|        method,
  #|        headers,
  #|        body: hasBody ? bodyBytes : null,
  #|        signal: ac.signal,
  #|      });
  #|      const env = envJson ? P.jp(envJson) : {};
  #|      const ctx = {
  #|        waitUntil(_promise) {},
  #|        passThroughOnException() {},
  #|      };
  #|      try {
  #|        return P.pres(P.apply(entryFetch, entryThis, [req, env, ctx]));
  #|      } catch (err) {
  #|        return P.prej(err);
  #|      }
  #|    },
  #|    takePendingFetches() {
  #|      if (__pendingFetches.length === 0) return [];
  #|      return P.apply(P.asplice, __pendingFetches, [0, __pendingFetches.length]);
  #|    },
  #|    // Resolves a single fetch while leaving its captured ALS snapshot active
  #|    // so the host can drain native async/await microtasks under that
  #|    // exact snapshot, then call `clearAls()`.
  #|    resolveFetch(id, status, headersJson, bodyBytes) {
  #|      const entry = P.apply(P.mget, __inflightFetches, [id]);
  #|      if (!entry) return false;
  #|      P.apply(P.mdel, __inflightFetches, [id]);
  #|      if (entry.signal && entry.onAbort) {
  #|        P.apply(P.etRem, entry.signal, ["abort", entry.onAbort]);
  #|      }
  #|      const headers = new Headers(headersJson ? P.jp(headersJson) : []);
  #|      const resp = new Response(bodyBytes && bodyBytes.byteLength > 0 ? bodyBytes : null, {
  #|        status,
  #|        headers,
  #|      });
  #|      __alsSnapshot = entry.als;
  #|      entry.resolve(resp);
  #|      return true;
  #|    },
  #|    rejectFetch(id, message) {
  #|      const entry = P.apply(P.mget, __inflightFetches, [id]);
  #|      if (!entry) return false;
  #|      P.apply(P.mdel, __inflightFetches, [id]);
  #|      if (entry.signal && entry.onAbort) {
  #|        P.apply(P.etRem, entry.signal, ["abort", entry.onAbort]);
  #|      }
  #|      __alsSnapshot = entry.als;
  #|      entry.reject(new P.Err(P.Str(message)));
  #|      return true;
  #|    },
  #|    clearAls() {
  #|      __alsSnapshot = null;
  #|    },
  #|    inspectResponse(resp) {
  #|      if (!(resp instanceof Response)) {
  #|        throw new P.TErr("SSR fetch handler must return a Response instance");
  #|      }
  #|      const status = resp.status | 0;
  #|      const headersJson = P.js(P.apply(P.hdrEnt, resp.headers, []));
  #|      const out = P.oc(null);
  #|      out.status = status;
  #|      out.headersJson = headersJson;
  #|      if (resp._isStream && resp._stream) {
  #|        out.kind = "stream";
  #|        out.reader = resp._stream instanceof ReadableStream
  #|          ? P.apply(P.rsGetReader, resp._stream, [])
  #|          : resp._stream.getReader();
  #|        return out;
  #|      }
  #|      if (resp._rawBytes && resp._rawBytes.byteLength > 0) {
  #|        out.kind = "bytes";
  #|        out.bodyBytes = resp._rawBytes;
  #|        return out;
  #|      }
  #|      out.kind = "empty";
  #|      return out;
  #|    },
  #|    readStreamChunk(reader) {
  #|      if (reader && reader._stream) {
  #|        __alsSnapshot = reader._stream._als;
  #|      }
  #|      const readP = reader instanceof ReadableStreamDefaultReader
  #|        ? P.apply(P.rdrRead, reader, [])
  #|        : reader.read();
  #|      return P.apply(P.then, P.pres(readP), [
  #|        (res) => {
  #|          const rec = P.oc(null);
  #|          if (res && res.done) {
  #|            rec.done = true;
  #|            return rec;
  #|          }
  #|          rec.done = false;
  #|          rec.value = toUint8Array(res ? res.value : undefined);
  #|          return rec;
  #|        },
  #|      ]);
  #|    },
  #|    cancelStream(reader, reason) {
  #|      try {
  #|        if (reader) {
  #|          const p = reader instanceof ReadableStreamDefaultReader
  #|            ? P.apply(P.rdrCancel, reader, [reason])
  #|            : reader.cancel(reason);
  #|          if (p && typeof p.then === "function") {
  #|            P.apply(P.pcatch, P.pres(p), [() => {}]);
  #|          }
  #|        }
  #|      } catch (_) {}
  #|    },
  #|    abortRequest(reqId, reason) {
  #|      const ac = P.apply(P.mget, __requestAborts, [reqId]);
  #|      if (ac) {
  #|        P.apply(P.mdel, __requestAborts, [reqId]);
  #|        P.apply(P.acAbort, ac, [new P.Err(P.Str(reason || "Client disconnected"))]);
  #|      }
  #|    },
  #|    nextTimerDelayMs() {
  #|      if (P.apply(P.msz, __timers, []) === 0) return -1;
  #|      const now = host.now_ms();
  #|      let minDelay = Infinity;
  #|      const iter = P.apply(P.mvals, __timers, []);
  #|      for (let step = P.apply(P.mit, iter, []); !step.done; step = P.apply(P.mit, iter, [])) {
  #|        const t = step.value;
  #|        const d = t.dueAt - now;
  #|        if (d < minDelay) minDelay = d;
  #|      }
  #|      return minDelay <= 0 ? 0 : P.ceil(minDelay);
  #|    },
  #|    // Fires ONE due timer while leaving its captured ALS snapshot active so
  #|    // the host can immediately drain microtasks under that snapshot, then clearAls().
  #|    fireOneDueTimer() {
  #|      if (P.apply(P.msz, __timers, []) === 0) return false;
  #|      const now = host.now_ms();
  #|      const iter = P.apply(P.ment, __timers, []);
  #|      for (let step = P.apply(P.mit, iter, []); !step.done; step = P.apply(P.mit, iter, [])) {
  #|        const id = step.value[0];
  #|        const t = step.value[1];
  #|        if (t.dueAt <= now) {
  #|          if (t.intervalMs > 0) {
  #|            t.dueAt = now + t.intervalMs;
  #|          } else {
  #|            P.apply(P.mdel, __timers, [id]);
  #|          }
  #|          __alsSnapshot = t.als;
  #|          P.apply(t.fn, undefined, t.args);
  #|          return true;
  #|        }
  #|      }
  #|      return false;
  #|    },
  #|    resetRequestState(reqId) {
  #|      if (reqId !== undefined) {
  #|        const ac = P.apply(P.mget, __requestAborts, [reqId]);
  #|        if (ac) {
  #|          P.apply(P.mdel, __requestAborts, [reqId]);
  #|          P.apply(P.acAbort, ac, [new P.Err("Request ended")]);
  #|        }
  #|      }
  #|      const dirty =
  #|        __alsSnapshot !== null ||
  #|        P.apply(P.ssz, __alsWithActiveAsync, []) > 0 ||
  #|        P.apply(P.msz, __timers, []) > 0 ||
  #|        __pendingFetches.length > 0 ||
  #|        P.apply(P.msz, __inflightFetches, []) > 0;
  #|      __alsSnapshot = null;
  #|      clearAllActiveAsyncAls();
  #|      P.apply(P.mclr, __timers, []);
  #|      __pendingFetches.length = 0;
  #|      P.apply(P.mclr, __inflightFetches, []);
  #|      return !dirty;
  #|    },
  #|  };
  #|
  #|  P.odp(globalThis, "__ciallo_init_host", {
  #|    value: function __cialloInitHost(rawHost) {
  #|      if (__hostInitialized) {
  #|        throw new P.Err("__ciallo_init_host has already been called");
  #|      }
  #|      if (!rawHost || typeof rawHost !== "object") {
  #|        throw new P.TErr("__ciallo_init_host requires a host bindings object");
  #|      }
  #|      __hostInitialized = true;
  #|      host = P.ofz({
  #|        utf8_encode: rawHost.utf8_encode,
  #|        utf8_decode: rawHost.utf8_decode,
  #|        parse_url: rawHost.parse_url,
  #|        random_bytes: rawHost.random_bytes,
  #|        random_uuid: rawHost.random_uuid,
  #|        digest: rawHost.digest,
  #|        hmac_sha256: rawHost.hmac_sha256,
  #|        ct_equal: rawHost.ct_equal,
  #|        base64_encode: rawHost.base64_encode,
  #|        base64_decode: rawHost.base64_decode,
  #|        now_ms: rawHost.now_ms,
  #|        console_log: rawHost.console_log,
  #|      });
  #|      delete globalThis.__ciallo_init_host;
  #|      delete globalThis.__ciallo_host;
  #|      return __cialloRuntime;
  #|    },
  #|    writable: true,
  #|    configurable: true,
  #|    enumerable: false,
  #|  });
  #|})();
  #|
