///|
fn install_shutdown_signals() -> Unit {
  @signal.set_global_cancellation_signals([
    @signal.Signal::SIGINT,
    @signal.Signal::SIGTERM,
  ])
}
