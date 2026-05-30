import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Holds the TFI routeId currently being watched on the live map.
/// When non-null, the map shows only vehicles for that route.
/// Set by the Saved screen's "Track on Map" button; cleared by the
/// map's dismiss chip.
final mapRouteFilterProvider = StateProvider<String?>((ref) => null);
