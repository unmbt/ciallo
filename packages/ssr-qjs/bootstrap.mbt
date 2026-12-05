///|
/// Virtual ESM module source for `node:async_hooks` (`AsyncLocalStorage` backed by
/// single-request-exclusive `Lease[QjsWorker]` snapshot propagation).
let node_async_hooks_esm_source : String =
  #|export const AsyncLocalStorage = globalThis.__ciallo_als_class;
  #|export default { AsyncLocalStorage };
  #|

///|
/// Host-accelerated WinterCG bootstrap script evaluated once per `QjsWorker` initialization
/// (precompiled once to QuickJS bytecode and mounted with `rom_data=true`).
/// Snapshots and freezes all host callbacks into a private closure and deletes
/// `globalThis.__ciallo_host` immediately so user scripts cannot tamper with host functions.
let wintercg_bootstrap_js : String =
  #|(function () {
  #|  const rawHost = globalThis.__ciallo_host;
  #|  const host = Object.freeze({
  #|    utf8_encode: rawHost.utf8_encode,
  #|    utf8_decode: rawHost.utf8_decode,
  #|    parse_url: rawHost.parse_url,
  #|    random_bytes: rawHost.random_bytes,
  #|    random_uuid: rawHost.random_uuid,
  #|    digest: rawHost.digest,
  #|    hmac_sha256: rawHost.hmac_sha256,
  #|    ct_equal: rawHost.ct_equal,
  #|    base64_encode: rawHost.base64_encode,
  #|    base64_decode: rawHost.base64_decode,
  #|    now_ms: rawHost.now_ms,
  #|    console_log: rawHost.console_log,
  #|  });
  #|  delete globalThis.__ciallo_host;
  #|
  #|  // --- AsyncLocalStorage (strict synchronous restore + per-fetch/timer/stream/Promise propagation) ---
  #|  let __alsSnapshot = null;
  #|  const _origThen = Promise.prototype.then;
  #|  Promise.prototype.then = function (onFulfilled, onRejected) {
  #|    const captured = __alsSnapshot;
  #|    const wrap = (fn) =>
  #|      typeof fn !== "function"
  #|        ? fn
  #|        : function (...args) {
  #|            const prev = __alsSnapshot;
  #|            __alsSnapshot = captured;
  #|            try {
  #|              return fn.apply(this, args);
  #|            } finally {
  #|              __alsSnapshot = prev;
  #|            }
  #|          };
  #|    return _origThen.call(this, wrap(onFulfilled), wrap(onRejected));
  #|  };
  #|
  #|  class AsyncLocalStorage {
  #|    getStore() {
  #|      return __alsSnapshot ? __alsSnapshot.get(this) : undefined;
  #|    }
  #|    run(store, callback, ...args) {
  #|      const prev = __alsSnapshot;
  #|      const next = new Map(prev || undefined);
  #|      next.set(this, store);
  #|      __alsSnapshot = next;
  #|      try {
  #|        return callback(...args);
  #|      } finally {
  #|        __alsSnapshot = prev;
  #|      }
  #|    }
  #|    exit(callback, ...args) {
  #|      const prev = __alsSnapshot;
  #|      const next = new Map(prev || undefined);
  #|      next.delete(this);
  #|      __alsSnapshot = next;
  #|      try {
  #|        return callback(...args);
  #|      } finally {
  #|        __alsSnapshot = prev;
  #|      }
  #|    }
  #|    enterWith(store) {
  #|      const next = new Map(__alsSnapshot || undefined);
  #|      next.set(this, store);
  #|      __alsSnapshot = next;
  #|    }
  #|    disable() {
  #|      if (__alsSnapshot) {
  #|        const next = new Map(__alsSnapshot);
  #|        next.delete(this);
  #|        __alsSnapshot = next;
  #|      }
  #|    }
  #|  }
  #|  Object.defineProperty(globalThis, "__ciallo_als_class", {
  #|    value: AsyncLocalStorage,
  #|    writable: false,
  #|    configurable: false,
  #|    enumerable: false,
  #|  });
  #|
  #|  // --- Microtask & Host-Pumped Timers (bounded to prevent timer-flood DoS) ---
  #|  globalThis.queueMicrotask = function queueMicrotask(fn) {
  #|    if (typeof fn !== "function") {
  #|      throw new TypeError("queueMicrotask requires a function");
  #|    }
  #|    const captured = __alsSnapshot;
  #|    Promise.resolve().then(() => {
  #|      const prev = __alsSnapshot;
  #|      __alsSnapshot = captured;
  #|      try {
  #|        fn();
  #|      } finally {
  #|        __alsSnapshot = prev;
  #|      }
  #|    });
  #|  };
  #|
  #|  const MAX_TIMERS = 1024;
  #|  let __nextTimerId = 1;
  #|  const __timers = new Map();
  #|  globalThis.setTimeout = function setTimeout(fn, delay, ...args) {
  #|    if (typeof fn !== "function") {
  #|      throw new TypeError("setTimeout callback must be a function");
  #|    }
  #|    if (__timers.size >= MAX_TIMERS) {
  #|      throw new RangeError("Too many active timers in SSR request");
  #|    }
  #|    const id = __nextTimerId++;
  #|    const ms = Math.max(0, Number(delay) || 0);
  #|    const dueAt = host.now_ms() + ms;
  #|    __timers.set(id, { id, fn, args, dueAt, als: __alsSnapshot });
  #|    return id;
  #|  };
  #|  globalThis.clearTimeout = function clearTimeout(id) {
  #|    __timers.delete(id);
  #|  };
  #|
  #|  // --- TextEncoder / TextDecoder ---
  #|  function toUint8Array(input) {
  #|    if (input == null) return new Uint8Array(0);
  #|    if (input instanceof Uint8Array) return input;
  #|    if (input instanceof ArrayBuffer) return new Uint8Array(input);
  #|    if (ArrayBuffer.isView(input)) {
  #|      return new Uint8Array(input.buffer, input.byteOffset, input.byteLength);
  #|    }
  #|    if (typeof input === "string") return host.utf8_encode(input);
  #|    return host.utf8_encode(String(input));
  #|  }
  #|
  #|  class TextEncoder {
  #|    get encoding() {
  #|      return "utf-8";
  #|    }
  #|    encode(input = "") {
  #|      return host.utf8_encode(String(input));
  #|    }
  #|    encodeInto(source, destination) {
  #|      const encoded = host.utf8_encode(String(source));
  #|      const written = Math.min(encoded.byteLength, destination.byteLength);
  #|      destination.set(encoded.subarray(0, written));
  #|      return { read: source.length, written };
  #|    }
  #|  }
  #|
  #|  class TextDecoder {
  #|    constructor(label = "utf-8", options = {}) {
  #|      const norm = String(label || "utf-8").trim().toLowerCase();
  #|      if (norm !== "utf-8" && norm !== "utf8" && norm !== "unicode-1-1-utf-8") {
  #|        throw new RangeError("Unsupported TextDecoder encoding: " + label);
  #|      }
  #|      this.encoding = "utf-8";
  #|      this.fatal = Boolean(options && options.fatal);
  #|      this.ignoreBOM = Boolean(options && options.ignoreBOM);
  #|    }
  #|    decode(input) {
  #|      if (input == null) return "";
  #|      const bytes = toUint8Array(input);
  #|      let text = host.utf8_decode(bytes, this.fatal);
  #|      if (!this.ignoreBOM && text.charCodeAt(0) === 0xfeff) {
  #|        text = text.slice(1);
  #|      }
  #|      return text;
  #|    }
  #|  }
  #|  globalThis.TextEncoder = TextEncoder;
  #|  globalThis.TextDecoder = TextDecoder;
  #|
  #|  // --- btoa / atob ---
  #|  globalThis.btoa = function btoa(str) {
  #|    const s = String(str);
  #|    const bytes = new Uint8Array(s.length);
  #|    for (let i = 0; i < s.length; i++) {
  #|      const c = s.charCodeAt(i);
  #|      if (c > 0xff) {
  #|        throw new Error("InvalidCharacterError: btoa only accepts Latin-1 strings");
  #|      }
  #|      bytes[i] = c;
  #|    }
  #|    return host.base64_encode(bytes);
  #|  };
  #|  globalThis.atob = function atob(b64) {
  #|    let cleaned = String(b64).replace(/[\t\n\f\r ]+/g, "");
  #|    const rem = cleaned.length % 4;
  #|    if (rem === 1) {
  #|      throw new Error("InvalidCharacterError: invalid base64 length");
  #|    }
  #|    if (rem === 2) cleaned += "==";
  #|    else if (rem === 3) cleaned += "=";
  #|    const bytes = host.base64_decode(cleaned);
  #|    let out = "";
  #|    for (let i = 0; i < bytes.length; i++) {
  #|      out += String.fromCharCode(bytes[i]);
  #|    }
  #|    return out;
  #|  };
  #|
  #|  // --- URLSearchParams & URL ---
  #|  function encodeQueryComp(s) {
  #|    return encodeURIComponent(String(s)).replace(/%20/g, "+");
  #|  }
  #|  function decodeQueryComp(s) {
  #|    try {
  #|      return decodeURIComponent(String(s).replace(/\+/g, " "));
  #|    } catch (_) {
  #|      return String(s).replace(/\+/g, " ");
  #|    }
  #|  }
  #|
  #|  class URLSearchParams {
  #|    constructor(init = "", onChange = null) {
  #|      this._entries = [];
  #|      this._onChange = onChange;
  #|      if (init instanceof URLSearchParams) {
  #|        for (const [k, v] of init._entries) this._entries.push([k, v]);
  #|      } else if (Array.isArray(init)) {
  #|        for (const pair of init) {
  #|          if (!Array.isArray(pair) || pair.length !== 2) {
  #|            throw new TypeError("URLSearchParams entry must be [key, value]");
  #|          }
  #|          this._entries.push([String(pair[0]), String(pair[1])]);
  #|        }
  #|      } else if (init && typeof init === "object") {
  #|        for (const k of Object.keys(init)) {
  #|          this._entries.push([String(k), String(init[k])]);
  #|        }
  #|      } else if (typeof init === "string") {
  #|        const q = init.startsWith("?") ? init.slice(1) : init;
  #|        if (q.length > 0) {
  #|          for (const part of q.split("&")) {
  #|            if (part.length === 0) continue;
  #|            const eq = part.indexOf("=");
  #|            if (eq === -1) {
  #|              this._entries.push([decodeQueryComp(part), ""]);
  #|            } else {
  #|              this._entries.push([
  #|                decodeQueryComp(part.slice(0, eq)),
  #|                decodeQueryComp(part.slice(eq + 1)),
  #|              ]);
  #|            }
  #|          }
  #|        }
  #|      }
  #|    }
  #|    _notify() {
  #|      if (typeof this._onChange === "function") this._onChange();
  #|    }
  #|    get size() {
  #|      return this._entries.length;
  #|    }
  #|    append(name, value) {
  #|      this._entries.push([String(name), String(value)]);
  #|      this._notify();
  #|    }
  #|    delete(name, value) {
  #|      const k = String(name);
  #|      const hasVal = value !== undefined;
  #|      const v = hasVal ? String(value) : "";
  #|      this._entries = this._entries.filter(([ek, ev]) =>
  #|        hasVal ? !(ek === k && ev === v) : ek !== k
  #|      );
  #|      this._notify();
  #|    }
  #|    get(name) {
  #|      const k = String(name);
  #|      for (const [ek, ev] of this._entries) {
  #|        if (ek === k) return ev;
  #|      }
  #|      return null;
  #|    }
  #|    getAll(name) {
  #|      const k = String(name);
  #|      const res = [];
  #|      for (const [ek, ev] of this._entries) {
  #|        if (ek === k) res.push(ev);
  #|      }
  #|      return res;
  #|    }
  #|    has(name, value) {
  #|      const k = String(name);
  #|      const hasVal = value !== undefined;
  #|      const v = hasVal ? String(value) : "";
  #|      for (const [ek, ev] of this._entries) {
  #|        if (ek === k && (!hasVal || ev === v)) return true;
  #|      }
  #|      return false;
  #|    }
  #|    set(name, value) {
  #|      const k = String(name);
  #|      const v = String(value);
  #|      let replaced = false;
  #|      const next = [];
  #|      for (const [ek, ev] of this._entries) {
  #|        if (ek === k) {
  #|          if (!replaced) {
  #|            next.push([k, v]);
  #|            replaced = true;
  #|          }
  #|        } else {
  #|          next.push([ek, ev]);
  #|        }
  #|      }
  #|      if (!replaced) next.push([k, v]);
  #|      this._entries = next;
  #|      this._notify();
  #|    }
  #|    sort() {
  #|      this._entries.sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  #|      this._notify();
  #|    }
  #|    entries() {
  #|      return this._entries.map(([k, v]) => [k, v])[Symbol.iterator]();
  #|    }
  #|    keys() {
  #|      return this._entries.map(([k]) => k)[Symbol.iterator]();
  #|    }
  #|    values() {
  #|      return this._entries.map(([, v]) => v)[Symbol.iterator]();
  #|    }
  #|    forEach(cb, thisArg) {
  #|      for (const [k, v] of this._entries) cb.call(thisArg, v, k, this);
  #|    }
  #|    [Symbol.iterator]() {
  #|      return this.entries();
  #|    }
  #|    toString() {
  #|      return this._entries
  #|        .map(([k, v]) => encodeQueryComp(k) + "=" + encodeQueryComp(v))
  #|        .join("&");
  #|    }
  #|  }
  #|
  #|  class URL {
  #|    constructor(url, base) {
  #|      const [scheme, hostPart, hostname, port, pathname, search, hash] =
  #|        host.parse_url(String(url), base === undefined ? undefined : String(base));
  #|      this._scheme = scheme;
  #|      this._host = hostPart;
  #|      this._hostname = hostname;
  #|      this._port = port;
  #|      this._pathname = pathname;
  #|      this._search = search;
  #|      this._hash = hash;
  #|      this._searchParams = new URLSearchParams(search, () => {
  #|        const s = this._searchParams.toString();
  #|        this._search = s.length > 0 ? "?" + s : "";
  #|      });
  #|    }
  #|    get protocol() {
  #|      return this._scheme + ":";
  #|    }
  #|    set protocol(v) {
  #|      this._scheme = String(v).replace(/:$/, "").toLowerCase();
  #|    }
  #|    get host() {
  #|      return this._host;
  #|    }
  #|    set host(v) {
  #|      const parsed = new URL(this._scheme + "://" + String(v) + this._pathname);
  #|      this._host = parsed._host;
  #|      this._hostname = parsed._hostname;
  #|      this._port = parsed._port;
  #|    }
  #|    get hostname() {
  #|      return this._hostname;
  #|    }
  #|    get port() {
  #|      return this._port;
  #|    }
  #|    get origin() {
  #|      return this._scheme + "://" + this._host;
  #|    }
  #|    get pathname() {
  #|      return this._pathname;
  #|    }
  #|    set pathname(v) {
  #|      const s = String(v);
  #|      this._pathname = s.startsWith("/") ? s : "/" + s;
  #|    }
  #|    get search() {
  #|      return this._search;
  #|    }
  #|    set search(v) {
  #|      const s = String(v);
  #|      this._search = s.length === 0 ? "" : s.startsWith("?") ? s : "?" + s;
  #|      this._searchParams = new URLSearchParams(this._search, () => {
  #|        const next = this._searchParams.toString();
  #|        this._search = next.length > 0 ? "?" + next : "";
  #|      });
  #|    }
  #|    get searchParams() {
  #|      return this._searchParams;
  #|    }
  #|    get hash() {
  #|      return this._hash;
  #|    }
  #|    set hash(v) {
  #|      const s = String(v);
  #|      this._hash = s.length === 0 ? "" : s.startsWith("#") ? s : "#" + s;
  #|    }
  #|    get href() {
  #|      return this.origin + this._pathname + this._search + this._hash;
  #|    }
  #|    toString() {
  #|      return this.href;
  #|    }
  #|    toJSON() {
  #|      return this.href;
  #|    }
  #|  }
  #|  globalThis.URLSearchParams = URLSearchParams;
  #|  globalThis.URL = URL;
  #|
  #|  // --- Headers ---
  #|  class Headers {
  #|    constructor(init) {
  #|      this._map = new Map();
  #|      this._setCookies = [];
  #|      if (init instanceof Headers) {
  #|        for (const [k, v] of init.entries()) this.append(k, v);
  #|      } else if (Array.isArray(init)) {
  #|        for (const pair of init) {
  #|          if (Array.isArray(pair) && pair.length >= 2) {
  #|            this.append(pair[0], pair[1]);
  #|          }
  #|        }
  #|      } else if (init && typeof init === "object") {
  #|        for (const k of Object.keys(init)) {
  #|          this.append(k, init[k]);
  #|        }
  #|      }
  #|    }
  #|    append(name, value) {
  #|      const k = String(name).toLowerCase();
  #|      const v = String(value);
  #|      if (k === "set-cookie") {
  #|        this._setCookies.push(v);
  #|        return;
  #|      }
  #|      if (this._map.has(k)) {
  #|        this._map.set(k, this._map.get(k) + ", " + v);
  #|      } else {
  #|        this._map.set(k, v);
  #|      }
  #|    }
  #|    set(name, value) {
  #|      const k = String(name).toLowerCase();
  #|      const v = String(value);
  #|      if (k === "set-cookie") {
  #|        this._setCookies = [v];
  #|        return;
  #|      }
  #|      this._map.set(k, v);
  #|    }
  #|    get(name) {
  #|      const k = String(name).toLowerCase();
  #|      if (k === "set-cookie") {
  #|        return this._setCookies.length > 0 ? this._setCookies.join(", ") : null;
  #|      }
  #|      return this._map.has(k) ? this._map.get(k) : null;
  #|    }
  #|    getSetCookie() {
  #|      return this._setCookies.slice();
  #|    }
  #|    has(name) {
  #|      const k = String(name).toLowerCase();
  #|      return k === "set-cookie" ? this._setCookies.length > 0 : this._map.has(k);
  #|    }
  #|    delete(name) {
  #|      const k = String(name).toLowerCase();
  #|      if (k === "set-cookie") {
  #|        this._setCookies = [];
  #|      } else {
  #|        this._map.delete(k);
  #|      }
  #|    }
  #|    _allEntries() {
  #|      const list = [];
  #|      for (const [k, v] of this._map.entries()) list.push([k, v]);
  #|      for (const c of this._setCookies) list.push(["set-cookie", c]);
  #|      return list;
  #|    }
  #|    entries() {
  #|      return this._allEntries()[Symbol.iterator]();
  #|    }
  #|    keys() {
  #|      return this._allEntries().map(([k]) => k)[Symbol.iterator]();
  #|    }
  #|    values() {
  #|      return this._allEntries().map(([, v]) => v)[Symbol.iterator]();
  #|    }
  #|    forEach(cb, thisArg) {
  #|      for (const [k, v] of this._allEntries()) cb.call(thisArg, v, k, this);
  #|    }
  #|    [Symbol.iterator]() {
  #|      return this.entries();
  #|    }
  #|  }
  #|  globalThis.Headers = Headers;
  #|
  #|  // --- AbortSignal / AbortController ---
  #|  class AbortSignal {
  #|    constructor() {
  #|      this.aborted = false;
  #|      this.reason = undefined;
  #|      this.onabort = null;
  #|      this._listeners = new Set();
  #|    }
  #|    addEventListener(type, listener) {
  #|      if (type === "abort" && typeof listener === "function") {
  #|        this._listeners.add(listener);
  #|      }
  #|    }
  #|    removeEventListener(type, listener) {
  #|      if (type === "abort") this._listeners.delete(listener);
  #|    }
  #|    throwIfAborted() {
  #|      if (this.aborted) throw this.reason;
  #|    }
  #|    _triggerAbort(reason) {
  #|      if (this.aborted) return;
  #|      this.aborted = true;
  #|      this.reason =
  #|        reason !== undefined ? reason : new Error("AbortError: The operation was aborted");
  #|      const evt = { type: "abort", target: this };
  #|      if (typeof this.onabort === "function") {
  #|        try {
  #|          this.onabort(evt);
  #|        } catch (_) {}
  #|      }
  #|      for (const fn of Array.from(this._listeners)) {
  #|        try {
  #|          fn.call(this, evt);
  #|        } catch (_) {}
  #|      }
  #|      this._listeners.clear();
  #|    }
  #|    static abort(reason) {
  #|      const sig = new AbortSignal();
  #|      sig._triggerAbort(reason);
  #|      return sig;
  #|    }
  #|  }
  #|
  #|  class AbortController {
  #|    constructor() {
  #|      this.signal = new AbortSignal();
  #|    }
  #|    abort(reason) {
  #|      this.signal._triggerAbort(reason);
  #|    }
  #|  }
  #|  globalThis.AbortSignal = AbortSignal;
  #|  globalThis.AbortController = AbortController;
  #|
  #|  // --- ReadableStream / WritableStream / TransformStream ---
  #|  class ReadableStreamDefaultReader {
  #|    constructor(stream) {
  #|      if (stream.locked) {
  #|        throw new TypeError("ReadableStream is already locked to a reader");
  #|      }
  #|      this._stream = stream;
  #|      stream._reader = this;
  #|      this.closed = new Promise((resolve, reject) => {
  #|        this._resolveClosed = resolve;
  #|        this._rejectClosed = reject;
  #|      });
  #|      this.closed.catch(() => {});
  #|      if (stream._state === "closed") {
  #|        this._resolveClosed();
  #|      } else if (stream._state === "errored") {
  #|        this._rejectClosed(stream._storedError);
  #|      }
  #|    }
  #|    read() {
  #|      if (!this._stream) {
  #|        return Promise.reject(new TypeError("Reader lock has been released"));
  #|      }
  #|      return this._stream._read();
  #|    }
  #|    cancel(reason) {
  #|      if (!this._stream) return Promise.resolve();
  #|      return this._stream._cancel(reason);
  #|    }
  #|    releaseLock() {
  #|      if (this._stream) {
  #|        this._stream._reader = null;
  #|        this._stream = null;
  #|      }
  #|    }
  #|  }
  #|
  #|  class ReadableStream {
  #|    constructor(underlyingSource = {}) {
  #|      this._source = underlyingSource || {};
  #|      this._als = __alsSnapshot;
  #|      this._queue = [];
  #|      this._pendingReads = [];
  #|      this._state = "readable";
  #|      this._storedError = undefined;
  #|      this._reader = null;
  #|      this._pulling = false;
  #|      const self = this;
  #|      this._controller = {
  #|        get desiredSize() {
  #|          if (self._state === "errored") return null;
  #|          if (self._state === "closed") return 0;
  #|          return Math.max(0, 1 - self._queue.length);
  #|        },
  #|        enqueue(chunk) {
  #|          if (self._state !== "readable") return;
  #|          const norm = chunk instanceof Uint8Array ? chunk : toUint8Array(chunk);
  #|          if (self._pendingReads.length > 0) {
  #|            const { resolve } = self._pendingReads.shift();
  #|            resolve({ value: norm, done: false });
  #|          } else {
  #|            self._queue.push(norm);
  #|          }
  #|        },
  #|        close() {
  #|          if (self._state !== "readable") return;
  #|          self._state = "closed";
  #|          while (self._pendingReads.length > 0) {
  #|            const { resolve } = self._pendingReads.shift();
  #|            resolve({ value: undefined, done: true });
  #|          }
  #|          if (self._reader) self._reader._resolveClosed();
  #|        },
  #|        error(err) {
  #|          if (self._state !== "readable") return;
  #|          self._state = "errored";
  #|          self._storedError = err;
  #|          self._queue = [];
  #|          while (self._pendingReads.length > 0) {
  #|            const { reject } = self._pendingReads.shift();
  #|            reject(err);
  #|          }
  #|          if (self._reader) self._reader._rejectClosed(err);
  #|        },
  #|      };
  #|      if (typeof this._source.start === "function") {
  #|        try {
  #|          const res = this._source.start(this._controller);
  #|          if (res && typeof res.then === "function") {
  #|            res.catch((err) => this._controller.error(err));
  #|          }
  #|        } catch (err) {
  #|          this._controller.error(err);
  #|        }
  #|      }
  #|    }
  #|    get locked() {
  #|      return this._reader !== null;
  #|    }
  #|    getReader() {
  #|      return new ReadableStreamDefaultReader(this);
  #|    }
  #|    _read() {
  #|      if (this._queue.length > 0) {
  #|        return Promise.resolve({ value: this._queue.shift(), done: false });
  #|      }
  #|      if (this._state === "closed") {
  #|        return Promise.resolve({ value: undefined, done: true });
  #|      }
  #|      if (this._state === "errored") {
  #|        return Promise.reject(this._storedError);
  #|      }
  #|      const p = new Promise((resolve, reject) => {
  #|        this._pendingReads.push({ resolve, reject });
  #|      });
  #|      if (typeof this._source.pull === "function" && !this._pulling) {
  #|        this._pulling = true;
  #|        const capturedAls = this._als;
  #|        Promise.resolve()
  #|          .then(() => {
  #|            const prev = __alsSnapshot;
  #|            __alsSnapshot = capturedAls;
  #|            try {
  #|              return this._source.pull(this._controller);
  #|            } finally {
  #|              __alsSnapshot = prev;
  #|            }
  #|          })
  #|          .catch((err) => this._controller.error(err))
  #|          .finally(() => {
  #|            this._pulling = false;
  #|          });
  #|      }
  #|      return p;
  #|    }
  #|    _cancel(reason) {
  #|      if (this._state !== "readable") return Promise.resolve();
  #|      this._state = "closed";
  #|      this._queue = [];
  #|      while (this._pendingReads.length > 0) {
  #|        const { resolve } = this._pendingReads.shift();
  #|        resolve({ value: undefined, done: true });
  #|      }
  #|      if (this._reader) this._reader._resolveClosed();
  #|      if (typeof this._source.cancel === "function") {
  #|        const prev = __alsSnapshot;
  #|        __alsSnapshot = this._als;
  #|        try {
  #|          return Promise.resolve(this._source.cancel(reason));
  #|        } catch (err) {
  #|          return Promise.reject(err);
  #|        } finally {
  #|          __alsSnapshot = prev;
  #|        }
  #|      }
  #|      return Promise.resolve();
  #|    }
  #|    cancel(reason) {
  #|      return this._cancel(reason);
  #|    }
  #|    pipeThrough(transform) {
  #|      this.pipeTo(transform.writable).catch(() => {});
  #|      return transform.readable;
  #|    }
  #|    async pipeTo(writable) {
  #|      const reader = this.getReader();
  #|      const writer = writable.getWriter();
  #|      try {
  #|        while (true) {
  #|          const { done, value } = await reader.read();
  #|          if (done) break;
  #|          await writer.write(value);
  #|        }
  #|        await writer.close();
  #|      } catch (err) {
  #|        await writer.abort(err);
  #|        throw err;
  #|      } finally {
  #|        reader.releaseLock();
  #|        writer.releaseLock();
  #|      }
  #|    }
  #|    async *[Symbol.asyncIterator]() {
  #|      const reader = this.getReader();
  #|      try {
  #|        while (true) {
  #|          const { done, value } = await reader.read();
  #|          if (done) return;
  #|          yield value;
  #|        }
  #|      } finally {
  #|        reader.releaseLock();
  #|      }
  #|    }
  #|  }
  #|
  #|  class WritableStream {
  #|    constructor(sink = {}) {
  #|      this._sink = sink || {};
  #|      this._locked = false;
  #|    }
  #|    get locked() {
  #|      return this._locked;
  #|    }
  #|    getWriter() {
  #|      if (this._locked) throw new TypeError("WritableStream is locked");
  #|      this._locked = true;
  #|      const self = this;
  #|      return {
  #|        write(chunk) {
  #|          return typeof self._sink.write === "function"
  #|            ? Promise.resolve(self._sink.write(chunk))
  #|            : Promise.resolve();
  #|        },
  #|        close() {
  #|          return typeof self._sink.close === "function"
  #|            ? Promise.resolve(self._sink.close())
  #|            : Promise.resolve();
  #|        },
  #|        abort(reason) {
  #|          return typeof self._sink.abort === "function"
  #|            ? Promise.resolve(self._sink.abort(reason))
  #|            : Promise.resolve();
  #|        },
  #|        releaseLock() {
  #|          self._locked = false;
  #|        },
  #|      };
  #|    }
  #|  }
  #|
  #|  class TransformStream {
  #|    constructor(transformer = {}) {
  #|      let readableController = null;
  #|      this.readable = new ReadableStream({
  #|        start(controller) {
  #|          readableController = controller;
  #|        },
  #|      });
  #|      this.writable = new WritableStream({
  #|        write(chunk) {
  #|          if (typeof transformer.transform === "function") {
  #|            return transformer.transform(chunk, readableController);
  #|          }
  #|          readableController.enqueue(chunk);
  #|        },
  #|        close() {
  #|          if (typeof transformer.flush === "function") {
  #|            return Promise.resolve(transformer.flush(readableController)).then(() =>
  #|              readableController.close()
  #|            );
  #|          }
  #|          readableController.close();
  #|        },
  #|        abort(reason) {
  #|          readableController.error(reason);
  #|        },
  #|      });
  #|    }
  #|  }
  #|  globalThis.ReadableStream = ReadableStream;
  #|  globalThis.WritableStream = WritableStream;
  #|  globalThis.TransformStream = TransformStream;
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
  #|      return new Request(this.url, {
  #|        method: this.method,
  #|        headers: this.headers,
  #|        body: this._rawBytes ? this._rawBytes.slice() : this._stream,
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
  #|      return new Response(this._rawBytes ? this._rawBytes.slice() : this._stream, {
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
  #|  let __nextFetchId = 1;
  #|  const __pendingFetches = [];
  #|  const __inflightFetches = new Map();
  #|  const __requestAborts = new Map();
  #|
  #|  globalThis.fetch = function fetch(input, init) {
  #|    const req = input instanceof Request ? (init ? new Request(input, init) : input) : new Request(input, init);
  #|    if (req.signal && req.signal.aborted) {
  #|      return Promise.reject(req.signal.reason || new Error("AbortError"));
  #|    }
  #|    const id = __nextFetchId++;
  #|    const capturedAls = __alsSnapshot;
  #|    return new Promise((resolve, reject) => {
  #|      const onAbort = () => {
  #|        const entry = __inflightFetches.get(id);
  #|        if (entry) {
  #|          __inflightFetches.delete(id);
  #|          const prev = __alsSnapshot;
  #|          __alsSnapshot = entry.als;
  #|          try {
  #|            entry.reject(req.signal.reason || new Error("AbortError"));
  #|          } finally {
  #|            __alsSnapshot = prev;
  #|          }
  #|        }
  #|      };
  #|      if (req.signal) req.signal.addEventListener("abort", onAbort);
  #|      __inflightFetches.set(id, { resolve, reject, als: capturedAls, signal: req.signal, onAbort });
  #|      const enqueue = (bodyBytes) => {
  #|        if (!__inflightFetches.has(id)) return;
  #|        __pendingFetches.push({
  #|          id,
  #|          method: req.method,
  #|          url: req.url,
  #|          headersJson: JSON.stringify(req.headers._allEntries()),
  #|          bodyBytes: bodyBytes || new Uint8Array(0),
  #|        });
  #|      };
  #|      if (req._stream) {
  #|        readAllFromStream(req._stream).then(enqueue, (err) => {
  #|          const entry = __inflightFetches.get(id);
  #|          if (entry) {
  #|            __inflightFetches.delete(id);
  #|            entry.reject(err);
  #|          }
  #|        });
  #|      } else {
  #|        enqueue(req._rawBytes);
  #|      }
  #|    });
  #|  };
  #|
  #|  globalThis.__ciallo_runtime = {
  #|    invokeFetch(entryFetch, entryThis, method, url, headersJson, bodyBytes, reqId, envJson) {
  #|      __alsSnapshot = null;
  #|      const ac = new AbortController();
  #|      __requestAborts.set(reqId, ac);
  #|      const headers = new Headers(headersJson ? JSON.parse(headersJson) : []);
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
  #|      const env = envJson ? JSON.parse(envJson) : {};
  #|      const ctx = {
  #|        waitUntil(_promise) {},
  #|        passThroughOnException() {},
  #|      };
  #|      try {
  #|        return Promise.resolve(entryFetch.call(entryThis, req, env, ctx));
  #|      } catch (err) {
  #|        return Promise.reject(err);
  #|      }
  #|    },
  #|    takePendingFetches() {
  #|      if (__pendingFetches.length === 0) return [];
  #|      return __pendingFetches.splice(0, __pendingFetches.length);
  #|    },
  #|    // Resolves a single fetch while leaving its captured ALS snapshot active
  #|    // so the host can drain native QuickJS `async`/`await` microtasks under that
  #|    // exact snapshot, then call `clearAls()`.
  #|    resolveFetch(id, status, headersJson, bodyBytes) {
  #|      const entry = __inflightFetches.get(id);
  #|      if (!entry) return false;
  #|      __inflightFetches.delete(id);
  #|      if (entry.signal && entry.onAbort) {
  #|        entry.signal.removeEventListener("abort", entry.onAbort);
  #|      }
  #|      const headers = new Headers(headersJson ? JSON.parse(headersJson) : []);
  #|      const resp = new Response(bodyBytes && bodyBytes.byteLength > 0 ? bodyBytes : null, {
  #|        status,
  #|        headers,
  #|      });
  #|      __alsSnapshot = entry.als;
  #|      entry.resolve(resp);
  #|      return true;
  #|    },
  #|    rejectFetch(id, message) {
  #|      const entry = __inflightFetches.get(id);
  #|      if (!entry) return false;
  #|      __inflightFetches.delete(id);
  #|      if (entry.signal && entry.onAbort) {
  #|        entry.signal.removeEventListener("abort", entry.onAbort);
  #|      }
  #|      __alsSnapshot = entry.als;
  #|      entry.reject(new Error(String(message)));
  #|      return true;
  #|    },
  #|    clearAls() {
  #|      __alsSnapshot = null;
  #|    },
  #|    inspectResponse(resp) {
  #|      if (!(resp instanceof Response)) {
  #|        throw new TypeError("SSR fetch handler must return a Response instance");
  #|      }
  #|      const status = resp.status | 0;
  #|      const headersJson = JSON.stringify(resp.headers._allEntries());
  #|      if (resp._isStream && resp._stream) {
  #|        return {
  #|          kind: "stream",
  #|          status,
  #|          headersJson,
  #|          reader: resp._stream.getReader(),
  #|        };
  #|      }
  #|      if (resp._rawBytes && resp._rawBytes.byteLength > 0) {
  #|        return {
  #|          kind: "bytes",
  #|          status,
  #|          headersJson,
  #|          bodyBytes: resp._rawBytes,
  #|        };
  #|      }
  #|      return {
  #|        kind: "empty",
  #|        status,
  #|        headersJson,
  #|      };
  #|    },
  #|    readStreamChunk(reader) {
  #|      if (reader && reader._stream) {
  #|        __alsSnapshot = reader._stream._als;
  #|      }
  #|      return reader.read().then((res) => {
  #|        if (res.done) return { done: true };
  #|        return { done: false, value: toUint8Array(res.value) };
  #|      });
  #|    },
  #|    cancelStream(reader, reason) {
  #|      try {
  #|        if (reader) {
  #|          const p = reader.cancel(reason);
  #|          if (p && typeof p.catch === "function") p.catch(() => {});
  #|        }
  #|      } catch (_) {}
  #|    },
  #|    abortRequest(reqId, reason) {
  #|      const ac = __requestAborts.get(reqId);
  #|      if (ac) {
  #|        __requestAborts.delete(reqId);
  #|        ac.abort(new Error(String(reason || "Client disconnected")));
  #|      }
  #|    },
  #|    nextTimerDelayMs() {
  #|      if (__timers.size === 0) return -1;
  #|      const now = host.now_ms();
  #|      let minDelay = Infinity;
  #|      for (const t of __timers.values()) {
  #|        const d = t.dueAt - now;
  #|        if (d < minDelay) minDelay = d;
  #|      }
  #|      return minDelay <= 0 ? 0 : Math.ceil(minDelay);
  #|    },
  #|    // Fires ONE due timer while leaving its captured ALS snapshot active so
  #|    // the host can immediately drain microtasks under that snapshot, then clearAls().
  #|    fireOneDueTimer() {
  #|      if (__timers.size === 0) return false;
  #|      const now = host.now_ms();
  #|      for (const [id, t] of __timers.entries()) {
  #|        if (t.dueAt <= now) {
  #|          __timers.delete(id);
  #|          __alsSnapshot = t.als;
  #|          t.fn(...t.args);
  #|          return true;
  #|        }
  #|      }
  #|      return false;
  #|    },
  #|    resetRequestState(reqId) {
  #|      if (reqId !== undefined) {
  #|        const ac = __requestAborts.get(reqId);
  #|        if (ac) {
  #|          __requestAborts.delete(reqId);
  #|          ac.abort(new Error("Request ended"));
  #|        }
  #|      }
  #|      __alsSnapshot = null;
  #|      __timers.clear();
  #|      __pendingFetches.length = 0;
  #|      __inflightFetches.clear();
  #|    },
  #|  };
  #|})();
  #|
