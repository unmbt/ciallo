///|
#external
priv type JsFsBlobResult

///|
#external
priv type JsFsWriteHandle

///|
#external
priv type JsFsReadHandle

///|
extern "js" fn js_fs_blob_put(
  root_dir : String,
  key : String,
  content_type : String,
  data : Bytes,
) -> @js_async.Promise[String] =
  #| async (rootDir, key, contentType, data) => {
  #|   if (!rootDir) return "ERR_STORAGE:root_dir must not be empty";
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     const path = await import("node:path");
  #|     const isWin = typeof process !== "undefined" && process.platform === "win32";
  #|     const norm = (p) => {
  #|       const s = p.replace(/\\/g, "/").replace(/\/+$/, "");
  #|       return isWin ? s.toLowerCase() : s;
  #|     };
  #|     const contained = (base, target) => {
  #|       const b = norm(base);
  #|       const t = norm(target);
  #|       return t === b || (b === "/" ? t.startsWith("/") : t.startsWith(b + "/"));
  #|     };
  #|     const lstatOpt = async (p) => {
  #|       try {
  #|         return await fsp.lstat(p);
  #|       } catch (e) {
  #|         if (e && (e.code === "ENOENT" || e.code === "ENOTDIR")) return null;
  #|         throw e;
  #|       }
  #|     };
  #|     const ensureSubdir = async (realBase, realParent, seg) => {
  #|       const next = path.join(realParent, seg);
  #|       const lst = await lstatOpt(next);
  #|       if (lst === null) {
  #|         try {
  #|           await fsp.mkdir(next, { recursive: false });
  #|         } catch (e) {
  #|           if (!e || e.code !== "EEXIST") throw e;
  #|         }
  #|         const after = await lstatOpt(next);
  #|         if (!after || after.isSymbolicLink() || !after.isDirectory()) {
  #|           return { err: "ERR_INVALID_KEY", path: "" };
  #|         }
  #|       } else if (lst.isSymbolicLink()) {
  #|         return { err: "ERR_INVALID_KEY", path: "" };
  #|       } else if (!lst.isDirectory()) {
  #|         return { err: "ERR_STORAGE:path segment conflicts with non-directory entry", path: "" };
  #|       }
  #|       const realNext = await fsp.realpath(next);
  #|       if (!contained(realBase, realNext)) {
  #|         return { err: "ERR_INVALID_KEY", path: "" };
  #|       }
  #|       return { err: "", path: realNext };
  #|     };
  #|     await fsp.mkdir(rootDir, { recursive: true });
  #|     const realRoot = await fsp.realpath(rootDir);
  #|     const dRootRes = await ensureSubdir(realRoot, realRoot, "data");
  #|     if (dRootRes.err) return dRootRes.err;
  #|     const mRootRes = await ensureSubdir(realRoot, realRoot, "meta");
  #|     if (mRootRes.err) return mRootRes.err;
  #|     const realDataRoot = dRootRes.path;
  #|     const realMetaRoot = mRootRes.path;
  #|     const parts = key.split("/");
  #|     const leaf = parts[parts.length - 1];
  #|     let curData = realDataRoot;
  #|     let curMeta = realMetaRoot;
  #|     for (let i = 0; i < parts.length - 1; i++) {
  #|       const dr = await ensureSubdir(realDataRoot, curData, parts[i]);
  #|       if (dr.err) return dr.err;
  #|       curData = dr.path;
  #|       const mr = await ensureSubdir(realMetaRoot, curMeta, parts[i]);
  #|       if (mr.err) return mr.err;
  #|       curMeta = mr.path;
  #|     }
  #|     const dataPath = path.join(curData, leaf);
  #|     const metaPath = path.join(curMeta, leaf + ".ct");
  #|     const checkTarget = async (base, target) => {
  #|       const lst = await lstatOpt(target);
  #|       if (lst === null) return { err: "", existed: false };
  #|       if (lst.isSymbolicLink()) return { err: "ERR_INVALID_KEY", existed: true };
  #|       if (!lst.isFile()) return { err: "ERR_STORAGE:blob key conflicts with non-regular entry", existed: true };
  #|       const rt = await fsp.realpath(target);
  #|       if (!contained(base, rt)) return { err: "ERR_INVALID_KEY", existed: true };
  #|       return { err: "", existed: true };
  #|     };
  #|     const dc = await checkTarget(realDataRoot, dataPath);
  #|     if (dc.err) return dc.err;
  #|     const mc = await checkTarget(realMetaRoot, metaPath);
  #|     if (mc.err) return mc.err;
  #|     await fsp.writeFile(dataPath, data);
  #|     try {
  #|       await fsp.writeFile(metaPath, contentType, "utf8");
  #|     } catch (e) {
  #|       if (!dc.existed) {
  #|         try { await fsp.rm(dataPath, { force: true }); } catch (_) {}
  #|       }
  #|       throw e;
  #|     }
  #|     return "";
  #|   } catch (e) {
  #|     return "ERR_STORAGE:" + String(e && e.message ? e.message : e);
  #|   }
  #| }

///|
extern "js" fn js_fs_blob_get(
  root_dir : String,
  key : String,
) -> @js_async.Promise[JsFsBlobResult] =
  #| async (rootDir, key) => {
  #|   if (!rootDir) return { status: "missing", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     const path = await import("node:path");
  #|     const isWin = typeof process !== "undefined" && process.platform === "win32";
  #|     const norm = (p) => {
  #|       const s = p.replace(/\\/g, "/").replace(/\/+$/, "");
  #|       return isWin ? s.toLowerCase() : s;
  #|     };
  #|     const contained = (base, target) => {
  #|       const b = norm(base);
  #|       const t = norm(target);
  #|       return t === b || (b === "/" ? t.startsWith("/") : t.startsWith(b + "/"));
  #|     };
  #|     const lstatOpt = async (p) => {
  #|       try {
  #|         return await fsp.lstat(p);
  #|       } catch (e) {
  #|         if (e && (e.code === "ENOENT" || e.code === "ENOTDIR")) return null;
  #|         throw e;
  #|       }
  #|     };
  #|     const walkDirs = async (realBase, startDir, segs, count) => {
  #|       let cur = startDir;
  #|       for (let i = 0; i < count; i++) {
  #|         const next = path.join(cur, segs[i]);
  #|         const lst = await lstatOpt(next);
  #|         if (lst === null || lst.isFile()) return { status: "missing", path: "" };
  #|         if (lst.isSymbolicLink() || !lst.isDirectory()) return { status: "invalid_key", path: "" };
  #|         const realNext = await fsp.realpath(next);
  #|         if (!contained(realBase, realNext)) return { status: "invalid_key", path: "" };
  #|         cur = realNext;
  #|       }
  #|       return { status: "ok", path: cur };
  #|     };
  #|     let realRoot;
  #|     try {
  #|       realRoot = await fsp.realpath(rootDir);
  #|     } catch (e) {
  #|       if (e && e.code === "ENOENT") return { status: "missing", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|       throw e;
  #|     }
  #|     const dRoot = await walkDirs(realRoot, realRoot, ["data"], 1);
  #|     if (dRoot.status !== "ok") {
  #|       return { status: dRoot.status, contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     }
  #|     const realDataRoot = dRoot.path;
  #|     const parts = key.split("/");
  #|     const leaf = parts[parts.length - 1];
  #|     const dParent = await walkDirs(realDataRoot, realDataRoot, parts, parts.length - 1);
  #|     if (dParent.status !== "ok") {
  #|       return { status: dParent.status, contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     }
  #|     const dataPath = path.join(dParent.path, leaf);
  #|     const lst = await lstatOpt(dataPath);
  #|     if (lst === null) return { status: "missing", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     if (lst.isSymbolicLink()) return { status: "invalid_key", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     if (lst.isDirectory()) {
  #|       const rd = await fsp.realpath(dataPath);
  #|       if (!contained(realDataRoot, rd)) return { status: "invalid_key", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|       return { status: "missing", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     }
  #|     if (!lst.isFile()) {
  #|       return { status: "invalid_key", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     }
  #|     const realData = await fsp.realpath(dataPath);
  #|     if (!contained(realDataRoot, realData)) {
  #|       return { status: "invalid_key", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     }
  #|     const buf = await fsp.readFile(realData);
  #|     let contentType = "application/octet-stream";
  #|     try {
  #|       const mRoot = await walkDirs(realRoot, realRoot, ["meta"], 1);
  #|       if (mRoot.status === "ok") {
  #|         const mParent = await walkDirs(mRoot.path, mRoot.path, parts, parts.length - 1);
  #|         if (mParent.status === "ok") {
  #|           const metaPath = path.join(mParent.path, leaf + ".ct");
  #|           const mlst = await lstatOpt(metaPath);
  #|           if (mlst && mlst.isFile() && !mlst.isSymbolicLink()) {
  #|             const realMeta = await fsp.realpath(metaPath);
  #|             if (contained(mRoot.path, realMeta)) {
  #|               const ct = (await fsp.readFile(realMeta, "utf8")).trim();
  #|               if (ct) contentType = ct;
  #|             }
  #|           }
  #|         }
  #|       }
  #|     } catch (_) {}
  #|     return {
  #|       status: "found",
  #|       contentType,
  #|       data: new Uint8Array(buf),
  #|       size: buf.length,
  #|       mtimeMs: Math.trunc(lst.mtimeMs || 0),
  #|       error: "",
  #|     };
  #|   } catch (e) {
  #|     return { status: "error", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: String(e && e.message ? e.message : e) };
  #|   }
  #| }

///|
extern "js" fn js_fs_blob_head(
  root_dir : String,
  key : String,
) -> @js_async.Promise[JsFsBlobResult] =
  #| async (rootDir, key) => {
  #|   if (!rootDir) return { status: "missing", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     const path = await import("node:path");
  #|     const isWin = typeof process !== "undefined" && process.platform === "win32";
  #|     const norm = (p) => {
  #|       const s = p.replace(/\\/g, "/").replace(/\/+$/, "");
  #|       return isWin ? s.toLowerCase() : s;
  #|     };
  #|     const contained = (base, target) => {
  #|       const b = norm(base);
  #|       const t = norm(target);
  #|       return t === b || (b === "/" ? t.startsWith("/") : t.startsWith(b + "/"));
  #|     };
  #|     const lstatOpt = async (p) => {
  #|       try {
  #|         return await fsp.lstat(p);
  #|       } catch (e) {
  #|         if (e && (e.code === "ENOENT" || e.code === "ENOTDIR")) return null;
  #|         throw e;
  #|       }
  #|     };
  #|     const walkDirs = async (realBase, startDir, segs, count) => {
  #|       let cur = startDir;
  #|       for (let i = 0; i < count; i++) {
  #|         const next = path.join(cur, segs[i]);
  #|         const lst = await lstatOpt(next);
  #|         if (lst === null || lst.isFile()) return { status: "missing", path: "" };
  #|         if (lst.isSymbolicLink() || !lst.isDirectory()) return { status: "invalid_key", path: "" };
  #|         const realNext = await fsp.realpath(next);
  #|         if (!contained(realBase, realNext)) return { status: "invalid_key", path: "" };
  #|         cur = realNext;
  #|       }
  #|       return { status: "ok", path: cur };
  #|     };
  #|     let realRoot;
  #|     try {
  #|       realRoot = await fsp.realpath(rootDir);
  #|     } catch (e) {
  #|       if (e && e.code === "ENOENT") return { status: "missing", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|       throw e;
  #|     }
  #|     const dRoot = await walkDirs(realRoot, realRoot, ["data"], 1);
  #|     if (dRoot.status !== "ok") {
  #|       return { status: dRoot.status, contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     }
  #|     const realDataRoot = dRoot.path;
  #|     const parts = key.split("/");
  #|     const leaf = parts[parts.length - 1];
  #|     const dParent = await walkDirs(realDataRoot, realDataRoot, parts, parts.length - 1);
  #|     if (dParent.status !== "ok") {
  #|       return { status: dParent.status, contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     }
  #|     const dataPath = path.join(dParent.path, leaf);
  #|     const lst = await lstatOpt(dataPath);
  #|     if (lst === null) return { status: "missing", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     if (lst.isSymbolicLink()) return { status: "invalid_key", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     if (lst.isDirectory()) {
  #|       const rd = await fsp.realpath(dataPath);
  #|       if (!contained(realDataRoot, rd)) return { status: "invalid_key", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|       return { status: "missing", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     }
  #|     if (!lst.isFile()) return { status: "invalid_key", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     const realData = await fsp.realpath(dataPath);
  #|     if (!contained(realDataRoot, realData)) return { status: "invalid_key", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: "" };
  #|     let contentType = "application/octet-stream";
  #|     try {
  #|       const mRoot = await walkDirs(realRoot, realRoot, ["meta"], 1);
  #|       if (mRoot.status === "ok") {
  #|         const mParent = await walkDirs(mRoot.path, mRoot.path, parts, parts.length - 1);
  #|         if (mParent.status === "ok") {
  #|           const metaPath = path.join(mParent.path, leaf + ".ct");
  #|           const mlst = await lstatOpt(metaPath);
  #|           if (mlst && mlst.isFile() && !mlst.isSymbolicLink()) {
  #|             const realMeta = await fsp.realpath(metaPath);
  #|             if (contained(mRoot.path, realMeta)) {
  #|               const ct = (await fsp.readFile(realMeta, "utf8")).trim();
  #|               if (ct) contentType = ct;
  #|             }
  #|           }
  #|         }
  #|       }
  #|     } catch (_) {}
  #|     return {
  #|       status: "found",
  #|       contentType,
  #|       data: new Uint8Array(0),
  #|       size: Number(lst.size || 0),
  #|       mtimeMs: Math.trunc(lst.mtimeMs || 0),
  #|       error: "",
  #|     };
  #|   } catch (e) {
  #|     return { status: "error", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: String(e && e.message ? e.message : e) };
  #|   }
  #| }

///|
extern "js" fn js_fs_open_write(
  root_dir : String,
  key : String,
  content_type : String,
) -> @js_async.Promise[JsFsWriteHandle] =
  #| async (rootDir, key, contentType) => {
  #|   if (!rootDir) return { errTag: "ERR_STORAGE:root_dir must not be empty", fh: null, fsp: null, dataPath: "", metaPath: "", existed: false, contentType };
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     const path = await import("node:path");
  #|     const isWin = typeof process !== "undefined" && process.platform === "win32";
  #|     const norm = (p) => {
  #|       const s = p.replace(/\\/g, "/").replace(/\/+$/, "");
  #|       return isWin ? s.toLowerCase() : s;
  #|     };
  #|     const contained = (base, target) => {
  #|       const b = norm(base);
  #|       const t = norm(target);
  #|       return t === b || (b === "/" ? t.startsWith("/") : t.startsWith(b + "/"));
  #|     };
  #|     const lstatOpt = async (p) => {
  #|       try {
  #|         return await fsp.lstat(p);
  #|       } catch (e) {
  #|         if (e && (e.code === "ENOENT" || e.code === "ENOTDIR")) return null;
  #|         throw e;
  #|       }
  #|     };
  #|     const ensureSubdir = async (realBase, realParent, seg) => {
  #|       const next = path.join(realParent, seg);
  #|       const lst = await lstatOpt(next);
  #|       if (lst === null) {
  #|         try {
  #|           await fsp.mkdir(next, { recursive: false });
  #|         } catch (e) {
  #|           if (!e || e.code !== "EEXIST") throw e;
  #|         }
  #|         const after = await lstatOpt(next);
  #|         if (!after || after.isSymbolicLink() || !after.isDirectory()) {
  #|           return { err: "ERR_INVALID_KEY", path: "" };
  #|         }
  #|       } else if (lst.isSymbolicLink()) {
  #|         return { err: "ERR_INVALID_KEY", path: "" };
  #|       } else if (!lst.isDirectory()) {
  #|         return { err: "ERR_STORAGE:path segment conflicts with non-directory entry", path: "" };
  #|       }
  #|       const realNext = await fsp.realpath(next);
  #|       if (!contained(realBase, realNext)) {
  #|         return { err: "ERR_INVALID_KEY", path: "" };
  #|       }
  #|       return { err: "", path: realNext };
  #|     };
  #|     await fsp.mkdir(rootDir, { recursive: true });
  #|     const realRoot = await fsp.realpath(rootDir);
  #|     const dRootRes = await ensureSubdir(realRoot, realRoot, "data");
  #|     if (dRootRes.err) return { errTag: dRootRes.err, fh: null, fsp: null, dataPath: "", metaPath: "", existed: false, contentType };
  #|     const mRootRes = await ensureSubdir(realRoot, realRoot, "meta");
  #|     if (mRootRes.err) return { errTag: mRootRes.err, fh: null, fsp: null, dataPath: "", metaPath: "", existed: false, contentType };
  #|     const realDataRoot = dRootRes.path;
  #|     const realMetaRoot = mRootRes.path;
  #|     const parts = key.split("/");
  #|     const leaf = parts[parts.length - 1];
  #|     let curData = realDataRoot;
  #|     let curMeta = realMetaRoot;
  #|     for (let i = 0; i < parts.length - 1; i++) {
  #|       const dr = await ensureSubdir(realDataRoot, curData, parts[i]);
  #|       if (dr.err) return { errTag: dr.err, fh: null, fsp: null, dataPath: "", metaPath: "", existed: false, contentType };
  #|       curData = dr.path;
  #|       const mr = await ensureSubdir(realMetaRoot, curMeta, parts[i]);
  #|       if (mr.err) return { errTag: mr.err, fh: null, fsp: null, dataPath: "", metaPath: "", existed: false, contentType };
  #|       curMeta = mr.path;
  #|     }
  #|     const dataPath = path.join(curData, leaf);
  #|     const metaPath = path.join(curMeta, leaf + ".ct");
  #|     const checkTarget = async (base, target) => {
  #|       const lst = await lstatOpt(target);
  #|       if (lst === null) return { err: "", existed: false };
  #|       if (lst.isSymbolicLink()) return { err: "ERR_INVALID_KEY", existed: true };
  #|       if (!lst.isFile()) return { err: "ERR_STORAGE:blob key conflicts with non-regular entry", existed: true };
  #|       const rt = await fsp.realpath(target);
  #|       if (!contained(base, rt)) return { err: "ERR_INVALID_KEY", existed: true };
  #|       return { err: "", existed: true };
  #|     };
  #|     const dc = await checkTarget(realDataRoot, dataPath);
  #|     if (dc.err) return { errTag: dc.err, fh: null, fsp: null, dataPath: "", metaPath: "", existed: false, contentType };
  #|     const mc = await checkTarget(realMetaRoot, metaPath);
  #|     if (mc.err) return { errTag: mc.err, fh: null, fsp: null, dataPath: "", metaPath: "", existed: false, contentType };
  #|     const fh = await fsp.open(dataPath, "w");
  #|     return { errTag: "", fh, fsp, dataPath, metaPath, existed: dc.existed, contentType, closed: false };
  #|   } catch (e) {
  #|     return { errTag: "ERR_STORAGE:" + String(e && e.message ? e.message : e), fh: null, fsp: null, dataPath: "", metaPath: "", existed: false, contentType };
  #|   }
  #| }

///|
extern "js" fn js_fs_write_err_tag(h : JsFsWriteHandle) -> String =
  #| (h) => String(h?.errTag || "")

///|
extern "js" fn js_fs_write_chunk(
  h : JsFsWriteHandle,
  chunk : Bytes,
) -> @js_async.Promise[String] =
  #| async (h, chunk) => {
  #|   try {
  #|     let off = 0;
  #|     while (off < chunk.length) {
  #|       const { bytesWritten } = await h.fh.write(chunk, off, chunk.length - off);
  #|       if (bytesWritten <= 0) return "ERR_STORAGE:short write";
  #|       off += bytesWritten;
  #|     }
  #|     return "";
  #|   } catch (e) {
  #|     return "ERR_STORAGE:" + String(e && e.message ? e.message : e);
  #|   }
  #| }

///|
extern "js" fn js_fs_write_finish(
  h : JsFsWriteHandle,
) -> @js_async.Promise[JsFsBlobResult] =
  #| async (h) => {
  #|   try {
  #|     const st = await h.fh.stat();
  #|     if (!h.closed) {
  #|       h.closed = true;
  #|       await h.fh.close();
  #|     }
  #|     await h.fsp.writeFile(h.metaPath, h.contentType, "utf8");
  #|     return {
  #|       status: "found",
  #|       contentType: h.contentType,
  #|       data: new Uint8Array(0),
  #|       size: Number(st.size || 0),
  #|       mtimeMs: Math.trunc(st.mtimeMs || 0),
  #|       error: "",
  #|     };
  #|   } catch (e) {
  #|     if (!h.closed && h.fh) {
  #|       h.closed = true;
  #|       try { await h.fh.close(); } catch (_) {}
  #|     }
  #|     if (!h.existed && h.fsp && h.dataPath) {
  #|       try { await h.fsp.rm(h.dataPath, { force: true }); } catch (_) {}
  #|     }
  #|     return { status: "error", contentType: "", data: new Uint8Array(0), size: 0, mtimeMs: 0, error: String(e && e.message ? e.message : e) };
  #|   }
  #| }

///|
extern "js" fn js_fs_write_abort(
  h : JsFsWriteHandle,
) -> @js_async.Promise[Unit] =
  #| async (h) => {
  #|   if (!h) return;
  #|   if (!h.closed && h.fh) {
  #|     h.closed = true;
  #|     try { await h.fh.close(); } catch (_) {}
  #|   }
  #|   if (!h.existed && h.fsp && h.dataPath) {
  #|     try { await h.fsp.rm(h.dataPath, { force: true }); } catch (_) {}
  #|   }
  #| }

///|
extern "js" fn js_fs_open_read(
  root_dir : String,
  key : String,
) -> @js_async.Promise[JsFsReadHandle] =
  #| async (rootDir, key) => {
  #|   if (!rootDir) return { status: "missing", fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     const path = await import("node:path");
  #|     const isWin = typeof process !== "undefined" && process.platform === "win32";
  #|     const norm = (p) => {
  #|       const s = p.replace(/\\/g, "/").replace(/\/+$/, "");
  #|       return isWin ? s.toLowerCase() : s;
  #|     };
  #|     const contained = (base, target) => {
  #|       const b = norm(base);
  #|       const t = norm(target);
  #|       return t === b || (b === "/" ? t.startsWith("/") : t.startsWith(b + "/"));
  #|     };
  #|     const lstatOpt = async (p) => {
  #|       try {
  #|         return await fsp.lstat(p);
  #|       } catch (e) {
  #|         if (e && (e.code === "ENOENT" || e.code === "ENOTDIR")) return null;
  #|         throw e;
  #|       }
  #|     };
  #|     const walkDirs = async (realBase, startDir, segs, count) => {
  #|       let cur = startDir;
  #|       for (let i = 0; i < count; i++) {
  #|         const next = path.join(cur, segs[i]);
  #|         const lst = await lstatOpt(next);
  #|         if (lst === null || lst.isFile()) return { status: "missing", path: "" };
  #|         if (lst.isSymbolicLink() || !lst.isDirectory()) return { status: "invalid_key", path: "" };
  #|         const realNext = await fsp.realpath(next);
  #|         if (!contained(realBase, realNext)) return { status: "invalid_key", path: "" };
  #|         cur = realNext;
  #|       }
  #|       return { status: "ok", path: cur };
  #|     };
  #|     let realRoot;
  #|     try {
  #|       realRoot = await fsp.realpath(rootDir);
  #|     } catch (e) {
  #|       if (e && e.code === "ENOENT") return { status: "missing", fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|       throw e;
  #|     }
  #|     const dRoot = await walkDirs(realRoot, realRoot, ["data"], 1);
  #|     if (dRoot.status !== "ok") {
  #|       return { status: dRoot.status, fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|     }
  #|     const realDataRoot = dRoot.path;
  #|     const parts = key.split("/");
  #|     const leaf = parts[parts.length - 1];
  #|     const dParent = await walkDirs(realDataRoot, realDataRoot, parts, parts.length - 1);
  #|     if (dParent.status !== "ok") {
  #|       return { status: dParent.status, fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|     }
  #|     const dataPath = path.join(dParent.path, leaf);
  #|     const lst = await lstatOpt(dataPath);
  #|     if (lst === null) return { status: "missing", fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|     if (lst.isSymbolicLink()) return { status: "invalid_key", fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|     if (lst.isDirectory()) {
  #|       const rd = await fsp.realpath(dataPath);
  #|       if (!contained(realDataRoot, rd)) return { status: "invalid_key", fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|       return { status: "missing", fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|     }
  #|     if (!lst.isFile()) return { status: "invalid_key", fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|     const realData = await fsp.realpath(dataPath);
  #|     if (!contained(realDataRoot, realData)) return { status: "invalid_key", fh: null, contentType: "", size: 0, mtimeMs: 0, error: "", closed: true };
  #|     let contentType = "application/octet-stream";
  #|     try {
  #|       const mRoot = await walkDirs(realRoot, realRoot, ["meta"], 1);
  #|       if (mRoot.status === "ok") {
  #|         const mParent = await walkDirs(mRoot.path, mRoot.path, parts, parts.length - 1);
  #|         if (mParent.status === "ok") {
  #|           const metaPath = path.join(mParent.path, leaf + ".ct");
  #|           const mlst = await lstatOpt(metaPath);
  #|           if (mlst && mlst.isFile() && !mlst.isSymbolicLink()) {
  #|             const realMeta = await fsp.realpath(metaPath);
  #|             if (contained(mRoot.path, realMeta)) {
  #|               const ct = (await fsp.readFile(realMeta, "utf8")).trim();
  #|               if (ct) contentType = ct;
  #|             }
  #|           }
  #|         }
  #|       }
  #|     } catch (_) {}
  #|     const fh = await fsp.open(realData, "r");
  #|     const st = await fh.stat();
  #|     return {
  #|       status: "found",
  #|       fh,
  #|       contentType,
  #|       size: Number(st.size || 0),
  #|       mtimeMs: Math.trunc(st.mtimeMs || 0),
  #|       error: "",
  #|       closed: false,
  #|     };
  #|   } catch (e) {
  #|     return { status: "error", fh: null, contentType: "", size: 0, mtimeMs: 0, error: String(e && e.message ? e.message : e), closed: true };
  #|   }
  #| }

///|
extern "js" fn js_fs_read_status(h : JsFsReadHandle) -> String =
  #| (h) => String(h?.status || "error")

///|
extern "js" fn js_fs_read_ct(h : JsFsReadHandle) -> String =
  #| (h) => String(h?.contentType || "application/octet-stream")

///|
extern "js" fn js_fs_read_size(h : JsFsReadHandle) -> Double =
  #| (h) => Number(h?.size || 0)

///|
extern "js" fn js_fs_read_mtime(h : JsFsReadHandle) -> Double =
  #| (h) => Number(h?.mtimeMs || 0)

///|
extern "js" fn js_fs_read_error(h : JsFsReadHandle) -> String =
  #| (h) => String(h?.error || "")

///|
extern "js" fn js_fs_read_chunk(
  h : JsFsReadHandle,
  offset : Double,
  len : Int32,
) -> @js_async.Promise[Bytes] =
  #| async (h, offset, len) => {
  #|   if (!h || h.closed || !h.fh || len <= 0) return new Uint8Array(0);
  #|   const buf = new Uint8Array(len);
  #|   const { bytesRead } = await h.fh.read(buf, 0, len, offset);
  #|   if (bytesRead <= 0) return new Uint8Array(0);
  #|   return bytesRead === len ? buf : buf.subarray(0, bytesRead);
  #| }

///|
extern "js" fn js_fs_read_close(h : JsFsReadHandle) -> Unit =
  #| (h) => {
  #|   if (!h || h.closed || !h.fh) return;
  #|   h.closed = true;
  #|   h.fh.close().catch(() => {});
  #| }

///|
extern "js" fn js_fs_blob_delete(
  root_dir : String,
  key : String,
) -> @js_async.Promise[String] =
  #| async (rootDir, key) => {
  #|   if (!rootDir) return "";
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     const path = await import("node:path");
  #|     const isWin = typeof process !== "undefined" && process.platform === "win32";
  #|     const norm = (p) => {
  #|       const s = p.replace(/\\/g, "/").replace(/\/+$/, "");
  #|       return isWin ? s.toLowerCase() : s;
  #|     };
  #|     const contained = (base, target) => {
  #|       const b = norm(base);
  #|       const t = norm(target);
  #|       return t === b || (b === "/" ? t.startsWith("/") : t.startsWith(b + "/"));
  #|     };
  #|     const lstatOpt = async (p) => {
  #|       try {
  #|         return await fsp.lstat(p);
  #|       } catch (e) {
  #|         if (e && (e.code === "ENOENT" || e.code === "ENOTDIR")) return null;
  #|         throw e;
  #|       }
  #|     };
  #|     const walkDirs = async (realBase, startDir, segs, count) => {
  #|       let cur = startDir;
  #|       for (let i = 0; i < count; i++) {
  #|         const next = path.join(cur, segs[i]);
  #|         const lst = await lstatOpt(next);
  #|         if (lst === null || lst.isFile()) return { status: "missing", path: "" };
  #|         if (lst.isSymbolicLink() || !lst.isDirectory()) return { status: "invalid_key", path: "" };
  #|         const realNext = await fsp.realpath(next);
  #|         if (!contained(realBase, realNext)) return { status: "invalid_key", path: "" };
  #|         cur = realNext;
  #|       }
  #|       return { status: "ok", path: cur };
  #|     };
  #|     let realRoot;
  #|     try {
  #|       realRoot = await fsp.realpath(rootDir);
  #|     } catch (e) {
  #|       if (e && e.code === "ENOENT") return "";
  #|       throw e;
  #|     }
  #|     const safeRemove = async (subName, parts, suffix) => {
  #|       const sRoot = await walkDirs(realRoot, realRoot, [subName], 1);
  #|       if (sRoot.status === "missing") return "ok";
  #|       if (sRoot.status !== "ok") return "invalid_key";
  #|       const sParent = await walkDirs(sRoot.path, sRoot.path, parts, parts.length - 1);
  #|       if (sParent.status === "missing") return "ok";
  #|       if (sParent.status !== "ok") return "invalid_key";
  #|       const target = path.join(sParent.path, parts[parts.length - 1] + suffix);
  #|       const lst = await lstatOpt(target);
  #|       if (lst === null) return "ok";
  #|       if (lst.isSymbolicLink()) return "invalid_key";
  #|       if (lst.isDirectory()) {
  #|         const rd = await fsp.realpath(target);
  #|         if (!contained(sRoot.path, rd)) return "invalid_key";
  #|         return "ok";
  #|       }
  #|       if (!lst.isFile()) return "invalid_key";
  #|       const rt = await fsp.realpath(target);
  #|       if (!contained(sRoot.path, rt)) return "invalid_key";
  #|       await fsp.rm(target, { force: true });
  #|       return "ok";
  #|     };
  #|     const parts = key.split("/");
  #|     const dr = await safeRemove("data", parts, "");
  #|     if (dr === "invalid_key") return "ERR_INVALID_KEY";
  #|     try { await safeRemove("meta", parts, ".ct"); } catch (_) {}
  #|     return "";
  #|   } catch (e) {
  #|     return "ERR_STORAGE:" + String(e && e.message ? e.message : e);
  #|   }
  #| }

///|
extern "js" fn js_fs_blob_status(res : JsFsBlobResult) -> String =
  #| (r) => String(r?.status || "error")

///|
extern "js" fn js_fs_blob_ct(res : JsFsBlobResult) -> String =
  #| (r) => String(r?.contentType || "application/octet-stream")

///|
extern "js" fn js_fs_blob_data(res : JsFsBlobResult) -> Bytes =
  #| (r) => r?.data instanceof Uint8Array ? r.data : new Uint8Array(0)

///|
extern "js" fn js_fs_blob_size(res : JsFsBlobResult) -> Double =
  #| (r) => Number(r?.size || 0)

///|
extern "js" fn js_fs_blob_mtime(res : JsFsBlobResult) -> Double =
  #| (r) => Number(r?.mtimeMs || 0)

///|
extern "js" fn js_fs_blob_error(res : JsFsBlobResult) -> String =
  #| (r) => String(r?.error || "")

///|
async fn fs_blob_put_impl(
  root_dir : String,
  key : String,
  content_type : String,
  data : Bytes,
) -> Unit raise BlobError {
  let err_tag = js_fs_blob_put(root_dir, key, content_type, data).wait() catch {
    err => raise BlobError::StorageFailure("js fs put failed: \{err}")
  }
  if err_tag == "ERR_INVALID_KEY" {
    raise BlobError::InvalidKey(key)
  }
  if err_tag.has_prefix("ERR_STORAGE:") {
    raise BlobError::StorageFailure(err_tag[12:].to_owned())
  }
}

///|
async fn fs_blob_get_impl(
  root_dir : String,
  key : String,
) -> BlobObject? raise BlobError {
  let res = js_fs_blob_get(root_dir, key).wait() catch {
    err => raise BlobError::StorageFailure("js fs get failed: \{err}")
  }
  match js_fs_blob_status(res) {
    "found" =>
      Some({
        content_type: sanitize_read_content_type(js_fs_blob_ct(res)),
        data: js_fs_blob_data(res),
      })
    "missing" => None
    "invalid_key" => raise BlobError::InvalidKey(key)
    _ => raise BlobError::StorageFailure(js_fs_blob_error(res))
  }
}

///|
async fn fs_blob_head_impl(
  root_dir : String,
  key : String,
) -> BlobMeta? raise BlobError {
  let res = js_fs_blob_head(root_dir, key).wait() catch {
    err => raise BlobError::StorageFailure("js fs head failed: \{err}")
  }
  match js_fs_blob_status(res) {
    "found" => {
      let size = js_fs_blob_size(res).to_int64()
      let mtime_ms = js_fs_blob_mtime(res).to_int64()
      Some(
        BlobMeta::BlobMeta(
          content_type=sanitize_read_content_type(js_fs_blob_ct(res)),
          size~,
          etag="W/\"\{size}-\{mtime_ms}\"",
          last_modified_ms=mtime_ms,
        ),
      )
    }
    "missing" => None
    "invalid_key" => raise BlobError::InvalidKey(key)
    _ => raise BlobError::StorageFailure(js_fs_blob_error(res))
  }
}

///|
async fn fs_blob_put_stream_impl(
  root_dir : String,
  key : String,
  content_type : String,
  max_bytes : Int64?,
  content_length : Int64?,
  stream : @http.ByteStream,
) -> BlobMeta raise BlobError {
  match content_length {
    Some(len) if len < 0L => {
      (stream.cancel)("negative content_length")
      raise BlobError::StorageFailure("content_length must not be negative")
    }
    Some(len) =>
      match max_bytes {
        Some(limit) if limit < 0L || len > limit => {
          (stream.cancel)("payload too large")
          raise BlobError::TooLarge(len)
        }
        _ => ()
      }
    None => ()
  }
  let handle = js_fs_open_write(root_dir, key, content_type).wait() catch {
    err => {
      (stream.cancel)("open write failed")
      raise BlobError::StorageFailure("js fs open write failed: \{err}")
    }
  }
  let err_tag = js_fs_write_err_tag(handle)
  if err_tag == "ERR_INVALID_KEY" {
    (stream.cancel)("invalid key")
    raise BlobError::InvalidKey(key)
  }
  if err_tag.has_prefix("ERR_STORAGE:") {
    (stream.cancel)("storage error")
    raise BlobError::StorageFailure(err_tag[12:].to_owned())
  }
  let mut written : Int64 = 0L
  let mut succeeded = false
  defer (@async.protect_from_cancel(() => {
    if !succeeded {
      js_fs_write_abort(handle).wait() catch {
        _ => ()
      }
    }
  }) catch {
    _ => ()
  })
  for ;; {
    let chunk_opt = (stream.next_chunk)() catch {
      err => {
        (stream.cancel)("stream read error")
        raise BlobError::StorageFailure("read upload stream failed: \{err}")
      }
    }
    match chunk_opt {
      None => break
      Some(chunk) => {
        if chunk.is_empty() {
          continue
        }
        written += chunk.length().to_int64()
        match max_bytes {
          Some(limit) if limit < 0L || written > limit => {
            (stream.cancel)("payload too large")
            raise BlobError::TooLarge(written)
          }
          _ => ()
        }
        let werr = js_fs_write_chunk(handle, chunk).wait() catch {
          err => {
            (stream.cancel)("disk write failed")
            raise BlobError::StorageFailure("js fs write chunk failed: \{err}")
          }
        }
        if werr.has_prefix("ERR_STORAGE:") {
          (stream.cancel)("disk write failed")
          raise BlobError::StorageFailure(werr[12:].to_owned())
        }
      }
    }
  }
  let fin = js_fs_write_finish(handle).wait() catch {
    err => raise BlobError::StorageFailure("js fs finish write failed: \{err}")
  }
  if js_fs_blob_status(fin) != "found" {
    raise BlobError::StorageFailure(js_fs_blob_error(fin))
  }
  succeeded = true
  let mtime_ms = js_fs_blob_mtime(fin).to_int64()
  BlobMeta::BlobMeta(
    content_type~,
    size=written,
    etag="W/\"\{written}-\{mtime_ms}\"",
    last_modified_ms=mtime_ms,
  )
}

///|
async fn fs_blob_get_stream_impl(
  root_dir : String,
  key : String,
  range : @http.ByteRange?,
) -> (BlobMeta, @http.ByteStream)? raise BlobError {
  let handle = js_fs_open_read(root_dir, key).wait() catch {
    err => raise BlobError::StorageFailure("js fs open read failed: \{err}")
  }
  match js_fs_read_status(handle) {
    "missing" => return None
    "invalid_key" => raise BlobError::InvalidKey(key)
    "found" => ()
    _ => raise BlobError::StorageFailure(js_fs_read_error(handle))
  }
  let total_size = js_fs_read_size(handle).to_int64()
  let mtime_ms = js_fs_read_mtime(handle).to_int64()
  let meta = BlobMeta::BlobMeta(
    content_type=sanitize_read_content_type(js_fs_read_ct(handle)),
    size=total_size,
    etag="W/\"\{total_size}-\{mtime_ms}\"",
    last_modified_ms=mtime_ms,
  )
  let (start, len) = clamp_range_bounds(total_size, range)
  let pos : Ref[Int64] = { val: start, }
  let remaining : Ref[Int64] = { val: len, }
  let closed : Ref[Bool] = { val: false, }
  let close_fn = () => {
    if !closed.val {
      closed.val = true
      js_fs_read_close(handle)
    }
  }
  let raw_stream = @http.ByteStream::ByteStream(
    next_chunk=() => {
      if closed.val || remaining.val <= 0L {
        close_fn()
        return None
      }
      let to_read = if remaining.val > BLOB_STREAM_CHUNK_SIZE.to_int64() {
        BLOB_STREAM_CHUNK_SIZE
      } else {
        remaining.val.to_int()
      }
      let chunk = js_fs_read_chunk(handle, pos.val.to_double(), to_read).wait() catch {
        err => {
          close_fn()
          raise @http.StreamError::StreamReadError(
            "js fs stream read failed: \{err}",
          )
        }
      }
      if chunk.is_empty() {
        remaining.val = 0L
        close_fn()
        return None
      }
      let n = chunk.length().to_int64()
      pos.val = pos.val + n
      remaining.val = remaining.val - n
      if remaining.val <= 0L {
        close_fn()
      }
      Some(chunk)
    },
    cancel=_ => close_fn(),
  )
  Some((meta, raw_stream.with_cleanup(close_fn)))
}

///|
async fn fs_blob_delete_impl(
  root_dir : String,
  key : String,
) -> Unit raise BlobError {
  let err_tag = js_fs_blob_delete(root_dir, key).wait() catch {
    err => raise BlobError::StorageFailure("js fs delete failed: \{err}")
  }
  if err_tag == "ERR_INVALID_KEY" {
    raise BlobError::InvalidKey(key)
  }
  if err_tag.has_prefix("ERR_STORAGE:") {
    raise BlobError::StorageFailure(err_tag[12:].to_owned())
  }
}
