/// Limits independent jobs without waiting for the slowest job in a batch.
/// A stopped worker never takes another item. Already-started jobs finish
/// normally so their callers can still use a shared response.
Future<void> runBounded<T>(
  Iterable<T> jobs, {
  required int concurrency,
  required Future<void> Function(T) run,
  bool Function()? isCurrent,
}) async {
  if (concurrency < 1) throw ArgumentError.value(concurrency, 'concurrency');
  final pending = jobs.iterator;
  Future<void> worker() async {
    while ((isCurrent?.call() ?? true) && pending.moveNext()) {
      await run(pending.current);
    }
  }

  await Future.wait(List.generate(concurrency, (_) => worker()));
}
