import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/trip_update.dart';
import '../services/notification_service.dart';

const _kKey = 'notif_routes';

/// Set of route display-labels that have delay notifications enabled.
final notificationPrefsProvider =
    StateNotifierProvider<NotificationPrefsNotifier, Set<String>>(
  (ref) => NotificationPrefsNotifier(),
);

class NotificationPrefsNotifier extends StateNotifier<Set<String>> {
  NotificationPrefsNotifier() : super(const {}) {
    _load();
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    state = (prefs.getStringList(_kKey) ?? []).toSet();
  }

  Future<void> toggle(String label) async {
    final next = {...state};
    if (!next.remove(label)) {
      // Enabling — request permission first
      await NotificationService.instance.requestPermission();
      next.add(label);
    } else {
      await NotificationService.instance.cancelAlert(label);
    }
    state = next;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kKey, state.toList());
  }

  bool isEnabled(String label) => state.contains(label);
}

/// Called by alerts_provider on each refresh to fire/cancel notifications.
void handleAlertNotifications(
  List<RouteAlert> alerts,
  Set<String> enabledLabels,
  Set<String> alreadyNotified,
) {
  for (final alert in alerts) {
    final label = alert.displayLabel;
    if (!enabledLabels.contains(label)) continue;

    if (alert.level != AlertLevel.onTime) {
      if (!alreadyNotified.contains(label)) {
        NotificationService.instance.showDelayAlert(alert);
        alreadyNotified.add(label);
      }
    } else {
      // Delay cleared — cancel notification and reset so it can fire again later
      if (alreadyNotified.contains(label)) {
        NotificationService.instance.cancelAlert(label);
        alreadyNotified.remove(label);
      }
    }
  }
}
