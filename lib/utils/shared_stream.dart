import 'dart:async';

/// Wraps a source stream (typically a Firestore listener) so that any number
/// of widgets can listen to it while only ONE underlying subscription exists.
///
/// • The source is subscribed when the first listener arrives and cancelled
///   when the last one leaves, so nothing leaks after logout / dispose.
/// • New listeners immediately receive the latest value, so a widget that
///   mounts later doesn't wait for (or pay for) a fresh query.
/// • [stream] is a stable instance — safe to pass to a StreamBuilder from
///   `build()` without causing re-subscription on every rebuild.
class SharedStream<T> {
  SharedStream(this._source);

  final Stream<T> Function() _source;
  final Set<MultiStreamController<T>> _listeners = {};
  StreamSubscription<T>? _sub;
  T? _latest;
  bool _hasLatest = false;

  T? get latest => _hasLatest ? _latest : null;
  bool get hasValue => _hasLatest;

  late final Stream<T> stream = Stream<T>.multi((controller) {
    if (_hasLatest) controller.add(_latest as T);
    _listeners.add(controller);
    _sub ??= _source().listen(
      (value) {
        _latest = value;
        _hasLatest = true;
        for (final l in _listeners.toList()) {
          l.add(value);
        }
      },
      onError: (Object e, StackTrace st) {
        for (final l in _listeners.toList()) {
          l.addError(e, st);
        }
      },
    );
    _stopTimer?.cancel();
    controller.onCancel = () {
      _listeners.remove(controller);
      if (_listeners.isEmpty) {
        // Short grace period: a one-off `.first` or a widget that is quickly
        // replaced must not tear the Firestore listener down and start it
        // again (each restart can be billed as a fresh query).
        _stopTimer?.cancel();
        _stopTimer = Timer(_gracePeriod, () {
          if (_listeners.isEmpty) _stop();
        });
      }
    };
  });

  static const Duration _gracePeriod = Duration(seconds: 30);
  Timer? _stopTimer;

  /// Resolves with the current value, or waits for the first one.
  Future<T> get first async => _hasLatest ? _latest as T : stream.first;

  void _stop() {
    _sub?.cancel();
    _sub = null;
    _hasLatest = false;
    _latest = null;
  }

  void dispose() {
    _stopTimer?.cancel();
    for (final l in _listeners.toList()) {
      l.closeSync();
    }
    _listeners.clear();
    _stop();
  }
}
