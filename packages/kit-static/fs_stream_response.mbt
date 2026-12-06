///|
priv struct FsFileStat {
  real_path : String
  size : Int64
  mtime_secs : Int64
  mtime_subsec : Int64
}

///|
fn make_fs_etag(stat : FsFileStat, encoding : String?) -> String {
  match encoding {
    Some(enc) =>
      "\"fs-\{stat.size}-\{stat.mtime_secs}-\{stat.mtime_subsec}-\{enc}\""
    None => "\"fs-\{stat.size}-\{stat.mtime_secs}-\{stat.mtime_subsec}\""
  }
}

///|
/// Shared RFC 9110 `stat`-first static file response builder for `FsAssetSource`:
/// resolves `304 Not Modified`, `416 Range Not Satisfiable`, and `HEAD` with ZERO file reads,
/// and invokes `open_stream(real_path, range_start, range_len)` only when body bytes are required.
async fn build_fs_stream_response(
  req : @http.Request,
  clean_rel : String,
  main_stat : FsFileStat,
  br_stat : FsFileStat?,
  gz_stat : FsFileStat?,
  default_cache_control~ : String?,
  immutable_prefixes~ : Array[String],
  precompressed~ : Bool,
  open_stream~ : async (String, Int64, Int64) -> @http.Body?,
) -> @http.Response? {
  let is_head = req.meth == @http.Method::Head
  let headers = @http.Headers::Headers()
  headers.set("content-type", @vfs.mime_for_path(clean_rel[:]))
  headers.set("accept-ranges", "bytes")

  if @vfs.is_immutable_asset_path(clean_rel[:], immutable_prefixes) {
    headers.set("cache-control", "public, max-age=31536000, immutable")
  } else {
    match default_cache_control {
      Some(cc) => headers.set("cache-control", cc)
      None => ()
    }
  }

  let has_range = req.headers.get("range") is Some(_)
  let has_br = precompressed && br_stat is Some(_)
  let has_gz = precompressed && gz_stat is Some(_)
  if has_br || has_gz {
    headers.append_vary("Accept-Encoding")
  }

  let chosen_enc : String? = if !has_range && (has_br || has_gz) {
    match req.headers.get("accept-encoding") {
      Some(ae) =>
        @vfs.choose_precompressed_encoding(ae[:], has_br~, has_gzip=has_gz)
      None => None
    }
  } else {
    None
  }

  let selected_stat = match chosen_enc {
    Some("br") => br_stat.unwrap_or(main_stat)
    Some("gzip") => gz_stat.unwrap_or(main_stat)
    _ => main_stat
  }
  match chosen_enc {
    Some(enc) => headers.set("content-encoding", enc)
    None => ()
  }

  let lm_secs = Some(selected_stat.mtime_secs)
  headers.set("last-modified", @vfs.format_http_date(selected_stat.mtime_secs))

  let effective_etag = make_fs_etag(selected_stat, chosen_enc)
  headers.set("etag", effective_etag)

  // RFC 9110 §13.2.2: If-None-Match takes precedence over If-Modified-Since (zero file read!)
  match req.headers.get("if-none-match") {
    Some(inm) =>
      if @vfs.if_none_match_matches(inm[:], effective_etag[:]) {
        return Some(
          @http.Response::Response(
            status=304,
            headers~,
            body=@http.Body::Empty,
            normalized=true,
          ),
        )
      }
    None =>
      match req.headers.get("if-modified-since") {
        Some(ims) =>
          match @vfs.parse_http_date(ims[:]) {
            Some(ims_secs) if selected_stat.mtime_secs <= ims_secs =>
              return Some(
                @http.Response::Response(
                  status=304,
                  headers~,
                  body=@http.Body::Empty,
                  normalized=true,
                ),
              )
            _ => ()
          }
        None => ()
      }
  }

  let total_len = selected_stat.size

  // RFC 9110 §14.2 Range + §13.1.5 If-Range
  let mut status = 200
  let mut range_start = 0L
  let mut range_len = total_len
  match req.headers.get("range") {
    Some(range_hdr) => {
      let range_allowed = match req.headers.get("if-range") {
        Some(ir) => @vfs.if_range_matches(ir[:], effective_etag[:], lm_secs)
        None => true
      }
      if range_allowed {
        match @vfs.parse_single_byte_range(range_hdr[:], total_len) {
          Valid(r) => {
            status = 206
            range_start = r.start
            range_len = r.end - r.start + 1L
            headers.set(
              "content-range",
              "bytes \{r.start}-\{r.end}/\{total_len}",
            )
          }
          Unsatisfiable => {
            headers.set("content-range", "bytes */\{total_len}")
            headers.set("content-length", "0")
            return Some(
              @http.Response::Response(
                status=416,
                headers~,
                body=@http.Body::Empty,
                normalized=true,
              ),
            )
          }
          Invalid => ()
        }
      }
    }
    None => ()
  }

  headers.set("content-length", range_len.to_string())
  if is_head || range_len <= 0L {
    return Some(
      @http.Response::Response(
        status~,
        headers~,
        body=@http.Body::Empty,
        normalized=true,
      ),
    )
  }
  match open_stream(selected_stat.real_path, range_start, range_len) {
    Some(body) =>
      Some(@http.Response::Response(status~, headers~, body~, normalized=true))
    None => None
  }
}
