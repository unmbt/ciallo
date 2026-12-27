///|
const WINTERTC_BOOTSTRAP_CORE_JS : String =
  #|(function () {
  #|  let host = null;
  #|  let __hostInitialized = false;
  #|
  #|  // --- Capture Primordial Intrinsics in a single null-prototype frozen table ---
  #|  // (1 closure binding instead of ~40 keeps QuickJS/V8 memory & snapshot compact)
  #|  const P = Object.create(null);
  #|  P.oc = Object.create;
  #|  P.odp = Object.defineProperty;
  #|  P.ofz = Object.freeze;
  #|  P.ok = Object.keys;
  #|  P.jp = JSON.parse;
  #|  P.js = JSON.stringify;
  #|  P.ceil = Math.ceil;
  #|  P.max = Math.max;
  #|  P.Num = Number;
  #|  P.Str = String;
  #|  P.slc = String.prototype.toLowerCase;
  #|  P.Err = Error;
  #|  P.TErr = TypeError;
  #|  P.RErr = RangeError;
  #|  P.U8 = Uint8Array;
  #|  P.Pr = Promise;
  #|  P.then = Promise.prototype.then;
  #|  P.pcatch = Promise.prototype.catch;
  #|  P.pres = Promise.resolve.bind(Promise);
  #|  P.prej = Promise.reject.bind(Promise);
  #|  P.apply = Reflect.apply;
  #|  P.isArr = Array.isArray;
  #|  P.apush = Array.prototype.push;
  #|  P.asplice = Array.prototype.splice;
  #|  P.aslice = Array.prototype.slice;
  #|  P.afilter = Array.prototype.filter;
  #|  P.alastIdx = Array.prototype.lastIndexOf;
  #|  P.ajoin = Array.prototype.join;
  #|  P.amap = Array.prototype.map;
  #|  P.iter = Symbol.iterator;
  #|  P.Map = Map;
  #|  P.mget = Map.prototype.get;
  #|  P.mset = Map.prototype.set;
  #|  P.mhas = Map.prototype.has;
  #|  P.mdel = Map.prototype.delete;
  #|  P.mclr = Map.prototype.clear;
  #|  P.mvals = Map.prototype.values;
  #|  P.ment = Map.prototype.entries;
  #|  P.msz = Object.getOwnPropertyDescriptor(Map.prototype, "size").get;
  #|  P.mit = P.apply(P.mvals, new Map(), []).next;
  #|  P.Set = Set;
  #|  P.sadd = Set.prototype.add;
  #|  P.sdel = Set.prototype.delete;
  #|  P.sclr = Set.prototype.clear;
  #|  P.svals = Set.prototype.values;
  #|  P.ssz = Object.getOwnPropertyDescriptor(Set.prototype, "size").get;
  #|  P.sit = P.apply(P.svals, new Set(), []).next;
  #|
  #|  // --- AsyncLocalStorage (strict synchronous restore + async-run fallback + snapshot/bind) ---
  #|  const ALS_EXIT = Symbol("ciallo.als.exit");
  #|  let __alsSnapshot = null;
  #|  let __alsRunSeq = 1;
  #|  const __alsWithActiveAsync = new P.Set();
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
  #|    if (P.apply(P.ssz, __alsWithActiveAsync, []) === 0) {
  #|      return __alsSnapshot;
  #|    }
  #|    const merged = new P.Map();
  #|    const setIter = P.apply(P.svals, __alsWithActiveAsync, []);
  #|    for (let step = P.apply(P.sit, setIter, []); !step.done; step = P.apply(P.sit, setIter, [])) {
  #|      const als = step.value;
  #|      const top = topArmedAsyncStore(als);
  #|      if (top !== null) {
  #|        P.apply(P.mset, merged, [als, top.store]);
  #|      }
  #|    }
  #|    if (__alsSnapshot) {
  #|      const mapIter = P.apply(P.ment, __alsSnapshot, []);
  #|      for (let step = P.apply(P.mit, mapIter, []); !step.done; step = P.apply(P.mit, mapIter, [])) {
  #|        const k = step.value[0];
  #|        const v = step.value[1];
  #|        if (v === ALS_EXIT) {
  #|          P.apply(P.mdel, merged, [k]);
  #|        } else {
  #|          P.apply(P.mset, merged, [k, v]);
  #|        }
  #|      }
  #|    }
  #|    return P.apply(P.msz, merged, []) > 0 ? merged : null;
  #|  }
  #|
  #|  function clearAllActiveAsyncAls() {
  #|    const setIter = P.apply(P.svals, __alsWithActiveAsync, []);
  #|    for (let step = P.apply(P.sit, setIter, []); !step.done; step = P.apply(P.sit, setIter, [])) {
  #|      const als = step.value;
  #|      if (als && als._activeAsyncStack) {
  #|        als._activeAsyncStack.length = 0;
  #|      }
  #|    }
  #|    P.apply(P.sclr, __alsWithActiveAsync, []);
  #|  }
  #|
  #|  Promise.prototype.then = function (onFulfilled, onRejected) {
  #|    const captured = effectiveAlsSnapshot();
  #|    const wrap = (fn) =>
  #|      typeof fn !== "function"
  #|        ? fn
  #|        : function (...args) {
  #|            const prev = __alsSnapshot;
  #|            __alsSnapshot = captured;
  #|            try {
  #|              return P.apply(fn, this, args);
  #|            } finally {
  #|              __alsSnapshot = prev;
  #|            }
  #|          };
  #|    return P.apply(P.then, this, [wrap(onFulfilled), wrap(onRejected)]);
  #|  };
  #|
  #|  class AsyncLocalStorage {
  #|    constructor() {
  #|      this._activeAsyncStack = [];
  #|    }
  #|    getStore() {
  #|      if (__alsSnapshot && P.apply(P.mhas, __alsSnapshot, [this])) {
  #|        const v = P.apply(P.mget, __alsSnapshot, [this]);
  #|        return v === ALS_EXIT ? undefined : v;
  #|      }
  #|      const top = topArmedAsyncStore(this);
  #|      return top !== null ? top.store : undefined;
  #|    }
  #|    run(store, callback, ...args) {
  #|      const prev = __alsSnapshot;
  #|      const next = new P.Map(prev || undefined);
  #|      P.apply(P.mset, next, [this, store]);
  #|      __alsSnapshot = next;
  #|      // Queue arming microtask BEFORE invoking callback so it runs strictly
  #|      // AFTER the synchronous caller returns (preventing sync leak outside run())
  #|      // and strictly BEFORE any `await` continuation queued inside callback.
  #|      const token = { id: __alsRunSeq++, store, armed: false };
  #|      P.apply(P.then, P.pres(), [
  #|        () => {
  #|          token.armed = true;
  #|        },
  #|      ]);
  #|      let res;
  #|      try {
  #|        res = callback(...args);
  #|      } finally {
  #|        __alsSnapshot = prev;
  #|      }
  #|      if (res && typeof res.then === "function") {
  #|        P.apply(P.apush, this._activeAsyncStack, [token]);
  #|        P.apply(P.sadd, __alsWithActiveAsync, [this]);
  #|        const als = this;
  #|        const release = () => {
  #|          const idx = P.apply(P.alastIdx, als._activeAsyncStack, [token]);
  #|          if (idx !== -1) P.apply(P.asplice, als._activeAsyncStack, [idx, 1]);
  #|          if (als._activeAsyncStack.length === 0) P.apply(P.sdel, __alsWithActiveAsync, [als]);
  #|        };
  #|        P.apply(P.then, res, [release, release]);
  #|      }
  #|      return res;
  #|    }
  #|    exit(callback, ...args) {
  #|      const prev = __alsSnapshot;
  #|      const next = new P.Map(prev || undefined);
  #|      P.apply(P.mset, next, [this, ALS_EXIT]);
  #|      __alsSnapshot = next;
  #|      try {
  #|        return callback(...args);
  #|      } finally {
  #|        __alsSnapshot = prev;
  #|      }
  #|    }
  #|    enterWith(store) {
  #|      const next = new P.Map(__alsSnapshot || undefined);
  #|      P.apply(P.mset, next, [this, store]);
  #|      __alsSnapshot = next;
  #|    }
  #|    disable() {
  #|      this._activeAsyncStack.length = 0;
  #|      P.apply(P.sdel, __alsWithActiveAsync, [this]);
  #|      if (__alsSnapshot) {
  #|        const next = new P.Map(__alsSnapshot);
  #|        P.apply(P.mset, next, [this, ALS_EXIT]);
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
  #|        throw new P.TErr("AsyncLocalStorage.bind requires a function");
  #|      }
  #|      const captured = effectiveAlsSnapshot();
  #|      return function (...args) {
  #|        const prev = __alsSnapshot;
  #|        __alsSnapshot = captured;
  #|        try {
  #|          return P.apply(fn, this, args);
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
  #|      this._etListeners = new P.Map();
  #|    }
  #|    addEventListener(type, listener, options) {
  #|      if (typeof listener !== "function") return;
  #|      const t = P.Str(type);
  #|      let list = P.apply(P.mget, this._etListeners, [t]);
  #|      if (!list) {
  #|        list = [];
  #|        P.apply(P.mset, this._etListeners, [t, list]);
  #|      }
  #|      const once = Boolean(options && typeof options === "object" && options.once);
  #|      for (let i = 0; i < list.length; i++) {
  #|        if (list[i].listener === listener) return;
  #|      }
  #|      P.apply(P.apush, list, [{ listener, once }]);
  #|    }
  #|    removeEventListener(type, listener) {
  #|      const t = P.Str(type);
  #|      const list = P.apply(P.mget, this._etListeners, [t]);
  #|      if (!list) return;
  #|      const next = P.apply(P.afilter, list, [(item) => item.listener !== listener]);
  #|      if (next.length === 0) P.apply(P.mdel, this._etListeners, [t]);
  #|      else P.apply(P.mset, this._etListeners, [t, next]);
  #|    }
  #|    dispatchEvent(event) {
  #|      if (!event || typeof event.type !== "string") {
  #|        throw new P.TErr("dispatchEvent requires an Event");
  #|      }
  #|      event.target = this;
  #|      event.currentTarget = this;
  #|      const list = P.apply(P.mget, this._etListeners, [event.type]);
  #|      if (list) {
  #|        const snapshot = P.apply(P.aslice, list, []);
  #|        for (let i = 0; i < snapshot.length; i++) {
  #|          const item = snapshot[i];
  #|          if (item.once) P.apply(P.etRem, this, [event.type, item.listener]);
  #|          P.apply(item.listener, this, [event]);
  #|          if (event._stoppedImmediate) break;
  #|        }
  #|      }
  #|      return !event.defaultPrevented;
  #|    }
  #|  }
  #|  P.etRem = EventTarget.prototype.removeEventListener;
  #|  globalThis.EventTarget = EventTarget;
  #|
  #|  // --- Microtask & Host-Pumped Timers (bounded to prevent timer-flood DoS) ---
  #|  globalThis.queueMicrotask = function queueMicrotask(fn) {
  #|    if (typeof fn !== "function") {
  #|      throw new P.TErr("queueMicrotask requires a function");
  #|    }
  #|    const captured = effectiveAlsSnapshot();
  #|    P.apply(P.then, P.pres(), [
  #|      () => {
  #|        const prev = __alsSnapshot;
  #|        __alsSnapshot = captured;
  #|        try {
  #|          fn();
  #|        } finally {
  #|          __alsSnapshot = prev;
  #|        }
  #|      },
  #|    ]);
  #|  };
  #|
  #|  const MAX_TIMERS = 1024;
  #|  let __nextTimerId = 1;
  #|  const __timers = new P.Map();
  #|  function scheduleTimer(fn, delay, args, repeat) {
  #|    if (typeof fn !== "function") {
  #|      throw new P.TErr("Timer callback must be a function");
  #|    }
  #|    if (P.apply(P.msz, __timers, []) >= MAX_TIMERS) {
  #|      throw new P.RErr("Too many active timers in SSR request");
  #|    }
  #|    const id = __nextTimerId++;
  #|    const ms = P.max(0, P.Num(delay) || 0);
  #|    const dueAt = host.now_ms() + ms;
  #|    P.apply(P.mset, __timers, [id, { id, fn, args, dueAt, intervalMs: repeat ? P.max(1, ms) : 0, als: effectiveAlsSnapshot() }]);
  #|    return id;
  #|  }
  #|  globalThis.setTimeout = function setTimeout(fn, delay, ...args) {
  #|    return scheduleTimer(fn, delay, args, false);
  #|  };
  #|  globalThis.clearTimeout = function clearTimeout(id) {
  #|    P.apply(P.mdel, __timers, [id]);
  #|  };
  #|  globalThis.setInterval = function setInterval(fn, delay, ...args) {
  #|    return scheduleTimer(fn, delay, args, true);
  #|  };
  #|  globalThis.clearInterval = function clearInterval(id) {
  #|    P.apply(P.mdel, __timers, [id]);
  #|  };
  #|  globalThis.setImmediate = function setImmediate(fn, ...args) {
  #|    return scheduleTimer(fn, 0, args, false);
  #|  };
  #|  globalThis.clearImmediate = function clearImmediate(id) {
  #|    P.apply(P.mdel, __timers, [id]);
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
  #|            P.apply(target._onmessage, target, [evt]);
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
