/// Mantiene despierto el computador mientras hay una sesión remota activa.
abstract interface class HostAwake {
  void acquire();
  void release();
}

HostAwake createHostAwake() => const _NoopHostAwake();

class _NoopHostAwake implements HostAwake {
  const _NoopHostAwake();
  @override
  void acquire() {}
  @override
  void release() {}
}
