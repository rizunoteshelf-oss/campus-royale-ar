import 'dart:math' as math;

class GeoCoord {
  const GeoCoord(this.lat, this.lng);

  final double lat;
  final double lng;

  Map<String, dynamic> toJson() => {'lat': lat, 'lng': lng};

  factory GeoCoord.fromJson(Map<String, dynamic> json) => GeoCoord(
        (json['lat'] as num).toDouble(),
        (json['lng'] as num).toDouble(),
      );

  @override
  String toString() => '(${lat.toStringAsFixed(5)}, ${lng.toStringAsFixed(5)})';
}

class GeoMath {
  static const double earthRadiusMeters = 6371000.0;

  static double _degToRad(double deg) => deg * math.pi / 180.0;
  static double _radToDeg(double rad) => rad * 180.0 / math.pi;

  /// Great-circle distance in meters using the Haversine formula.
  static double haversineMeters(GeoCoord a, GeoCoord b) {
    final dLat = _degToRad(b.lat - a.lat);
    final dLng = _degToRad(b.lng - a.lng);
    final lat1 = _degToRad(a.lat);
    final lat2 = _degToRad(b.lat);

    final sinLat = math.sin(dLat / 2);
    final sinLng = math.sin(dLng / 2);
    final h = sinLat * sinLat +
        math.cos(lat1) * math.cos(lat2) * sinLng * sinLng;
    return 2 * earthRadiusMeters * math.asin(math.min(1.0, math.sqrt(h)));
  }

  /// Initial compass bearing (0..360 deg, 0=North, 90=East) from [from] to [to].
  static double initialBearingDeg(GeoCoord from, GeoCoord to) {
    final lat1 = _degToRad(from.lat);
    final lat2 = _degToRad(to.lat);
    final dLng = _degToRad(to.lng - from.lng);

    final y = math.sin(dLng) * math.cos(lat2);
    final x = math.cos(lat1) * math.sin(lat2) -
        math.sin(lat1) * math.cos(lat2) * math.cos(dLng);
    final deg = _radToDeg(math.atan2(y, x));
    return (deg + 360.0) % 360.0;
  }

  /// Shortest signed angular delta in (-180, +180].
  static double wrapAngleDeltaDeg(double targetDeg, double referenceDeg) {
    var diff = (targetDeg - referenceDeg + 540.0) % 360.0 - 180.0;
    if (diff == -180.0) diff = 180.0;
    return diff;
  }

  /// Move [origin] by [distanceMeters] along [bearingDeg].
  static GeoCoord offsetMeters(
    GeoCoord origin,
    double distanceMeters,
    double bearingDeg,
  ) {
    final angDist = distanceMeters / earthRadiusMeters;
    final brng = _degToRad(bearingDeg);
    final lat1 = _degToRad(origin.lat);
    final lng1 = _degToRad(origin.lng);

    final lat2 = math.asin(
      math.sin(lat1) * math.cos(angDist) +
          math.cos(lat1) * math.sin(angDist) * math.cos(brng),
    );
    final lng2 = lng1 +
        math.atan2(
          math.sin(brng) * math.sin(angDist) * math.cos(lat1),
          math.cos(angDist) - math.sin(lat1) * math.sin(lat2),
        );
    return GeoCoord(_radToDeg(lat2), _radToDeg(lng2));
  }

  /// Ray-casting point-in-polygon check for safety exclusion zones (roads/water).
  static bool isPointInPolygon(GeoCoord point, List<GeoCoord> polygon) {
    if (polygon.length < 3) return false;
    var inside = false;
    for (var i = 0, j = polygon.length - 1; i < polygon.length; j = i++) {
      final xi = polygon[i].lng;
      final yi = polygon[i].lat;
      final xj = polygon[j].lng;
      final yj = polygon[j].lat;

      final intersect = ((yi > point.lat) != (yj > point.lat)) &&
          (point.lng < (xj - xi) * (point.lat - yi) / ((yj - yi) + 1e-12) + xi);
      if (intersect) inside = !inside;
    }
    return inside;
  }

  /// Linearly interpolate between two coordinates.
  static GeoCoord lerp(GeoCoord a, GeoCoord b, double t) {
    final c = t.clamp(0.0, 1.0);
    return GeoCoord(a.lat + (b.lat - a.lat) * c, a.lng + (b.lng - a.lng) * c);
  }
}
