import 'dart:convert';
import 'dart:typed_data';

import '../../models/trip_update.dart';

/// Minimal binary Protocol Buffer decoder for GTFS-RT TripUpdates.
class GtfsRtTripParser {
  static List<TripUpdate> parse(Uint8List bytes) {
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

  List<TripUpdate> _parseFeedMessage() {
    final updates = <TripUpdate>[];
    while (_hasMore) {
      try {
        final tag = _varint();
        final field = tag >> 3;
        final wire = tag & 0x7;
        if (field == 2 && wire == 2) {
          // repeated FeedEntity entity = 2
          final entityBytes = _lengthDelimited();
          final u = _tryParseEntity(entityBytes);
          if (u != null) updates.add(u);
        } else {
          _skip(wire);
        }
      } catch (_) {
        break;
      }
    }
    return updates;
  }

  TripUpdate? _tryParseEntity(Uint8List bytes) {
    try {
      return _Reader(bytes)._parseEntity();
    } catch (_) {
      return null;
    }
  }

  // ── FeedEntity ─────────────────────────────────────────────────────────────

  TripUpdate? _parseEntity() {
    while (_hasMore) {
      final tag = _varint();
      final field = tag >> 3;
      final wire = tag & 0x7;
      if (field == 3 && wire == 2) {
        // field 3 = trip_update (FeedEntity)
        return _Reader(_lengthDelimited())._parseTripUpdate();
      } else {
        _skip(wire);
      }
    }
    return null;
  }

  // ── TripUpdate ─────────────────────────────────────────────────────────────

  TripUpdate? _parseTripUpdate() {
    String routeId = '', tripId = '';
    int delay = 0;

    while (_hasMore) {
      final tag = _varint();
      final field = tag >> 3;
      final wire = tag & 0x7;
      if (field == 1 && wire == 2) {
        (routeId, tripId) = _parseTripDescriptor();
      } else if (field == 5 && wire == 0) {
        // int32 delay — protobuf encodes negatives as sign-extended 10-byte varint
        final raw = _varint();
        // Convert to signed: large values indicate negative (sign-extended int32)
        delay = (raw > 0x7FFFFFFF && raw <= 0xFFFFFFFF)
            ? raw - 0x100000000
            : raw;
        // Dart native 64-bit: negative values from 10-byte varint are already negative
        if (delay < -7200 || delay > 7200) delay = 0; // sanity clamp
      } else {
        _skip(wire);
      }
    }

    if (routeId.isEmpty) return null;
    return TripUpdate(routeId: routeId, tripId: tripId, delaySeconds: delay);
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
}
