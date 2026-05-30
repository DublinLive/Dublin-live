class AppConstants {
  AppConstants._();

  static const String appName = 'Dublin Live';

  // Dublin city centre
  static const double dublinLat = 53.3498;
  static const double dublinLng = -6.2603;
  static const double defaultZoom = 12.0;
  static const double maxZoom = 18.0;
  static const double minZoom = 8.0;

  // GTFS-RT refresh cadence — keep well under TFI's rate limit
  static const Duration gtfsRefreshInterval = Duration(seconds: 20);
  // Alerts poll is staggered 30s after vehicles to halve simultaneous requests
  static const Duration alertsInitialDelay = Duration(seconds: 30);

  // Transport for Ireland GTFS-RT base URL
  // Register for a free API key at https://developer.nationaltransport.ie
  static const String tfiBaseUrl = 'https://api.nationaltransport.ie/gtfsr/v2';
}
