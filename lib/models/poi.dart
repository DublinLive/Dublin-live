enum PoiType { grocery, fuel }

class Poi {
  final String id;
  final String name;
  final double lat;
  final double lng;
  final PoiType type;

  const Poi({
    required this.id,
    required this.name,
    required this.lat,
    required this.lng,
    required this.type,
  });
}
