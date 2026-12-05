///|
/// Warren development server environment configuration read from `@runtime.Env`.
#derive(Debug, Eq)
pub(all) struct WarrenConfig {
  mode : String?
  dist : String?
  client : String?
  is_dev : Bool
}

///|
pub extend WarrenConfig with Debug::{to_repr}

///|
fn is_warren_dev_mode(mode : String?) -> Bool {
  match mode {
    Some(raw) => {
      let normalized = raw.trim().to_lower()
      normalized == "development" || normalized == "dev"
    }
    None => false
  }
}

///|
fn has_ascii_control_char(s : String) -> Bool {
  for i in 0..<s.length() {
    let code = s.code_unit_at(i).to_int()
    if code <= 0x1F || code == 0x7F {
      return true
    }
  }
  false
}

///|
fn is_safe_warren_client_src(src : String) -> Bool {
  if src.is_empty() || has_ascii_control_char(src) {
    return false
  }
  // Allow origin-relative paths (`/foo/bar.js`) while blocking protocol-relative
  // `//evil.com` and backslash-prefixed `/\evil.com` bypasses.
  if src.has_prefix("/") {
    return !src.has_prefix("//") && !src.has_prefix("/\\")
  }
  // Otherwise require an explicit valid `http://` or `https://` URL.
  let lower = src.to_lower()
  if !lower.has_prefix("http://") && !lower.has_prefix("https://") {
    return false
  }
  let parsed = @url.Url::parse(src) catch { _ => return false }
  (parsed.scheme == "http" || parsed.scheme == "https") &&
  !parsed.host.is_empty()
}

///|
/// Reads `WARREN_MODE`, `WARREN_DIST`, and `WARREN_CLIENT` from `env`.
/// `is_dev` is `true` when `WARREN_MODE` is `"development"` or `"dev"` (case-insensitive).
pub fn WarrenConfig::from_env(env : @runtime.Env) -> WarrenConfig {
  let mode = env.get_var("WARREN_MODE")
  let dist = env.get_var("WARREN_DIST")
  let client = env.get_var("WARREN_CLIENT")
  let is_dev = is_warren_dev_mode(mode)
  { mode, dist, client, is_dev, }
}

///|
/// Returns `<script src="..." defer></script>` when `is_dev` is `true`
/// and `client` is a safe origin-relative path (`/...`, not `//...`) or
/// explicit `http://`/`https://` URL without ASCII control characters.
pub fn WarrenConfig::client_script(self : WarrenConfig) -> @html.Html? {
  guard self.is_dev else { return None }
  match self.client {
    Some(raw) => {
      let src = raw.trim().to_owned()
      if is_safe_warren_client_src(src) {
        Some(@html.script(src~, defer_=true, @html.nothing))
      } else {
        None
      }
    }
    None => None
  }
}
