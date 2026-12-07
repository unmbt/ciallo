# Changelog

## 0.3.0

- Initial release of `unmbt/ciallo-ssr-qjs` with Native QuickJS-NG WinterTC SSR engine (`Pool[QjsWorker]` exclusive lease pool, `AsyncLocalStorage`, concurrent `TaskGroup` fetch pump, streaming `Body::stream_with_cleanup` lease reclamation, dual-layer CPU/wall timeouts and OOM self-healing) and `unmbt/ciallo-ssr-qjs/pack` + `cmd/ciallo-qjs-pack` deterministic bytecode & precompressed asset packer.
