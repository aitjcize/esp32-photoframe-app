import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// What runs now, for tests to wait for however slow the machine is
@visibleForTesting
final Set<Object> backgroundWork = {};

/// Does [work] off the UI thread.
Future<T> inBackground<T>(T Function() work) async {
  final running = Object();
  backgroundWork.add(running);
  try {
    return await Isolate.run(work);
  } finally {
    backgroundWork.remove(running);
  }
}
