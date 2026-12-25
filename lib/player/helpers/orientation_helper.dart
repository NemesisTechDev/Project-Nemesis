import 'dart:async';
import 'package:flutter/services.dart';

class OrientationHelper {
  OrientationHelper._();

  static StreamSubscription<DeviceOrientation>? _subscription;

  static void start(
      void Function(DeviceOrientation orientation) onChanged,
      ) {
    stop();

    _subscription =
        const EventChannel(
          'flutter/orientation',
        )
            .receiveBroadcastStream()
            .cast<DeviceOrientation>()
            .listen(onChanged);
  }

  static void stop() {
    _subscription?.cancel();
    _subscription = null;
  }
}