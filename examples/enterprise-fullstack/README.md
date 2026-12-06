# Enterprise Fullstack Reference (`examples/enterprise-fullstack`)

Flagship reference template combining the full `unmbt/ciallo` stack:

- `#ciallo.schema` + `*_typed` routes with automatic RFC 9457 `422` validation and Track 2 `#ciallo.sensitive` response redaction
- Real `SqliteDriver` + `unmbt/ciallo-orm` (`insert_returning`, transactions, and `@orm_testing.with_rollback_db` single-connection `SAVEPOINT` HTTP test isolation)
- `App::mount`, zero-overhead `AroundHook`, and first-class `App::ws` tested via `TestClient::ws`
- `SessionBundle` encrypted cookies, `ActuatorBundle` (`/healthz`, `/readyz`, `/metrics`), and `OtelBundle`
- `McpServer::from_app` mounted on `/mcp`
- `SsrBundle` HTML shell fallback
