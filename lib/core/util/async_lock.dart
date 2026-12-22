/// Runs async jobs strictly one after another, in the order they were submitted. A failing job
/// doesn't stop the ones behind it.
class AsyncLock {
  Future<void> _tail = Future<void>.value();

  Future<T> run<T>(Future<T> Function() job) {
    final result = _tail.then((_) => job());
    _tail = result.then<void>((_) {}, onError: (_) {});
    return result;
  }
}
