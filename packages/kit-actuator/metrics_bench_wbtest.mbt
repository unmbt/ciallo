///|
test "bench MetricsRegistry::record_trace hot path" (b : @bench.T) {
  let reg = MetricsRegistry::MetricsRegistry()
  let summary : @core.TraceSummary = {
    meth: @http.Method::Get,
    path: "/api/v1/users/42",
    pattern: Some("/api/v1/users/:id"),
    status: 200,
    total_micros: 1_250L,
    events: [
      {
        phase: @core.LifecyclePhase::Request,
        start_micros: 0L,
        end_micros: 50L,
        duration_micros: 50L,
      },
      {
        phase: @core.LifecyclePhase::Handle,
        start_micros: 50L,
        end_micros: 1_100L,
        duration_micros: 1_050L,
      },
      {
        phase: @core.LifecyclePhase::MapResponse,
        start_micros: 1_100L,
        end_micros: 1_250L,
        duration_micros: 150L,
      },
    ],
  }
  // Warm series once so benchmark measures steady-state hot path
  reg.record_trace(summary)
  b.bench(name="actuator::MetricsRegistry::record_trace/hot", () => {
    reg.record_trace(summary)
  })
}
