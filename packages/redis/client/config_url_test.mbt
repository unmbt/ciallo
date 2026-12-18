///|
test "TASK-04: RedisConfig::from_url parses IPv4, IPv6, TLS, percent-encoded credentials, and db index" {
  let basic = @client.RedisConfig::from_url("redis://127.0.0.1")
  assert_eq(basic.host, "127.0.0.1")
  assert_eq(basic.port, 6379)
  assert_eq(basic.username, None)
  assert_eq(basic.password, None)
  assert_eq(basic.db, 0)
  assert_eq(basic.protocol_version, 2)
  assert_false(basic.tls)

  let pass_only = @client.RedisConfig::from_url(
    "rediss://:p%40ss%3A%2F%23word@cache.example.com:6380/3",
  )
  assert_eq(pass_only.host, "cache.example.com")
  assert_eq(pass_only.port, 6380)
  assert_eq(pass_only.username, None)
  assert_eq(pass_only.password, Some("p@ss:/#word"))
  assert_eq(pass_only.db, 3)
  assert_eq(pass_only.protocol_version, 2)
  assert_true(pass_only.tls)

  let acl = @client.RedisConfig::from_url(
    "redis://app%2Buser:s3cr3t%21@redis.local:6379/15?timeout=5",
  )
  assert_eq(acl.username, Some("app+user"))
  assert_eq(acl.password, Some("s3cr3t!"))
  assert_eq(acl.db, 15)

  let ipv6 = @client.RedisConfig::from_url("redis://default:pw@[::1]:6381/1")
  assert_eq(ipv6.host, "::1")
  assert_eq(ipv6.port, 6381)
  assert_eq(ipv6.username, Some("default"))
  assert_eq(ipv6.password, Some("pw"))
  assert_eq(ipv6.db, 1)

  let ipv6_default_port = @client.RedisConfig::from_url("rediss://[fe80::1]/")
  assert_eq(ipv6_default_port.host, "fe80::1")
  assert_eq(ipv6_default_port.port, 6379)
  assert_eq(ipv6_default_port.db, 0)
  assert_true(ipv6_default_port.tls)
}

///|
test "TASK-04: RedisConfig::from_url rejects invalid scheme, host, port, IPv6, credentials, and db" {
  let invalid : Array[String] = [
    "http://127.0.0.1:6379", "redis://", "redis://:6379", "redis://127.0.0.1:", "redis://127.0.0.1:0",
    "redis://127.0.0.1:70000", "redis://127.0.0.1:abc", "redis://[::1:6379", "redis://[::1]extra:6379",
    "redis://::1:6379", "redis://user:%ZZ@127.0.0.1:6379", "redis://127.0.0.1:6379/-1",
    "redis://127.0.0.1:6379/abc", "redis://127.0.0.1:6379/0/1",
  ]
  for url in invalid {
    let mut rejected = false
    ignore(@client.RedisConfig::from_url(url)) catch {
      @codec.DataError::ConnectionFailed(_) => rejected = true
      _ => ()
    }
    assert_true(rejected)
  }
}
