///|
const WINTERTC_BOOTSTRAP_STREAMS_JS : String =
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
