///|
extern "js" fn js_fs_read_asset(
  root : String,
  rel_path : String,
  precompressed : Bool,
  max_bytes : Double,
) -> String =
  #| (root, relPath, precompressed, maxBytes) => {
  #|   try {
  #|     const req = typeof require === "function"
  #|       ? require
  #|       : (globalThis.process && globalThis.process.getBuiltinModule
  #|           ? (id) => globalThis.process.getBuiltinModule(id)
  #|           : null);
  #|     if (!req) return "";
  #|     const fs = req("node:fs");
  #|     const path = req("node:path");
  #|     if (!fs || !path) return "";
  #|     const realRoot = fs.realpathSync(root);
  #|     const cleanRoot = realRoot.replace(/\\/g, "/").replace(/\/+$/, "");
  #|     const checkAndRead = (target) => {
  #|       if (!fs.existsSync(target)) return null;
  #|       const realTarget = fs.realpathSync(target);
  #|       const cleanTarget = realTarget.replace(/\\/g, "/");
  #|       if (cleanTarget !== cleanRoot && !cleanTarget.startsWith(cleanRoot + "/")) return null;
  #|       const st = fs.statSync(realTarget);
  #|       if (!st.isFile() || st.size > maxBytes) return null;
  #|       return { data: fs.readFileSync(realTarget).toString("base64"), mtime: Math.floor(st.mtimeMs / 1000) };
  #|     };
  #|     const full = path.join(realRoot, relPath.replace(/^\/+/, ""));
  #|     const main = checkAndRead(full);
  #|     if (!main) return "";
  #|     const out = { data: main.data, mtime: main.mtime };
  #|     if (precompressed) {
  #|       const br = checkAndRead(full + ".br");
  #|       if (br) out.br = br.data;
  #|       const gz = checkAndRead(full + ".gz");
  #|       if (gz) out.gz = gz.data;
  #|     }
  #|     return JSON.stringify(out);
  #|   } catch (_e) {
  #|     return "";
  #|   }
  #| }

///|
fn fs_load_asset_impl(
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
  let raw = js_fs_read_asset(
    source.root,
    clean_rel,
    source.precompressed,
    source.max_file_bytes.to_double(),
  )
  if raw.is_empty() {
    return None
  }
  let parsed = @json.parse(raw) catch { _ => return None }
  match parsed {
    Object(map) => {
      let data_b64 = match map.get("data") {
        Some(String(s)) => s
        _ => return None
      }
      let bytes = @base64.decode(data_b64) catch { _ => return None }
      let mtime_secs : Int64? = match map.get("mtime") {
        Some(Number(n, ..)) => Some(n.to_int64())
        _ => None
      }
      let br_bytes : Bytes? = match map.get("br") {
        Some(String(s)) => Some(@base64.decode(s)) catch { _ => None }
        _ => None
      }
      let gzip_bytes : Bytes? = match map.get("gz") {
        Some(String(s)) => Some(@base64.decode(s)) catch { _ => None }
        _ => None
      }
      Some(
        @vfs.EmbeddedAsset::EmbeddedAsset(
          path=clean_rel,
          bytes~,
          last_modified_secs?=mtime_secs,
          br_bytes?,
          gzip_bytes?,
        ),
      )
    }
    _ => None
  }
}
