import 'dart:async';

import 'package:dio/dio.dart';

/// Providers are shared by multiple routes. Keep a request in its provider's
/// set and in the initiating route's set until the actual HTTP call ends.
/// A cancelled route also rejects later stages started by its async callbacks.
class RequestScope {
  RequestScope({CancelToken? parent}) {
    if (parent == null) return;
    if (parent.isCancelled) {
      cancel();
    } else {
      // One listener per explicitly provided parent, never one per request.
      unawaited(parent.whenCancel.then((_) => cancel()));
    }
  }

  static final _key = Object();
  static RequestScope? get _current => Zone.current[_key] as RequestScope?;
  static bool get currentCancelled => _current?._cancelled ?? false;
  final _active = <CancelToken>{};
  bool _cancelled = false;

  T run<T>(T Function() action) => runZoned(action, zoneValues: {_key: this});

  CancelToken acquire([CancelToken? existing]) {
    final token = existing ?? CancelToken();
    final route = _current;
    if (_cancelled || route?._cancelled == true) {
      if (!token.isCancelled) token.cancel('request expired');
      return token;
    }
    _active.add(token);
    route?._active.add(token);
    return token;
  }

  /// Release from the same async context as [acquire], including on failure.
  void release(CancelToken token) {
    _active.remove(token);
    _current?._active.remove(token);
  }

  void cancel([String reason = 'cancelled']) {
    if (_cancelled) return;
    _cancelled = true;
    for (final token in _active.toList(growable: false)) {
      if (!token.isCancelled) token.cancel(reason);
    }
    _active.clear();
  }
}
