import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/constants/app_constants.dart';
import '../models/trip_update.dart';
import '../providers/notification_prefs_provider.dart';
import '../services/gtfs/gtfs_rt_alerts_service.dart';

final alertsProvider =
    AsyncNotifierProvider<AlertsNotifier, List<RouteAlert>>(
  AlertsNotifier.new,
);

class AlertsNotifier extends AsyncNotifier<List<RouteAlert>> {
  Timer? _timer;

  // Tracks which routes we've already notified so we don't spam
  final Set<String> _notified = {};

  @override
  Future<List<RouteAlert>> build() async {
    ref.onDispose(() => _timer?.cancel());
    _timer = Timer(AppConstants.alertsInitialDelay, () {
      refresh();
      _timer = Timer.periodic(AppConstants.gtfsRefreshInterval, (_) => refresh());
    });
    return GtfsRtAlertsService.instance.fetchRouteAlerts();
  }

  Future<void> refresh() async {
    final previous = state;
    state = await AsyncValue.guard(
      () => GtfsRtAlertsService.instance.fetchRouteAlerts(),
    );
    if (state.hasError && previous.hasValue) {
      state = previous;
      return;
    }

    // Fire / cancel local notifications for starred routes that have toggles on
    final alerts = state.valueOrNull;
    if (alerts == null) return;
    final enabledLabels = ref.read(notificationPrefsProvider);
    handleAlertNotifications(alerts, enabledLabels, _notified);
  }
}
