class BusStop {
  final String id;
  final String name;
  final double lat;
  final double lng;
  final List<String> routes;

  const BusStop({
    required this.id,
    required this.name,
    required this.lat,
    required this.lng,
    required this.routes,
  });
}
