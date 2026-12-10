///|
#external
priv type JsFsBlobResult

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
  #|   if (!rootDir) return { status: "missing", contentType: "", data: new Uint8Array(0), error: "" };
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
  #|       if (e && e.code === "ENOENT") return { status: "missing", contentType: "", data: new Uint8Array(0), error: "" };
  #|       throw e;
  #|     }
  #|     const dRoot = await walkDirs(realRoot, realRoot, ["data"], 1);
  #|     if (dRoot.status !== "ok") {
  #|       return { status: dRoot.status, contentType: "", data: new Uint8Array(0), error: "" };
  #|     }
  #|     const realDataRoot = dRoot.path;
  #|     const parts = key.split("/");
  #|     const leaf = parts[parts.length - 1];
  #|     const dParent = await walkDirs(realDataRoot, realDataRoot, parts, parts.length - 1);
  #|     if (dParent.status !== "ok") {
  #|       return { status: dParent.status, contentType: "", data: new Uint8Array(0), error: "" };
  #|     }
  #|     const dataPath = path.join(dParent.path, leaf);
  #|     const lst = await lstatOpt(dataPath);
  #|     if (lst === null) return { status: "missing", contentType: "", data: new Uint8Array(0), error: "" };
  #|     if (lst.isSymbolicLink()) return { status: "invalid_key", contentType: "", data: new Uint8Array(0), error: "" };
  #|     if (lst.isDirectory()) {
  #|       const rd = await fsp.realpath(dataPath);
  #|       if (!contained(realDataRoot, rd)) return { status: "invalid_key", contentType: "", data: new Uint8Array(0), error: "" };
  #|       return { status: "missing", contentType: "", data: new Uint8Array(0), error: "" };
  #|     }
  #|     if (!lst.isFile()) {
  #|       return { status: "invalid_key", contentType: "", data: new Uint8Array(0), error: "" };
  #|     }
  #|     const realData = await fsp.realpath(dataPath);
  #|     if (!contained(realDataRoot, realData)) {
  #|       return { status: "invalid_key", contentType: "", data: new Uint8Array(0), error: "" };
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
  #|       error: "",
  #|     };
  #|   } catch (e) {
  #|     return { status: "error", contentType: "", data: new Uint8Array(0), error: String(e && e.message ? e.message : e) };
  #|   }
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
