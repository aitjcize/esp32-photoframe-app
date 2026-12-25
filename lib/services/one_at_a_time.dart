/// Runs what it is given in turn, for changes to something that is kept whole.
class OneAtATime {
  Future<void> _last = Future.value();

  Future<T> call<T>(Future<T> Function() action) {
    final done = _last.then((_) => action());
    _last = done.then<void>((_) {}, onError: (_) {});
    return done;
  }
}

/// Settings chosen but not saved yet, which show as if they were.
class Choices {
  final _all = <String, (Object value, Object change)>{};

  Map<String, Object> get values => _all.map((key, v) => MapEntry(key, v.$1));

  /// Returns what to call [done] with once they are saved, or are not.
  Object add(Map<String, Object> values) {
    final change = Object();
    values.forEach((key, value) => _all[key] = (value, change));
    return change;
  }

  /// Leaves those alone that were chosen again since.
  void done(Object change) => _all.removeWhere((_, v) => v.$2 == change);
}
