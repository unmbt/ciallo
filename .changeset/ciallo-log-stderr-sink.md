---
"moonbit:unmbt/ciallo-log": minor
---

Add synchronous cross-target StderrSink and Logger::stderr() (Native C fwrite+fflush(stderr), JS console.error, Wasm safe no-op) to guarantee zero stdout pollution in MCP Stdio servers.
