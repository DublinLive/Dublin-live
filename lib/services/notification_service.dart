import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../models/trip_update.dart';

class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  final _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;

  static const _channelId = 'dublin_live_alerts';
  static const _channelName = 'Route Delay Alerts';
  static const _channelDesc = 'Notifies when a starred route is delayed';

  Future<void> initialize() async {
    const android = AndroidInitializationSettings('@mipmap/ic_launcher');
    const ios = DarwinInitializationSettings(
      requestAlertPermission: false,
      requestBadgePermission: false,
      requestSoundPermission: false,
    );
    await _plugin.initialize(
      const InitializationSettings(android: android, iOS: ios),
    );
    _ready = true;
  }

  Future<bool> requestPermission() async {
    final android = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();
    final ios = _plugin.resolvePlatformSpecificImplementation<
        IOSFlutterLocalNotificationsPlugin>();

    if (android != null) {
      return await android.requestNotificationsPermission() ?? false;
    }
    if (ios != null) {
      return await ios.requestPermissions(
            alert: true,
            badge: true,
            sound: true,
          ) ??
          false;
    }
    return false;
  }

  Future<void> showDelayAlert(RouteAlert alert) async {
    if (!_ready) return;

    final label = alert.displayLabel;
    final delay = alert.maxDelayLabel;

    const androidDetails = AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDesc,
      importance: Importance.high,
      priority: Priority.high,
      icon: '@mipmap/ic_launcher',
    );
    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentSound: true,
    );

    await _plugin.show(
      label.hashCode,
      '$label — Running Late',
      '${alert.affectedTrips} trip${alert.affectedTrips != 1 ? 's' : ''} delayed by $delay',
      const NotificationDetails(android: androidDetails, iOS: iosDetails),
    );
  }

  Future<void> cancelAlert(String routeLabel) async {
    await _plugin.cancel(routeLabel.hashCode);
  }

  Future<void> showArrivalAlert({
    required String routeLabel,
    required String stopName,
  }) async {
    if (!_ready) return;
    const androidDetails = AndroidNotificationDetails(
      _channelId,
      _channelName,
      channelDescription: _channelDesc,
      importance: Importance.max,
      priority: Priority.max,
      icon: '@mipmap/ic_launcher',
    );
    const iosDetails = DarwinNotificationDetails(
      presentAlert: true,
      presentSound: true,
    );
    await _plugin.show(
      ('arrival_$routeLabel').hashCode.abs(),
      '$routeLabel is approaching!',
      'Bus arriving at $stopName — get ready to board!',
      const NotificationDetails(android: androidDetails, iOS: iosDetails),
    );
  }
}
