///|
/// Virtual ESM module source for `node:async_hooks` (`AsyncLocalStorage` backed by
/// single-request-exclusive `Lease[QjsWorker]` snapshot propagation).
let node_async_hooks_esm_source : String =
  #|export const AsyncLocalStorage = globalThis.__ciallo_als_class;
  #|export default { AsyncLocalStorage };
  #|

///|
/// Host-accelerated WinterTC bootstrap script evaluated once per `QjsWorker` initialization
/// (precompiled once to QuickJS bytecode and mounted with `rom_data=true`).
/// Snapshots and freezes all host callbacks into a private closure and deletes
/// `globalThis.__ciallo_host` immediately so user scripts cannot tamper with host functions.
let wintertc_bootstrap_js : String =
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
  #|  // --- AsyncLocalStorage (strict synchronous restore + async-run fallback + snapshot/bind) ---
  #|  const ALS_EXIT = Symbol("ciallo.als.exit");
  #|  let __alsSnapshot = null;
  #|  let __alsRunSeq = 1;
  #|  const __alsWithActiveAsync = new Set();
  #|
  #|  function topArmedAsyncStore(als) {
  #|    const stack = als._activeAsyncStack;
  #|    for (let i = stack.length - 1; i >= 0; i--) {
  #|      if (stack[i].armed) return stack[i];
  #|    }
  #|    return null;
  #|  }
  #|
  #|  function effectiveAlsSnapshot() {
  #|    if (__alsWithActiveAsync.size === 0) {
  #|      return __alsSnapshot;
  #|    }
  #|    const merged = new Map();
  #|    for (const als of __alsWithActiveAsync) {
  #|      const top = topArmedAsyncStore(als);
  #|      if (top !== null) {
  #|        merged.set(als, top.store);
  #|      }
  #|    }
  #|    if (__alsSnapshot) {
  #|      for (const [k, v] of __alsSnapshot.entries()) {
  #|        if (v === ALS_EXIT) {
  #|          merged.delete(k);
  #|        } else {
  #|          merged.set(k, v);
  #|        }
  #|      }
  #|    }
  #|    return merged.size > 0 ? merged : null;
  #|  }
  #|
  #|  function clearAllActiveAsyncAls() {
  #|    for (const als of __alsWithActiveAsync) {
  #|      als._activeAsyncStack.length = 0;
  #|    }
  #|    __alsWithActiveAsync.clear();
  #|  }
  #|
  #|  const _origThen = Promise.prototype.then;
  #|  Promise.prototype.then = function (onFulfilled, onRejected) {
  #|    const captured = effectiveAlsSnapshot();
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
  #|    constructor() {
  #|      this._activeAsyncStack = [];
  #|    }
  #|    getStore() {
  #|      if (__alsSnapshot && __alsSnapshot.has(this)) {
  #|        const v = __alsSnapshot.get(this);
  #|        return v === ALS_EXIT ? undefined : v;
  #|      }
  #|      const top = topArmedAsyncStore(this);
  #|      return top !== null ? top.store : undefined;
  #|    }
  #|    run(store, callback, ...args) {
  #|      const prev = __alsSnapshot;
  #|      const next = new Map(prev || undefined);
  #|      next.set(this, store);
  #|      __alsSnapshot = next;
  #|      // Queue arming microtask BEFORE invoking callback so it runs strictly
  #|      // AFTER the synchronous caller returns (preventing sync leak outside run())
  #|      // and strictly BEFORE any `await` continuation queued inside callback.
  #|      const token = { id: __alsRunSeq++, store, armed: false };
  #|      _origThen.call(Promise.resolve(), () => {
  #|        token.armed = true;
  #|      });
  #|      let res;
  #|      try {
  #|        res = callback(...args);
  #|      } finally {
  #|        __alsSnapshot = prev;
  #|      }
  #|      if (res && typeof res.then === "function") {
  #|        this._activeAsyncStack.push(token);
  #|        __alsWithActiveAsync.add(this);
  #|        const als = this;
  #|        const release = () => {
  #|          const idx = als._activeAsyncStack.lastIndexOf(token);
  #|          if (idx !== -1) als._activeAsyncStack.splice(idx, 1);
  #|          if (als._activeAsyncStack.length === 0) __alsWithActiveAsync.delete(als);
  #|        };
  #|        _origThen.call(res, release, release);
  #|      }
  #|      return res;
  #|    }
  #|    exit(callback, ...args) {
  #|      const prev = __alsSnapshot;
  #|      const next = new Map(prev || undefined);
  #|      next.set(this, ALS_EXIT);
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
  #|      this._activeAsyncStack.length = 0;
  #|      __alsWithActiveAsync.delete(this);
  #|      if (__alsSnapshot) {
  #|        const next = new Map(__alsSnapshot);
  #|        next.set(this, ALS_EXIT);
  #|        __alsSnapshot = next;
  #|      }
  #|    }
  #|    static snapshot() {
  #|      const captured = effectiveAlsSnapshot();
  #|      return function runInSnapshot(fn, ...args) {
  #|        const prev = __alsSnapshot;
  #|        __alsSnapshot = captured;
  #|        try {
  #|          return fn(...args);
  #|        } finally {
  #|          __alsSnapshot = prev;
  #|        }
  #|      };
  #|    }
  #|    static bind(fn) {
  #|      if (typeof fn !== "function") {
  #|        throw new TypeError("AsyncLocalStorage.bind requires a function");
  #|      }
  #|      const captured = effectiveAlsSnapshot();
  #|      return function (...args) {
  #|        const prev = __alsSnapshot;
  #|        __alsSnapshot = captured;
  #|        try {
  #|          return fn.apply(this, args);
  #|        } finally {
  #|          __alsSnapshot = prev;
  #|        }
  #|      };
  #|    }
  #|  }
  #|  Object.defineProperty(globalThis, "__ciallo_als_class", {
  #|    value: AsyncLocalStorage,
  #|    writable: false,
  #|    configurable: false,
  #|    enumerable: false,
  #|  });
  #|  globalThis.AsyncLocalStorage = AsyncLocalStorage;
  #|
  #|  // --- DOMException / Event / EventTarget ---
  #|  class DOMException extends Error {
  #|    constructor(message = "", name = "Error") {
  #|      super(String(message));
  #|      this.name = String(name);
  #|    }
  #|  }
  #|  globalThis.DOMException = DOMException;
  #|
  #|  class Event {
  #|    constructor(type, init = {}) {
  #|      this.type = String(type);
  #|      this.bubbles = Boolean(init && init.bubbles);
  #|      this.cancelable = Boolean(init && init.cancelable);
  #|      this.defaultPrevented = false;
  #|      this.target = null;
  #|      this.currentTarget = null;
  #|      this.timeStamp = host.now_ms();
  #|    }
  #|    preventDefault() {
  #|      if (this.cancelable) this.defaultPrevented = true;
  #|    }
  #|    stopPropagation() {}
  #|    stopImmediatePropagation() {
  #|      this._stoppedImmediate = true;
  #|    }
  #|  }
  #|  globalThis.Event = Event;
  #|
  #|  class EventTarget {
  #|    constructor() {
  #|      this._etListeners = new Map();
  #|    }
  #|    addEventListener(type, listener, options) {
  #|      if (typeof listener !== "function") return;
  #|      const t = String(type);
  #|      let list = this._etListeners.get(t);
  #|      if (!list) {
  #|        list = [];
  #|        this._etListeners.set(t, list);
  #|      }
  #|      const once = Boolean(options && typeof options === "object" && options.once);
  #|      for (const item of list) {
  #|        if (item.listener === listener) return;
  #|      }
  #|      list.push({ listener, once });
  #|    }
  #|    removeEventListener(type, listener) {
  #|      const t = String(type);
  #|      const list = this._etListeners.get(t);
  #|      if (!list) return;
  #|      const next = list.filter((item) => item.listener !== listener);
  #|      if (next.length === 0) this._etListeners.delete(t);
  #|      else this._etListeners.set(t, next);
  #|    }
  #|    dispatchEvent(event) {
  #|      if (!event || typeof event.type !== "string") {
  #|        throw new TypeError("dispatchEvent requires an Event");
  #|      }
  #|      event.target = this;
  #|      event.currentTarget = this;
  #|      const list = this._etListeners.get(event.type);
  #|      if (list) {
  #|        for (const item of list.slice()) {
  #|          if (item.once) this.removeEventListener(event.type, item.listener);
  #|          item.listener.call(this, event);
  #|          if (event._stoppedImmediate) break;
  #|        }
  #|      }
  #|      return !event.defaultPrevented;
  #|    }
  #|  }
  #|  globalThis.EventTarget = EventTarget;
  #|
  #|  // --- Microtask & Host-Pumped Timers (bounded to prevent timer-flood DoS) ---
  #|  globalThis.queueMicrotask = function queueMicrotask(fn) {
  #|    if (typeof fn !== "function") {
  #|      throw new TypeError("queueMicrotask requires a function");
  #|    }
  #|    const captured = effectiveAlsSnapshot();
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
  #|  function scheduleTimer(fn, delay, args, repeat) {
  #|    if (typeof fn !== "function") {
  #|      throw new TypeError("Timer callback must be a function");
  #|    }
  #|    if (__timers.size >= MAX_TIMERS) {
  #|      throw new RangeError("Too many active timers in SSR request");
  #|    }
  #|    const id = __nextTimerId++;
  #|    const ms = Math.max(0, Number(delay) || 0);
  #|    const dueAt = host.now_ms() + ms;
  #|    __timers.set(id, { id, fn, args, dueAt, intervalMs: repeat ? Math.max(1, ms) : 0, als: effectiveAlsSnapshot() });
  #|    return id;
  #|  }
  #|  globalThis.setTimeout = function setTimeout(fn, delay, ...args) {
  #|    return scheduleTimer(fn, delay, args, false);
  #|  };
  #|  globalThis.clearTimeout = function clearTimeout(id) {
  #|    __timers.delete(id);
  #|  };
  #|  globalThis.setInterval = function setInterval(fn, delay, ...args) {
  #|    return scheduleTimer(fn, delay, args, true);
  #|  };
  #|  globalThis.clearInterval = function clearInterval(id) {
  #|    __timers.delete(id);
  #|  };
  #|  globalThis.setImmediate = function setImmediate(fn, ...args) {
  #|    return scheduleTimer(fn, 0, args, false);
  #|  };
  #|  globalThis.clearImmediate = function clearImmediate(id) {
  #|    __timers.delete(id);
  #|  };
  #|
  #|  // --- MessageChannel / MessagePort (macrotask yielding for React 19 scheduler / RSC) ---
  #|  class MessagePort extends EventTarget {
  #|    constructor() {
  #|      super();
  #|      this._peer = null;
  #|      this._closed = false;
  #|      this._started = false;
  #|      this._onmessage = null;
  #|      this._pendingMessages = [];
  #|    }
  #|    get onmessage() {
  #|      return this._onmessage;
  #|    }
  #|    set onmessage(fn) {
  #|      this._onmessage = typeof fn === "function" ? fn : null;
  #|      if (this._onmessage) this.start();
  #|    }
  #|    start() {
  #|      if (this._started || this._closed) return;
  #|      this._started = true;
  #|      while (this._pendingMessages.length > 0 && !this._closed) {
  #|        const item = this._pendingMessages.shift();
  #|        this._scheduleDeliver(item.data, item.als);
  #|      }
  #|    }
  #|    close() {
  #|      this._closed = true;
  #|      this._pendingMessages.length = 0;
  #|      this._onmessage = null;
  #|      this._etListeners.clear();
  #|      this._peer = null;
  #|    }
  #|    _scheduleDeliver(data, capturedAls) {
  #|      const target = this;
  #|      const prev = __alsSnapshot;
  #|      __alsSnapshot = capturedAls;
  #|      try {
  #|        globalThis.setTimeout(() => {
  #|          if (target._closed) return;
  #|          const evt = new Event("message");
  #|          evt.data = data;
  #|          evt.ports = [];
  #|          if (typeof target._onmessage === "function") {
  #|            target._onmessage.call(target, evt);
  #|          }
  #|          target.dispatchEvent(evt);
  #|        }, 0);
  #|      } finally {
  #|        __alsSnapshot = prev;
  #|      }
  #|    }
  #|    postMessage(data) {
  #|      if (this._closed || !this._peer || this._peer._closed) return;
  #|      const peer = this._peer;
  #|      const capturedAls = effectiveAlsSnapshot();
  #|      if (peer._started || typeof peer._onmessage === "function" || peer._etListeners.has("message")) {
  #|        peer._started = true;
  #|        peer._scheduleDeliver(data, capturedAls);
  #|      } else {
  #|        peer._pendingMessages.push({ data, als: capturedAls });
  #|      }
  #|    }
  #|  }
  #|  class MessageChannel {
  #|    constructor() {
  #|      this.port1 = new MessagePort();
  #|      this.port2 = new MessagePort();
  #|      this.port1._peer = this.port2;
  #|      this.port2._peer = this.port1;
  #|    }
  #|  }
  #|  globalThis.MessagePort = MessagePort;
  #|  globalThis.MessageChannel = MessageChannel;
  #|
  #|  // --- Minimal Read-Only process shim (for NODE_ENV / nextTick checks in React/Next/Nuxt) ---
  #|  const readonlyEnv = Object.freeze({ NODE_ENV: "production" });
  #|  globalThis.process = {
  #|    env: readonlyEnv,
  #|    versions: Object.freeze({}),
  #|    platform: "wintertc",
  #|    cwd() {
  #|      return "/";
  #|    },
  #|    nextTick(fn, ...args) {
  #|      globalThis.queueMicrotask(() => fn(...args));
  #|    },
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
  #|      if (!(destination instanceof Uint8Array)) {
  #|        throw new TypeError("TextEncoder.encodeInto requires a Uint8Array destination");
  #|      }
  #|      const str = String(source);
  #|      const maxBytes = destination.byteLength;
  #|      let read = 0;
  #|      let written = 0;
  #|      const len = str.length;
  #|      while (read < len) {
  #|        let code = str.charCodeAt(read);
  #|        let cp = code;
  #|        let units = 1;
  #|        if (code >= 0xd800 && code <= 0xdbff) {
  #|          if (read + 1 < len) {
  #|            const lo = str.charCodeAt(read + 1);
  #|            if (lo >= 0xdc00 && lo <= 0xdfff) {
  #|              cp = 0x10000 + ((code - 0xd800) << 10) + (lo - 0xdc00);
  #|              units = 2;
  #|            } else {
  #|              cp = 0xfffd;
  #|            }
  #|          } else {
  #|            cp = 0xfffd;
  #|          }
  #|        } else if (code >= 0xdc00 && code <= 0xdfff) {
  #|          cp = 0xfffd;
  #|        }
  #|        let need = 1;
  #|        if (cp <= 0x7f) need = 1;
  #|        else if (cp <= 0x7ff) need = 2;
  #|        else if (cp <= 0xffff) need = 3;
  #|        else need = 4;
  #|        if (written + need > maxBytes) break;
  #|        if (need === 1) {
  #|          destination[written++] = cp;
  #|        } else if (need === 2) {
  #|          destination[written++] = 0xc0 | (cp >> 6);
  #|          destination[written++] = 0x80 | (cp & 0x3f);
  #|        } else if (need === 3) {
  #|          destination[written++] = 0xe0 | (cp >> 12);
  #|          destination[written++] = 0x80 | ((cp >> 6) & 0x3f);
  #|          destination[written++] = 0x80 | (cp & 0x3f);
  #|        } else {
  #|          destination[written++] = 0xf0 | (cp >> 18);
  #|          destination[written++] = 0x80 | ((cp >> 12) & 0x3f);
  #|          destination[written++] = 0x80 | ((cp >> 6) & 0x3f);
  #|          destination[written++] = 0x80 | (cp & 0x3f);
  #|        }
  #|        read += units;
  #|      }
  #|      return { read, written };
  #|    }
  #|  }
  #|
  #|  function splitIncompleteUtf8Tail(bytes) {
  #|    const len = bytes.byteLength;
  #|    if (len === 0) return [bytes, null];
  #|    let i = len - 1;
  #|    let cont = 0;
  #|    while (i >= 0 && cont < 3 && (bytes[i] & 0xc0) === 0x80) {
  #|      i--;
  #|      cont++;
  #|    }
  #|    if (i < 0) return [bytes, null];
  #|    const lead = bytes[i];
  #|    let expected = 1;
  #|    if ((lead & 0x80) === 0x00) expected = 1;
  #|    else if ((lead & 0xe0) === 0xc0) expected = 2;
  #|    else if ((lead & 0xf0) === 0xe0) expected = 3;
  #|    else if ((lead & 0xf8) === 0xf0) expected = 4;
  #|    else return [bytes, null];
  #|    const available = len - i;
  #|    if (available < expected) {
  #|      return [bytes.subarray(0, i), bytes.slice(i)];
  #|    }
  #|    return [bytes, null];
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
  #|      this._pending = null;
  #|      this._bomSeen = false;
  #|    }
  #|    decode(input, options) {
  #|      const streaming = Boolean(options && options.stream);
  #|      let bytes = input == null ? new Uint8Array(0) : toUint8Array(input);
  #|      if (this._pending && this._pending.byteLength > 0) {
  #|        const merged = new Uint8Array(this._pending.byteLength + bytes.byteLength);
  #|        merged.set(this._pending, 0);
  #|        merged.set(bytes, this._pending.byteLength);
  #|        bytes = merged;
  #|        this._pending = null;
  #|      }
  #|      if (streaming && bytes.byteLength > 0) {
  #|        const [complete, tail] = splitIncompleteUtf8Tail(bytes);
  #|        bytes = complete;
  #|        this._pending = tail;
  #|      }
  #|      let text = bytes.byteLength > 0 ? host.utf8_decode(bytes, this.fatal) : "";
  #|      if (!this._bomSeen && text.length > 0) {
  #|        this._bomSeen = true;
  #|        if (!this.ignoreBOM && text.charCodeAt(0) === 0xfeff) {
  #|          text = text.slice(1);
  #|        }
  #|      }
  #|      if (!streaming) {
  #|        this._pending = null;
  #|        this._bomSeen = false;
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
  #|    get username() {
  #|      return "";
  #|    }
  #|    get password() {
  #|      return "";
  #|    }
  #|    static canParse(url, base) {
  #|      try {
  #|        new URL(url, base);
  #|        return true;
  #|      } catch (_) {
  #|        return false;
  #|      }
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
  #|      } else if (init && typeof init[Symbol.iterator] === "function") {
  #|        for (const pair of init) {
  #|          if (pair && pair.length >= 2) {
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
  #|  class AbortSignal extends EventTarget {
  #|    constructor() {
  #|      super();
  #|      this.aborted = false;
  #|      this.reason = undefined;
  #|      this.onabort = null;
  #|    }
  #|    throwIfAborted() {
  #|      if (this.aborted) throw this.reason;
  #|    }
  #|    _triggerAbort(reason) {
  #|      if (this.aborted) return;
  #|      this.aborted = true;
  #|      this.reason =
  #|        reason !== undefined ? reason : new DOMException("The operation was aborted.", "AbortError");
  #|      const evt = new Event("abort");
  #|      evt.target = this;
  #|      if (typeof this.onabort === "function") {
  #|        try {
  #|          this.onabort(evt);
  #|        } catch (_) {}
  #|      }
  #|      try {
  #|        this.dispatchEvent(evt);
  #|      } catch (_) {}
  #|      this._etListeners.delete("abort");
  #|    }
  #|    static abort(reason) {
  #|      const sig = new AbortSignal();
  #|      sig._triggerAbort(reason);
  #|      return sig;
  #|    }
  #|    static timeout(ms) {
  #|      const sig = new AbortSignal();
  #|      globalThis.setTimeout(() => {
  #|        sig._triggerAbort(new DOMException("The operation timed out.", "TimeoutError"));
  #|      }, Math.max(0, Number(ms) || 0));
  #|      return sig;
  #|    }
  #|    static any(signals) {
  #|      const out = new AbortSignal();
  #|      const list = Array.from(new Set(signals || []));
  #|      for (const s of list) {
  #|        if (s && s.aborted) {
  #|          out._triggerAbort(s.reason);
  #|          return out;
  #|        }
  #|      }
  #|      const cleanups = [];
  #|      const detachAll = () => {
  #|        while (cleanups.length > 0) {
  #|          const [sig, fn] = cleanups.pop();
  #|          try {
  #|            if (sig && typeof sig.removeEventListener === "function") {
  #|              sig.removeEventListener("abort", fn);
  #|            }
  #|          } catch (_) {}
  #|        }
  #|      };
  #|      for (const s of list) {
  #|        if (out.aborted) break;
  #|        if (s && typeof s.addEventListener === "function") {
  #|          const onAbort = () => {
  #|            detachAll();
  #|            out._triggerAbort(s.reason);
  #|          };
  #|          cleanups.push([s, onAbort]);
  #|          s.addEventListener("abort", onAbort, { once: true });
  #|        }
  #|      }
  #|      return out;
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
  #|  class ReadableStreamBYOBReader {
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
  #|    async read(view) {
  #|      if (!this._stream) {
  #|        throw new TypeError("Reader lock has been released");
  #|      }
  #|      if (!ArrayBuffer.isView(view) || view.byteLength === 0) {
  #|        throw new TypeError("BYOB read requires a non-empty ArrayBufferView");
  #|      }
  #|      const res = await this._stream._read(view);
  #|      if (res.done) {
  #|        const Ctor = view.constructor;
  #|        return { value: new Ctor(view.buffer, view.byteOffset, 0), done: true };
  #|      }
  #|      if (res.value === view || (res.value && res.value.buffer === view.buffer)) {
  #|        return res;
  #|      }
  #|      const src = toUint8Array(res.value);
  #|      const dst = new Uint8Array(view.buffer, view.byteOffset, view.byteLength);
  #|      const n = Math.min(src.byteLength, dst.byteLength);
  #|      dst.set(src.subarray(0, n));
  #|      if (src.byteLength > n) {
  #|        this._stream._queue.unshift(src.subarray(n));
  #|      }
  #|      const Ctor = view.constructor;
  #|      const elemSize = Ctor.BYTES_PER_ELEMENT || 1;
  #|      return { value: new Ctor(view.buffer, view.byteOffset, Math.floor(n / elemSize)), done: false };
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
  #|    constructor(underlyingSource = {}, strategy = {}) {
  #|      this._source = underlyingSource || {};
  #|      this._isByteStream = this._source.type === "bytes";
  #|      this._highWaterMark =
  #|        strategy && typeof strategy.highWaterMark === "number"
  #|          ? strategy.highWaterMark
  #|          : this._isByteStream
  #|            ? 0
  #|            : 1;
  #|      this._als = effectiveAlsSnapshot();
  #|      this._queue = [];
  #|      this._pendingReads = [];
  #|      this._state = "readable";
  #|      this._storedError = undefined;
  #|      this._reader = null;
  #|      this._started = false;
  #|      this._pulling = false;
  #|      this._pullAgain = false;
  #|      this._byobRequest = null;
  #|      const self = this;
  #|      this._controller = {
  #|        get byobRequest() {
  #|          return self._byobRequest;
  #|        },
  #|        get desiredSize() {
  #|          if (self._state === "errored") return null;
  #|          if (self._state === "closed") return 0;
  #|          return self._highWaterMark - self._queue.length;
  #|        },
  #|        enqueue(chunk) {
  #|          if (self._state !== "readable") return;
  #|          const norm = self._isByteStream
  #|            ? (chunk instanceof Uint8Array ? chunk : toUint8Array(chunk))
  #|            : chunk;
  #|          if (self._pendingReads.length > 0) {
  #|            const pending = self._pendingReads.shift();
  #|            self._byobRequest = null;
  #|            pending.resolve({ value: norm, done: false });
  #|            if (self._pendingReads.length > 0) {
  #|              self._callPullIfNeeded();
  #|            }
  #|          } else {
  #|            self._queue.push(norm);
  #|          }
  #|        },
  #|        close() {
  #|          if (self._state !== "readable") return;
  #|          self._state = "closed";
  #|          self._byobRequest = null;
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
  #|          self._byobRequest = null;
  #|          self._queue = [];
  #|          while (self._pendingReads.length > 0) {
  #|            const { reject } = self._pendingReads.shift();
  #|            reject(err);
  #|          }
  #|          if (self._reader) self._reader._rejectClosed(err);
  #|        },
  #|      };
  #|      const onStarted = () => {
  #|        this._started = true;
  #|        this._callPullIfNeeded();
  #|      };
  #|      if (typeof this._source.start === "function") {
  #|        try {
  #|          const res = this._source.start(this._controller);
  #|          if (res && typeof res.then === "function") {
  #|            res.then(onStarted, (err) => this._controller.error(err));
  #|          } else {
  #|            onStarted();
  #|          }
  #|        } catch (err) {
  #|          this._controller.error(err);
  #|        }
  #|      } else {
  #|        onStarted();
  #|      }
  #|    }
  #|    _shouldCallPull() {
  #|      if (this._state !== "readable") return false;
  #|      if (!this._started) return false;
  #|      if (typeof this._source.pull !== "function") return false;
  #|      if (this._pendingReads.length > 0) return true;
  #|      return this._controller.desiredSize > 0;
  #|    }
  #|    _callPullIfNeeded() {
  #|      if (!this._shouldCallPull()) return;
  #|      if (this._pulling) {
  #|        this._pullAgain = true;
  #|        return;
  #|      }
  #|      this._pulling = true;
  #|      const capturedAls = this._als;
  #|      Promise.resolve()
  #|        .then(() => {
  #|          if (this._state !== "readable") return;
  #|          const prev = __alsSnapshot;
  #|          __alsSnapshot = capturedAls;
  #|          try {
  #|            return this._source.pull(this._controller);
  #|          } finally {
  #|            __alsSnapshot = prev;
  #|          }
  #|        })
  #|        .then(
  #|          () => {
  #|            this._pulling = false;
  #|            if (this._pullAgain) {
  #|              this._pullAgain = false;
  #|              this._callPullIfNeeded();
  #|            }
  #|          },
  #|          (err) => {
  #|            this._pulling = false;
  #|            this._pullAgain = false;
  #|            this._controller.error(err);
  #|          }
  #|        );
  #|    }
  #|    get locked() {
  #|      return this._reader !== null;
  #|    }
  #|    getReader(options) {
  #|      if (options && options.mode === "byob") {
  #|        if (!this._isByteStream) {
  #|          throw new TypeError("BYOB reader requires a byte ReadableStream");
  #|        }
  #|        return new ReadableStreamBYOBReader(this);
  #|      }
  #|      return new ReadableStreamDefaultReader(this);
  #|    }
  #|    _read(byobView) {
  #|      if (this._queue.length > 0) {
  #|        const value = this._queue.shift();
  #|        this._callPullIfNeeded();
  #|        return Promise.resolve({ value, done: false });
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
  #|      if (this._isByteStream && byobView) {
  #|        const self = this;
  #|        this._byobRequest = {
  #|          view: byobView,
  #|          respond(bytesWritten) {
  #|            const n = Number(bytesWritten) | 0;
  #|            const Ctor = byobView.constructor;
  #|            const elemSize = Ctor.BYTES_PER_ELEMENT || 1;
  #|            const slice = new Ctor(byobView.buffer, byobView.byteOffset, Math.floor(n / elemSize));
  #|            self._byobRequest = null;
  #|            if (self._pendingReads.length > 0) {
  #|              const pending = self._pendingReads.shift();
  #|              pending.resolve({ value: slice, done: false });
  #|            } else {
  #|              self._queue.push(slice);
  #|            }
  #|          },
  #|          respondWithNewView(newView) {
  #|            self._byobRequest = null;
  #|            if (self._pendingReads.length > 0) {
  #|              const pending = self._pendingReads.shift();
  #|              pending.resolve({ value: newView, done: false });
  #|            } else {
  #|              self._queue.push(newView);
  #|            }
  #|          },
  #|        };
  #|      }
  #|      this._callPullIfNeeded();
  #|      return p;
  #|    }
  #|    _cancel(reason) {
  #|      if (this._state !== "readable") return Promise.resolve();
  #|      this._state = "closed";
  #|      this._byobRequest = null;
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
  #|    tee() {
  #|      const reader = this.getReader();
  #|      let reading = false;
  #|      let closed = false;
  #|      let canceled1 = false;
  #|      let canceled2 = false;
  #|      let reason1;
  #|      let reason2;
  #|      let c1;
  #|      let c2;
  #|      let resolveCancel;
  #|      let rejectCancel;
  #|      const cancelPromise = new Promise((res, rej) => {
  #|        resolveCancel = res;
  #|        rejectCancel = rej;
  #|      });
  #|      cancelPromise.catch(() => {});
  #|      function pullAlgorithm() {
  #|        if (reading || closed) return Promise.resolve();
  #|        reading = true;
  #|        return reader.read().then(
  #|          ({ value, done }) => {
  #|            reading = false;
  #|            if (done) {
  #|              closed = true;
  #|              if (!canceled1) c1.close();
  #|              if (!canceled2) c2.close();
  #|              resolveCancel();
  #|              return;
  #|            }
  #|            const chunk1 = value instanceof Uint8Array ? value.slice() : value;
  #|            const chunk2 = value instanceof Uint8Array ? value.slice() : value;
  #|            if (!canceled1) c1.enqueue(chunk1);
  #|            if (!canceled2) c2.enqueue(chunk2);
  #|          },
  #|          (err) => {
  #|            reading = false;
  #|            closed = true;
  #|            if (!canceled1) c1.error(err);
  #|            if (!canceled2) c2.error(err);
  #|            rejectCancel(err);
  #|          }
  #|        );
  #|      }
  #|      const branch1 = new ReadableStream({
  #|        start(c) { c1 = c; },
  #|        pull() { return pullAlgorithm(); },
  #|        cancel(reason) {
  #|          canceled1 = true;
  #|          reason1 = reason;
  #|          if (canceled2) {
  #|            reader.cancel([reason1, reason2]).then(resolveCancel, rejectCancel);
  #|          }
  #|          return cancelPromise;
  #|        },
  #|      });
  #|      const branch2 = new ReadableStream({
  #|        start(c) { c2 = c; },
  #|        pull() { return pullAlgorithm(); },
  #|        cancel(reason) {
  #|          canceled2 = true;
  #|          reason2 = reason;
  #|          if (canceled1) {
  #|            reader.cancel([reason1, reason2]).then(resolveCancel, rejectCancel);
  #|          }
  #|          return cancelPromise;
  #|        },
  #|      });
  #|      return [branch1, branch2];
  #|    }
  #|    pipeThrough(transform, options) {
  #|      this.pipeTo(transform.writable, options).catch(() => {});
  #|      return transform.readable;
  #|    }
  #|    async pipeTo(writable, options = {}) {
  #|      const signal = options && options.signal;
  #|      const preventClose = Boolean(options && options.preventClose);
  #|      const preventAbort = Boolean(options && options.preventAbort);
  #|      const preventCancel = Boolean(options && options.preventCancel);
  #|      if (signal && signal.aborted) {
  #|        const reason = signal.reason;
  #|        if (!preventAbort) await writable.abort(reason).catch(() => {});
  #|        if (!preventCancel) await this.cancel(reason).catch(() => {});
  #|        throw reason;
  #|      }
  #|      const reader = this.getReader();
  #|      const writer = writable.getWriter();
  #|      try {
  #|        while (true) {
  #|          if (signal && signal.aborted) throw signal.reason;
  #|          const { done, value } = await reader.read();
  #|          if (done) break;
  #|          await writer.write(value);
  #|        }
  #|        if (!preventClose) await writer.close();
  #|      } catch (err) {
  #|        if (!preventAbort) await writer.abort(err).catch(() => {});
  #|        if (!preventCancel) await reader.cancel(err).catch(() => {});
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
  #|    abort(reason) {
  #|      return typeof this._sink.abort === "function"
  #|        ? Promise.resolve(this._sink.abort(reason))
  #|        : Promise.resolve();
  #|    }
  #|    getWriter() {
  #|      if (this._locked) throw new TypeError("WritableStream is locked");
  #|      this._locked = true;
  #|      const self = this;
  #|      return {
  #|        ready: Promise.resolve(),
  #|        desiredSize: 1,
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
  #|    const capturedAls = effectiveAlsSnapshot();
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
  #|      clearAllActiveAsyncAls();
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
  #|          if (t.intervalMs > 0) {
  #|            t.dueAt = now + t.intervalMs;
  #|          } else {
  #|            __timers.delete(id);
  #|          }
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
  #|      clearAllActiveAsyncAls();
  #|      __timers.clear();
  #|      __pendingFetches.length = 0;
  #|      __inflightFetches.clear();
  #|    },
  #|  };
  #|})();
  #|
