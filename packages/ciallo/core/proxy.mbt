///|
/// Strategy controlling which forwarding headers are trusted when proxy trust is enabled.
#non_exhaustive
#derive(Debug, Eq)
pub(all) enum ProxyHeaderStrategy {
  /// Trust only `X-Forwarded-For` / `X-Forwarded-Proto` / `X-Forwarded-Host`
  /// (safe behind Nginx/ALB/Cloudflare proxies that do not strip client-sent `Forwarded`).
  XForwardedOnly
  /// Trust only RFC 7239 `Forwarded` header.
  ForwardedOnly
  /// Trust `Forwarded` first, falling back to `X-Forwarded-*` if `Forwarded` is absent.
  ForwardedThenXForwarded
}

///|
/// Shared reverse-proxy trust configuration reused across `ciallo-native` and `ciallo-js`
/// adapters (HTTP servers and Fetch/Worker handlers).
#derive(Debug, Eq)
pub(all) struct TrustProxyOptions {
  /// Whether forwarding headers from trusted peers are honored (default `false`).
  enabled : Bool
  /// Forwarding header parsing strategy (default `XForwardedOnly`).
  strategy : ProxyHeaderStrategy
  /// Trusted reverse-proxy peer CIDR/IP allowlist (empty trusts any peer when `enabled = true`).
  trusted_cidrs : Array[String]
  /// Number of trusted reverse-proxy hops counted right-to-left (default `1`).
  trusted_hops : Int32
  /// Optional highest-priority single-IP header (e.g. `"cf-connecting-ip"`, `"fly-client-ip"`, `"x-real-ip"`).
  real_ip_header : String?
}

///|
pub fn TrustProxyOptions::TrustProxyOptions(
  enabled~ : Bool = false,
  strategy~ : ProxyHeaderStrategy = ProxyHeaderStrategy::XForwardedOnly,
  trusted_cidrs~ : Array[String] = [],
  trusted_hops~ : Int32 = 1,
  real_ip_header? : String,
) -> TrustProxyOptions {
  {
    enabled,
    strategy,
    trusted_cidrs: trusted_cidrs.copy(),
    trusted_hops,
    real_ip_header,
  }
}
