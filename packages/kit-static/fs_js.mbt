///|
#external
priv type JsFsStatBox

///|
#external
priv type JsFsAssetBox

///|
extern "js" fn js_fs_stat_bundle(
  root : String,
  rel_path : String,
  precompressed : Bool,
  max_bytes : Double,
) -> @js_async.Promise[JsFsStatBox] =
  #| async (root, relPath, precompressed, maxBytes) => {
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     const path = await import("node:path");
  #|     const realRoot = await fsp.realpath(root);
  #|     const isWin = typeof process !== "undefined" && process.platform === "win32";
  #|     const norm = (p) => {
  #|       const s = p.replace(/\\/g, "/").replace(/\/+$/, "");
  #|       return isWin ? s.toLowerCase() : s;
  #|     };
  #|     const cleanRoot = norm(realRoot);
  #|     const statChecked = async (target) => {
  #|       try {
  #|         const realTarget = await fsp.realpath(target);
  #|         const cleanTarget = norm(realTarget);
  #|         if (cleanTarget !== cleanRoot && !cleanTarget.startsWith(cleanRoot + "/")) return null;
  #|         const st = await fsp.stat(realTarget);
  #|         if (!st.isFile() || st.size < 0 || st.size > maxBytes) return null;
  #|         const ms = Math.floor(st.mtimeMs);
  #|         const sec = Math.floor(ms / 1000);
  #|         const sub = (ms % 1000) * 1000000;
  #|         return { realPath: realTarget, size: st.size, mtimeSec: sec, mtimeSub: sub };
  #|       } catch (_e) {
  #|         return null;
  #|       }
  #|     };
  #|     const full = path.join(realRoot, relPath.replace(/^\/+/, ""));
  #|     const main = await statChecked(full);
  #|     if (!main) return null;
  #|     const out = { main, br: null, gz: null };
  #|     if (precompressed) {
  #|       out.br = await statChecked(full + ".br");
  #|       out.gz = await statChecked(full + ".gz");
  #|     }
  #|     return out;
  #|   } catch (_e) {
  #|     return null;
  #|   }
  #| }

///|
extern "js" fn js_stat_box_is_null(b : JsFsStatBox) -> Bool =
  #| (b) => b === null || b === undefined

///|
extern "js" fn js_stat_has_variant(b : JsFsStatBox, kind : Int32) -> Bool =
  #| (b, kind) => {
  #|   const entry = kind === 0 ? b.main : (kind === 1 ? b.br : b.gz);
  #|   return entry !== null && entry !== undefined;
  #| }

///|
extern "js" fn js_stat_real_path(b : JsFsStatBox, kind : Int32) -> String =
  #| (b, kind) => (kind === 0 ? b.main : (kind === 1 ? b.br : b.gz)).realPath

///|
extern "js" fn js_stat_size(b : JsFsStatBox, kind : Int32) -> Double =
  #| (b, kind) => (kind === 0 ? b.main : (kind === 1 ? b.br : b.gz)).size

///|
extern "js" fn js_stat_mtime_sec(b : JsFsStatBox, kind : Int32) -> Double =
  #| (b, kind) => (kind === 0 ? b.main : (kind === 1 ? b.br : b.gz)).mtimeSec

///|
extern "js" fn js_stat_mtime_sub(b : JsFsStatBox, kind : Int32) -> Double =
  #| (b, kind) => (kind === 0 ? b.main : (kind === 1 ? b.br : b.gz)).mtimeSub

///|
extern "js" fn js_fs_open_read_stream(
  real_path : String,
  start_pos : Double,
  end_pos : Double,
) -> @js_async.Promise[@js_async.JsReadableStream] =
  #| async (realPath, startPos, endPos) => {
  #|   const fsp = await import("node:fs/promises");
  #|   const stream = await import("node:stream");
  #|   const fh = await fsp.open(realPath, "r");
  #|   try {
  #|     const nodeStream = fh.createReadStream({
  #|       start: Math.floor(startPos),
  #|       end: Math.floor(endPos),
  #|       autoClose: true,
  #|       highWaterMark: 65536,
  #|     });
  #|     return stream.Readable.toWeb(nodeStream);
  #|   } catch (err) {
  #|     try { await fh.close(); } catch (_e) {}
  #|     throw err;
  #|   }
  #| }

///|
extern "js" fn js_fs_read_asset_async(
  root : String,
  rel_path : String,
  precompressed : Bool,
  max_bytes : Double,
) -> @js_async.Promise[JsFsAssetBox] =
  #| async (root, relPath, precompressed, maxBytes) => {
  #|   try {
  #|     const fsp = await import("node:fs/promises");
  #|     const path = await import("node:path");
  #|     const realRoot = await fsp.realpath(root);
  #|     const isWin = typeof process !== "undefined" && process.platform === "win32";
  #|     const norm = (p) => {
  #|       const s = p.replace(/\\/g, "/").replace(/\/+$/, "");
  #|       return isWin ? s.toLowerCase() : s;
  #|     };
  #|     const cleanRoot = norm(realRoot);
  #|     const readChecked = async (target) => {
  #|       try {
  #|         const realTarget = await fsp.realpath(target);
  #|         const cleanTarget = norm(realTarget);
  #|         if (cleanTarget !== cleanRoot && !cleanTarget.startsWith(cleanRoot + "/")) return null;
  #|         const st = await fsp.stat(realTarget);
  #|         if (!st.isFile() || st.size < 0 || st.size > maxBytes) return null;
  #|         const buf = await fsp.readFile(realTarget);
  #|         return { data: new Uint8Array(buf.buffer, buf.byteOffset, buf.byteLength), mtime: Math.floor(st.mtimeMs / 1000) };
  #|       } catch (_e) {
  #|         return null;
  #|       }
  #|     };
  #|     const full = path.join(realRoot, relPath.replace(/^\/+/, ""));
  #|     const main = await readChecked(full);
  #|     if (!main) return null;
  #|     const out = { data: main.data, mtime: main.mtime, br: null, gz: null };
  #|     if (precompressed) {
  #|       const br = await readChecked(full + ".br");
  #|       if (br) out.br = br.data;
  #|       const gz = await readChecked(full + ".gz");
  #|       if (gz) out.gz = gz.data;
  #|     }
  #|     return out;
  #|   } catch (_e) {
  #|     return null;
  #|   }
  #| }

///|
extern "js" fn js_asset_box_is_null(b : JsFsAssetBox) -> Bool =
  #| (b) => b === null || b === undefined

///|
extern "js" fn js_asset_box_data(b : JsFsAssetBox) -> Bytes =
  #| (b) => b.data

///|
extern "js" fn js_asset_box_mtime(b : JsFsAssetBox) -> Double =
  #| (b) => b.mtime

///|
extern "js" fn js_asset_box_has_br(b : JsFsAssetBox) -> Bool =
  #| (b) => b.br !== null && b.br !== undefined

///|
extern "js" fn js_asset_box_br(b : JsFsAssetBox) -> Bytes =
  #| (b) => b.br

///|
extern "js" fn js_asset_box_has_gz(b : JsFsAssetBox) -> Bool =
  #| (b) => b.gz !== null && b.gz !== undefined

///|
extern "js" fn js_asset_box_gz(b : JsFsAssetBox) -> Bytes =
  #| (b) => b.gz

///|
fn unpack_js_stat(box : JsFsStatBox, kind : Int32) -> FsFileStat? {
  if !js_stat_has_variant(box, kind) {
    return None
  }
  Some({
    real_path: js_stat_real_path(box, kind),
    size: js_stat_size(box, kind).to_int64(),
    mtime_secs: js_stat_mtime_sec(box, kind).to_int64(),
    mtime_subsec: js_stat_mtime_sub(box, kind).to_int64(),
  })
}

///|
async fn open_js_file_stream(
  real_path : String,
  range_start : Int64,
  range_len : Int64,
) -> @http.Body? {
  let range_end = range_start + range_len - 1L
  let js_stream = js_fs_open_read_stream(
    real_path,
    range_start.to_double(),
    range_end.to_double(),
  ).wait() catch {
    _ => return None
  }
  let reader = @js_async.ReadableStream::from_js(js_stream)
  let closed : Ref[Bool] = { val: false, }
  let close_once : () -> Unit = () => {
    if !closed.val {
      closed.val = true
      reader.close()
    }
  }
  let stream = @http.ByteStream::ByteStream(
    next_chunk=async fn() -> Bytes? {
      if closed.val {
        return None
      }
      let chunk_opt = reader.read() catch {
        _ => {
          close_once()
          raise @http.StreamError::StreamReadError(
            "failed to read static file stream",
          )
        }
      }
      match chunk_opt {
        Some(chunk) => Some(chunk)
        None => {
          close_once()
          None
        }
      }
    },
    cancel=_ => close_once(),
  )
  Some(@http.Body::stream_with_cleanup(stream, close_once))
}

///|
async fn fs_serve_asset_impl(
  source : FsAssetSource,
  req : @http.Request,
  normalized_path : String,
  default_cache_control~ : String?,
  immutable_prefixes~ : Array[String],
  precompressed~ : Bool,
) -> @http.Response? {
  let clean_rel = match
    @vfs.validate_normalized_path(normalized_path[:], strict_fs=true) {
    Some(p) => p
    None => return None
  }
  if clean_rel == "/" {
    return None
  }
  let allow_pre = source.precompressed && precompressed
  let box = js_fs_stat_bundle(
    source.root,
    clean_rel,
    allow_pre,
    source.max_file_bytes.to_double(),
  ).wait() catch {
    _ => return None
  }
  if js_stat_box_is_null(box) {
    return None
  }
  let main_stat = match unpack_js_stat(box, 0) {
    Some(s) => s
    None => return None
  }
  let br_stat = unpack_js_stat(box, 1)
  let gz_stat = unpack_js_stat(box, 2)
  build_fs_stream_response(
    req,
    clean_rel,
    main_stat,
    br_stat,
    gz_stat,
    default_cache_control~,
    immutable_prefixes~,
    precompressed=allow_pre,
    open_stream=open_js_file_stream,
  )
}

///|
async fn fs_load_asset_impl(
  source : FsAssetSource,
  normalized_path : String,
) -> @vfs.EmbeddedAsset? {
  let clean_rel = match
    @vfs.validate_normalized_path(normalized_path[:], strict_fs=true) {
    Some(p) => p
    None => return None
  }
  if clean_rel == "/" {
    return None
  }
  let box = js_fs_read_asset_async(
    source.root,
    clean_rel,
    source.precompressed,
    source.max_file_bytes.to_double(),
  ).wait() catch {
    _ => return None
  }
  if js_asset_box_is_null(box) {
    return None
  }
  let bytes = js_asset_box_data(box)
  let mtime_secs = js_asset_box_mtime(box).to_int64()
  let br_bytes : Bytes? = if js_asset_box_has_br(box) {
    Some(js_asset_box_br(box))
  } else {
    None
  }
  let gzip_bytes : Bytes? = if js_asset_box_has_gz(box) {
    Some(js_asset_box_gz(box))
  } else {
    None
  }
  Some(
    @vfs.EmbeddedAsset::EmbeddedAsset(
      path=clean_rel,
      bytes~,
      last_modified_secs=mtime_secs,
      br_bytes?,
      gzip_bytes?,
    ),
  )
}
