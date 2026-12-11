import { createHash } from "node:crypto";

export interface R2HTTPMetadata {
  contentType?: string;
  contentLanguage?: string;
  contentDisposition?: string;
  contentEncoding?: string;
  cacheControl?: string;
  cacheExpiry?: Date;
}

export interface R2PutOptions {
  httpMetadata?: R2HTTPMetadata;
  customMetadata?: Record<string, string>;
}

export interface R2ObjectMetadata {
  key: string;
  size: number;
  etag: string;
  httpEtag: string;
  uploaded: Date;
  httpMetadata: R2HTTPMetadata;
  customMetadata: Record<string, string>;
}

export interface R2ObjectBody extends R2ObjectMetadata {
  readonly body: ReadableStream<Uint8Array>;
  arrayBuffer(): Promise<ArrayBuffer>;
  bytes(): Promise<Uint8Array>;
  text(): Promise<string>;
  json<T = unknown>(): Promise<T>;
  blob(): Promise<Blob>;
}

export interface R2ListOptions {
  prefix?: string;
  limit?: number;
  cursor?: string;
}

export interface R2Objects {
  objects: R2ObjectMetadata[];
  truncated: boolean;
  cursor?: string;
}

export type R2PutValue =
  | Uint8Array
  | ArrayBuffer
  | ArrayBufferView
  | string
  | Blob
  | ReadableStream<Uint8Array>
  | null;

export interface MemoryR2Bucket {
  put(key: string, value: R2PutValue, options?: R2PutOptions): Promise<R2ObjectMetadata>;
  get(key: string): Promise<R2ObjectBody | null>;
  head(key: string): Promise<R2ObjectMetadata | null>;
  delete(keys: string | readonly string[]): Promise<void>;
  list(options?: R2ListOptions): Promise<R2Objects>;
  keys(): string[];
  clear(): void;
  readonly size: number;
}

interface StoredR2Entry {
  key: string;
  data: Uint8Array;
  etag: string;
  uploaded: Date;
  httpMetadata: R2HTTPMetadata;
  customMetadata: Record<string, string>;
}

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder();

async function toBytesCopy(value: R2PutValue): Promise<Uint8Array> {
  if (value === null) return new Uint8Array(0);
  if (typeof value === "string") return textEncoder.encode(value);
  if (value instanceof Uint8Array) {
    const out = new Uint8Array(value.byteLength);
    out.set(value);
    return out;
  }
  if (value instanceof ArrayBuffer) {
    return new Uint8Array(value.slice(0));
  }
  if (ArrayBuffer.isView(value)) {
    const out = new Uint8Array(value.byteLength);
    out.set(new Uint8Array(value.buffer, value.byteOffset, value.byteLength));
    return out;
  }
  if (typeof Blob !== "undefined" && value instanceof Blob) {
    return new Uint8Array(await value.arrayBuffer());
  }
  if (typeof ReadableStream !== "undefined" && value instanceof ReadableStream) {
    const reader = value.getReader();
    const chunks: Uint8Array[] = [];
    let total = 0;
    try {
      while (true) {
        const { done, value: chunk } = await reader.read();
        if (done) break;
        const u8 = chunk instanceof Uint8Array ? chunk : new Uint8Array(chunk);
        chunks.push(u8);
        total += u8.byteLength;
      }
    } finally {
      reader.releaseLock();
    }
    const out = new Uint8Array(total);
    let offset = 0;
    for (const c of chunks) {
      out.set(c, offset);
      offset += c.byteLength;
    }
    return out;
  }
  throw new TypeError("Unsupported R2 put value type");
}

function makeMetadata(entry: StoredR2Entry): R2ObjectMetadata {
  return {
    key: entry.key,
    size: entry.data.byteLength,
    etag: entry.etag,
    httpEtag: `"${entry.etag}"`,
    uploaded: new Date(entry.uploaded.getTime()),
    httpMetadata: { ...entry.httpMetadata },
    customMetadata: { ...entry.customMetadata },
  };
}

/**
 * Creates an in-memory Cloudflare R2Bucket test double compatible with
 * `unmbt/ciallo-blob` (`R2BlobStore` / `JsR2Bucket`).
 */
export function createMemoryR2Bucket(): MemoryR2Bucket {
  const store = new Map<string, StoredR2Entry>();

  return {
    async put(key: string, value: R2PutValue, options?: R2PutOptions): Promise<R2ObjectMetadata> {
      const data = await toBytesCopy(value);
      const etag = createHash("sha256").update(data).digest("hex").slice(0, 32);
      const entry: StoredR2Entry = {
        key,
        data,
        etag,
        uploaded: new Date(),
        httpMetadata: { ...(options?.httpMetadata ?? {}) },
        customMetadata: { ...(options?.customMetadata ?? {}) },
      };
      store.set(key, entry);
      return makeMetadata(entry);
    },

    async get(key: string): Promise<R2ObjectBody | null> {
      const entry = store.get(key);
      if (!entry) return null;
      const meta = makeMetadata(entry);
      const snapshot = new Uint8Array(entry.data.byteLength);
      snapshot.set(entry.data);

      return {
        ...meta,
        get body(): ReadableStream<Uint8Array> {
          return new ReadableStream<Uint8Array>({
            start(controller) {
              if (snapshot.byteLength > 0) {
                const copy = new Uint8Array(snapshot.byteLength);
                copy.set(snapshot);
                controller.enqueue(copy);
              }
              controller.close();
            },
          });
        },
        async arrayBuffer(): Promise<ArrayBuffer> {
          return snapshot.buffer.slice(
            snapshot.byteOffset,
            snapshot.byteOffset + snapshot.byteLength,
          );
        },
        async bytes(): Promise<Uint8Array> {
          const out = new Uint8Array(snapshot.byteLength);
          out.set(snapshot);
          return out;
        },
        async text(): Promise<string> {
          return textDecoder.decode(snapshot);
        },
        async json<T = unknown>(): Promise<T> {
          return JSON.parse(textDecoder.decode(snapshot)) as T;
        },
        async blob(): Promise<Blob> {
          return new Blob([snapshot], {
            type: meta.httpMetadata.contentType ?? "application/octet-stream",
          });
        },
      };
    },

    async head(key: string): Promise<R2ObjectMetadata | null> {
      const entry = store.get(key);
      return entry ? makeMetadata(entry) : null;
    },

    async delete(keys: string | readonly string[]): Promise<void> {
      if (typeof keys === "string") {
        store.delete(keys);
      } else {
        for (const k of keys) {
          store.delete(k);
        }
      }
    },

    async list(options: R2ListOptions = {}): Promise<R2Objects> {
      const prefix = options.prefix ?? "";
      const limit = options.limit ?? 1000;
      if (limit <= 0) {
        return { objects: [], truncated: false };
      }
      const allKeys = Array.from(store.keys())
        .filter((k) => k.startsWith(prefix))
        .sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));

      let startIdx = 0;
      if (options.cursor) {
        const parsed = Number.parseInt(options.cursor, 10);
        if (Number.isFinite(parsed) && parsed > 0) {
          startIdx = parsed;
        }
      }

      const slice = allKeys.slice(startIdx, startIdx + limit);
      const objects = slice
        .map((k) => store.get(k))
        .filter((e): e is StoredR2Entry => e !== undefined)
        .map(makeMetadata);
      const nextIdx = startIdx + slice.length;
      const truncated = nextIdx < allKeys.length;
      return truncated
        ? { objects, truncated: true, cursor: String(nextIdx) }
        : { objects, truncated: false };
    },

    keys(): string[] {
      return Array.from(store.keys()).sort((a, b) => (a < b ? -1 : a > b ? 1 : 0));
    },

    clear(): void {
      store.clear();
    },

    get size(): number {
      return store.size;
    },
  };
}
