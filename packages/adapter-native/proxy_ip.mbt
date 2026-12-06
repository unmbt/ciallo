///|
/// Strategy controlling which forwarding headers are trusted when `trust_proxy = true`.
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
fn parse_ipv4_u32(s : String) -> UInt32? {
  let len = s.length()
  if len < 7 || len > 15 {
    return None
  }
  let mut part_count = 0
  let mut acc : UInt32 = 0U
  let mut idx = 0
  while idx < len {
    let start = idx
    let mut val = 0
    let mut digits = 0
    while idx < len {
      let cu = s.code_unit_at(idx)
      if cu == '.' {
        break
      }
      if cu < '0' || cu > '9' {
        return None
      }
      val = val * 10 + (cu.to_int() - 48)
      digits += 1
      if digits > 3 || val > 255 {
        return None
      }
      idx += 1
    }
    if digits == 0 {
      return None
    }
    // Reject leading zeros (e.g. "01" or "00") to prevent octal/parser confusion
    if digits > 1 && s.code_unit_at(start) == '0' {
      return None
    }
    acc = (acc << 8) | val.reinterpret_as_uint()
    part_count += 1
    if idx < len {
      if part_count >= 4 {
        return None
      }
      idx += 1
      if idx == len {
        return None
      }
    }
  }
  if part_count == 4 {
    Some(acc)
  } else {
    None
  }
}

///|
fn parse_hex_group_u16(s : StringView) -> Int32? {
  let len = s.length()
  if len == 0 || len > 4 {
    return None
  }
  let mut val = 0
  for i in 0..<len {
    let cu = s.code_unit_at(i).to_int()
    let digit = if cu >= 48 && cu <= 57 {
      cu - 48
    } else if cu >= 97 && cu <= 102 {
      cu - 87
    } else if cu >= 65 && cu <= 70 {
      cu - 55
    } else {
      return None
    }
    val = (val << 4) | digit
  }
  Some(val)
}

///|
fn parse_ipv6_half(
  part : StringView,
  allow_ipv4~ : Bool = true,
) -> Array[Int32]? {
  if part.is_empty() {
    return Some([])
  }
  let out : Array[Int32] = []
  let len = part.length()
  let mut start = 0
  for i in 0..<=len {
    if i == len || part.code_unit_at(i) == ':' {
      let seg = part[start:i]
      if allow_ipv4 && i == len && seg.contains(".") {
        match parse_ipv4_u32(seg.to_owned()) {
          Some(v4) => {
            out.push(((v4 >> 16) & 0xFFFFU).reinterpret_as_int())
            out.push((v4 & 0xFFFFU).reinterpret_as_int())
          }
          None => return None
        }
      } else {
        match parse_hex_group_u16(seg) {
          Some(g) => out.push(g)
          None => return None
        }
      }
      start = i + 1
    }
  }
  Some(out)
}

///|
fn is_valid_ipv6_zone_id(zone : StringView) -> Bool {
  if zone.is_empty() || zone.length() > 16 {
    return false
  }
  for i in 0..<zone.length() {
    let cu = zone.code_unit_at(i).to_int()
    let ok = (cu >= 48 && cu <= 57) ||
      (cu >= 65 && cu <= 90) ||
      (cu >= 97 && cu <= 122) ||
      cu == 45 ||
      cu == 46 ||
      cu == 95
    if !ok {
      return false
    }
  }
  true
}

///|
fn parse_ipv6_bytes(
  raw : String,
  allow_zone~ : Bool = false,
) -> FixedArray[Byte]? {
  let s = match raw.find("%") {
    Some(z) => {
      if !allow_zone {
        return None
      }
      let zone = raw[z + 1:]
      if !is_valid_ipv6_zone_id(zone) {
        return None
      }
      raw[:z].to_owned()
    }
    None => raw
  }
  if s.length() < 2 || s.length() > 45 || !s.contains(":") {
    return None
  }
  let groups : Array[Int32] = []
  match s.find("::") {
    Some(dc) => {
      let right_str = s[dc + 2:]
      // Only a single '::' compression is valid in IPv6
      if right_str.contains("::") {
        return None
      }
      let left = match parse_ipv6_half(s[:dc], allow_ipv4=false) {
        Some(v) => v
        None => return None
      }
      let right = match parse_ipv6_half(right_str, allow_ipv4=true) {
        Some(v) => v
        None => return None
      }
      let total = left.length() + right.length()
      if total >= 8 {
        return None
      }
      for g in left {
        groups.push(g)
      }
      for _ in 0..<(8 - total) {
        groups.push(0)
      }
      for g in right {
        groups.push(g)
      }
    }
    None =>
      match parse_ipv6_half(s[:]) {
        Some(gs) => {
          if gs.length() != 8 {
            return None
          }
          for g in gs {
            groups.push(g)
          }
        }
        None => return None
      }
  }
  if groups.length() != 8 {
    return None
  }
  let out = FixedArray::make(16, b'\x00')
  for i in 0..<8 {
    out[i * 2] = ((groups[i] >> 8) & 0xFF).to_byte()
    out[i * 2 + 1] = (groups[i] & 0xFF).to_byte()
  }
  Some(out)
}

///|
fn extract_ipv4_from_ipv6_mapped(b : FixedArray[Byte]) -> UInt32? {
  for i in 0..<10 {
    if b[i] != b'\x00' {
      return None
    }
  }
  if b[10] != b'\xff' || b[11] != b'\xff' {
    return None
  }
  Some(
    (b[12].to_uint() << 24) |
    (b[13].to_uint() << 16) |
    (b[14].to_uint() << 8) |
    b[15].to_uint(),
  )
}

///|
fn is_valid_ip_literal(s : String) -> Bool {
  parse_ipv4_u32(s) is Some(_) || parse_ipv6_bytes(s) is Some(_)
}

///|
fn parse_non_neg_prefix(s : String) -> Int32? {
  if s.is_empty() || s.length() > 3 {
    return None
  }
  let mut val = 0
  for i in 0..<s.length() {
    let cu = s.code_unit_at(i)
    if cu < '0' || cu > '9' {
      return None
    }
    val = val * 10 + (cu.to_int() - 48)
  }
  Some(val)
}

///|
fn match_ipv4_cidr(ip : UInt32, net : UInt32, prefix : Int32) -> Bool {
  if prefix < 0 || prefix > 32 {
    return false
  }
  if prefix == 0 {
    return true
  }
  let shift = 32 - prefix
  ip >> shift == net >> shift
}

///|
fn match_ipv6_cidr(
  ip : FixedArray[Byte],
  net : FixedArray[Byte],
  prefix : Int32,
) -> Bool {
  if prefix < 0 || prefix > 128 {
    return false
  }
  let full_bytes = prefix / 8
  let rem_bits = prefix % 8
  for i in 0..<full_bytes {
    if ip[i] != net[i] {
      return false
    }
  }
  if rem_bits > 0 {
    let mask = (0xFF << (8 - rem_bits)) & 0xFF
    if (ip[full_bytes].to_int() & mask) != (net[full_bytes].to_int() & mask) {
      return false
    }
  }
  true
}

///|
fn ipv4_to_ipv6_mapped(ip4 : UInt32) -> FixedArray[Byte] {
  let out = FixedArray::make(16, b'\x00')
  out[10] = b'\xff'
  out[11] = b'\xff'
  out[12] = ((ip4 >> 24) & 0xFFU).to_byte()
  out[13] = ((ip4 >> 16) & 0xFFU).to_byte()
  out[14] = ((ip4 >> 8) & 0xFFU).to_byte()
  out[15] = (ip4 & 0xFFU).to_byte()
  out
}

///|
fn is_ip_in_cidr(ip_str : String, cidr_raw : String) -> Bool {
  let cidr = cidr_raw.trim().to_owned()
  if cidr.is_empty() {
    return false
  }
  let (net_str, prefix_opt) : (String, Int32?) = match cidr.find("/") {
    Some(slash) =>
      match parse_non_neg_prefix(cidr[slash + 1:].trim().to_owned()) {
        Some(p) => (cidr[:slash].trim().to_owned(), Some(p))
        None => return false
      }
    None => (cidr, None)
  }
  match parse_ipv4_u32(net_str) {
    Some(net4) => {
      let prefix = prefix_opt.unwrap_or(32)
      match parse_ipv4_u32(ip_str) {
        Some(ip4) => match_ipv4_cidr(ip4, net4, prefix)
        None =>
          match parse_ipv6_bytes(ip_str, allow_zone=true) {
            Some(ip6) =>
              match extract_ipv4_from_ipv6_mapped(ip6) {
                Some(ip4) => match_ipv4_cidr(ip4, net4, prefix)
                None => false
              }
            None => false
          }
      }
    }
    None =>
      match parse_ipv6_bytes(net_str) {
        Some(net6) => {
          let prefix = prefix_opt.unwrap_or(128)
          match parse_ipv6_bytes(ip_str, allow_zone=true) {
            Some(ip6) => match_ipv6_cidr(ip6, net6, prefix)
            None =>
              match parse_ipv4_u32(ip_str) {
                Some(ip4) =>
                  match_ipv6_cidr(ipv4_to_ipv6_mapped(ip4), net6, prefix)
                None => false
              }
          }
        }
        None => false
      }
  }
}

///|
fn is_trusted_proxy_peer(
  socket_ip : String,
  trusted_proxy_cidrs : Array[String],
) -> Bool {
  if trusted_proxy_cidrs.is_empty() {
    return true
  }
  for cidr in trusted_proxy_cidrs {
    if is_ip_in_cidr(socket_ip, cidr) {
      return true
    }
  }
  false
}
