///|
const WINTERTC_BOOTSTRAP_URL_JS : String =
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
