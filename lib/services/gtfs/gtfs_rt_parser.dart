import 'dart:convert';
import 'dart:typed_data';

import '../../models/vehicle_position.dart';

/// Minimal binary Protocol Buffer decoder for GTFS-RT vehicle positions.
class GtfsRtParser {
  static List<VehiclePosition> parse(Uint8List bytes) {
    try {
      return _Reader(bytes)._parseFeedMessage();
    } catch (_) {
      return [];
    }
  }
}

class _Reader {
  final Uint8List _b;
  int _pos = 0;

  _Reader(this._b);

  bool get _hasMore => _pos < _b.length;

  int _byte() {
    if (_pos >= _b.length) throw RangeError('EOF at $_pos/${_b.length}');
    return _b[_pos++];
  }

  int _varint() {
    int result = 0, shift = 0;
    while (true) {
      final b = _byte();
      result |= (b & 0x7F) << shift;
      if (b & 0x80 == 0) break;
      shift += 7;
      if (shift > 63) throw StateError('Varint too long');
    }
    return result;
  }

  Uint8List _lengthDelimited() {
    final len = _varint();
    if (len < 0 || _pos + len > _b.length) {
      throw RangeError('Length $len out of bounds (pos=$_pos, buf=${_b.length})');
    }
    final out = _b.sublist(_pos, _pos + len);
    _pos += len;
    return out;
  }

  double _float32() {
    if (_pos + 4 > _b.length) throw RangeError('Float32 out of bounds');
    final v = ByteData.sublistView(_b, _pos, _pos + 4).getFloat32(0, Endian.little);
    _pos += 4;
    return v;
  }

  String _string() => utf8.decode(_lengthDelimited(), allowMalformed: true);

  void _skip(int wireType) {
    switch (wireType) {
      case 0:
        _varint();
      case 1:
        if (_pos + 8 > _b.length) throw RangeError('64-bit OOB');
        _pos += 8;
      case 2:
        final len = _varint();
        if (_pos + len > _b.length) throw RangeError('LD skip OOB');
        _pos += len;
      case 5:
        if (_pos + 4 > _b.length) throw RangeError('32-bit OOB');
        _pos += 4;
      default:
        throw StateError('Unknown wire type $wireType');
    }
  }

  // ── FeedMessage ────────────────────────────────────────────────────────────

  List<VehiclePosition> _parseFeedMessage() {
    final vehicles = <VehiclePosition>[];
    while (_hasMore) {
      try {
        final tag = _varint();
        final field = tag >> 3;
        final wire = tag & 0x7;
        if (field == 2 && wire == 2) {
          // repeated FeedEntity entity = 2
          final entityBytes = _lengthDelimited();
          final v = _tryParseEntity(entityBytes);
          if (v != null) vehicles.add(v);
        } else {
          _skip(wire);
        }
      } catch (_) {
        break; // stop on any top-level parse error
      }
    }
    return vehicles;
  }

  VehiclePosition? _tryParseEntity(Uint8List bytes) {
    try {
      return _Reader(bytes)._parseEntity();
    } catch (_) {
      return null; // skip malformed entities
    }
  }

  // ── FeedEntity ─────────────────────────────────────────────────────────────

  VehiclePosition? _parseEntity() {
    String entityId = '';
    VehiclePosition? veh;
    while (_hasMore) {
      final tag = _varint();
      final field = tag >> 3;
      final wire = tag & 0x7;
      if (field == 1 && wire == 2) {
        entityId = _string();
      } else if (field == 4 && wire == 2) {
        veh = _Reader(_lengthDelimited())._parseVehiclePosition(entityId);
      } else {
        _skip(wire);
      }
    }
    return veh;
  }

  // ── VehiclePosition ────────────────────────────────────────────────────────

  VehiclePosition? _parseVehiclePosition(String entityId) {
    String routeId = '', tripId = '', vehicleId = '', vehicleLabel = '';
    double? lat, lng, bearing, speed;

    while (_hasMore) {
      final tag = _varint();
      final field = tag >> 3;
      final wire = tag & 0x7;
      switch (field) {
        case 1 when wire == 2:
          (routeId, tripId) = _Reader(_lengthDelimited())._parseTripDescriptor();
        case 2 when wire == 2:
          (lat, lng, bearing, speed) =
              _Reader(_lengthDelimited())._parsePosition();
        case 8 when wire == 2:
          (vehicleId, vehicleLabel) =
              _Reader(_lengthDelimited())._parseVehicleDescriptor();
        default:
          _skip(wire);
      }
    }

    if (lat == null || lng == null) return null;
    // Sanity check: Dublin area roughly ±1° from city centre
    if (lat < 51.0 || lat > 55.5 || lng < -11.0 || lng > -5.0) return null;

    return VehiclePosition(
      vehicleId: vehicleId.isNotEmpty ? vehicleId : entityId,
      vehicleLabel: vehicleLabel.isNotEmpty ? vehicleLabel : null,
      routeId: routeId,
      tripId: tripId.isNotEmpty ? tripId : null,
      latitude: lat,
      longitude: lng,
      bearing: bearing,
      speedMps: speed,
    );
  }

  // ── TripDescriptor ─────────────────────────────────────────────────────────

  (String routeId, String tripId) _parseTripDescriptor() {
    String routeId = '', tripId = '';
    while (_hasMore) {
      final tag = _varint();
      final field = tag >> 3;
      final wire = tag & 0x7;
      if (field == 1 && wire == 2) {
        tripId = _string();
      } else if (field == 5 && wire == 2) {
        routeId = _string();
      } else {
        _skip(wire);
      }
    }
    return (routeId, tripId);
  }

  // ── Position ───────────────────────────────────────────────────────────────

  (double lat, double lng, double? bearing, double? speed) _parsePosition() {
    double lat = 0, lng = 0;
    double? bearing, speed;
    while (_hasMore) {
      final tag = _varint();
      final field = tag >> 3;
      final wire = tag & 0x7;
      if (wire == 5) {
        final v = _float32();
        if (field == 1) lat = v;
        else if (field == 2) lng = v;
        else if (field == 3) bearing = v;
        else if (field == 4) speed = v;
      } else {
        _skip(wire);
      }
    }
    return (lat, lng, bearing, speed);
  }

  // ── VehicleDescriptor ──────────────────────────────────────────────────────

  (String id, String label) _parseVehicleDescriptor() {
    String id = '', label = '';
    while (_hasMore) {
      final tag = _varint();
      final field = tag >> 3;
      final wire = tag & 0x7;
      if (field == 1 && wire == 2) id = _string();
      else if (field == 2 && wire == 2) label = _string();
      else _skip(wire);
    }
    return (id, label);
  }
}
