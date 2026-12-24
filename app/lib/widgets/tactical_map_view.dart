import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart';

import '../core/game_engine.dart';
import '../core/geo_math.dart';
import '../core/models.dart';

/// Tactical map radar backed by $0 OpenStreetMap tiles with a dark radar filter.
/// Automatically re-centers once GPS locks on the player's real campus location.
class TacticalMapView extends StatefulWidget {
  const TacticalMapView({
    super.key,
    required this.engine,
    required this.isMiniMap,
    this.onTap,
  });

  final CampusRoyaleEngine engine;
  final bool isMiniMap;
  final VoidCallback? onTap;

  @override
  State<TacticalMapView> createState() => _TacticalMapViewState();
}

class _TacticalMapViewState extends State<TacticalMapView> {
  final MapController _mapCtrl = MapController();
  GeoCoord? _lastCentered;

  LatLng _toLatLng(GeoCoord c) => LatLng(c.lat, c.lng);

  @override
  void didUpdateWidget(covariant TacticalMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pos = widget.engine.localPlayer.position;
    final prev = _lastCentered;
    final movedM = prev == null ? double.infinity : GeoMath.haversineMeters(prev, pos);
    // Keep mini-map locked on player; in full map re-center only on large GPS jumps (> 40m).
    final threshold = widget.isMiniMap ? 4.0 : 40.0;
    if (movedM > threshold) {
      _lastCentered = pos;
      try {
        _mapCtrl.move(_toLatLng(pos), _mapCtrl.camera.zoom);
      } catch (_) {}
    }
  }

  List<LatLng> _headingCone(PlayerState p) {
    final pts = <LatLng>[_toLatLng(p.position)];
    final halfCone = p.weapon.baseConeDeg;
    const steps = 8;
    for (var i = 0; i <= steps; i++) {
      final angle = p.headingDeg - halfCone + (2 * halfCone * i / steps);
      pts.add(_toLatLng(GeoMath.offsetMeters(p.position, 48, angle)));
    }
    return pts;
  }

  @override
  Widget build(BuildContext context) {
    final engine = widget.engine;
    final isMiniMap = widget.isMiniMap;
    final self = engine.localPlayer;
    final zone = engine.zone;
    _lastCentered ??= self.position;

    final map = FlutterMap(
      mapController: _mapCtrl,
      options: MapOptions(
        initialCenter: _toLatLng(self.position),
        initialZoom: isMiniMap ? 16.4 : 17.0,
        interactionOptions: InteractionOptions(
          flags: isMiniMap ? InteractiveFlag.none : InteractiveFlag.all,
        ),
      ),
      children: [
        TileLayer(
          urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
          userAgentPackageName: 'com.campusroyale.app',
          tileBuilder: (context, tileWidget, tile) => ColorFiltered(
            // Dark tactical radar filter over free OpenStreetMap tiles (zero API key!).
            colorFilter: const ColorFilter.matrix(<double>[
              -0.78, 0, 0, 0, 210,
              0, -0.78, 0, 0, 218,
              0, 0, -0.70, 0, 230,
              0, 0, 0, 1, 0,
            ]),
            child: tileWidget,
          ),
        ),
        // Safety exclusion polygons (blocked roads/water).
        PolygonLayer(
          polygons: [
            for (final poly in engine.exclusionPolygons)
              Polygon(
                points: poly.points.map(_toLatLng).toList(),
                color: const Color(0xFFEF4444).withValues(alpha: 0.25),
                borderColor: const Color(0xFFEF4444),
                borderStrokeWidth: 2,
              ),
            // Player firing / compass bearing cone.
            Polygon(
              points: _headingCone(self),
              color: const Color(0xFF38BDF8).withValues(alpha: 0.22),
              borderColor: const Color(0xFF38BDF8).withValues(alpha: 0.7),
              borderStrokeWidth: 1.5,
            ),
          ],
        ),
        // Shrinking Blue Zone & White Next Safe Zone.
        CircleLayer(
          circles: [
            CircleMarker(
              point: _toLatLng(zone.center),
              radius: math.max(1.0, zone.currentRadiusM),
              useRadiusInMeter: true,
              color: const Color(0xFF3B82F6).withValues(alpha: 0.08),
              borderColor: const Color(0xFF3B82F6),
              borderStrokeWidth: 3,
            ),
            CircleMarker(
              point: _toLatLng(zone.nextCenter),
              radius: math.max(1.0, zone.nextRadiusM),
              useRadiusInMeter: true,
              color: Colors.transparent,
              borderColor: Colors.white.withValues(alpha: 0.85),
              borderStrokeWidth: 1.8,
            ),
          ],
        ),
        // Live tactical pings (gunfire, airdrop, squad callouts).
        MarkerLayer(
          markers: [
            for (final ping in engine.pings)
              Marker(
                point: _toLatLng(ping.position),
                width: 28,
                height: 28,
                child: Icon(
                  ping.type == PingType.airdrop
                      ? Icons.inventory_2
                      : ping.type == PingType.gunfire
                          ? Icons.bolt
                          : Icons.campaign,
                  size: 18,
                  color: ping.type == PingType.airdrop
                      ? const Color(0xFFFACC15)
                      : ping.type == PingType.gunfire
                          ? const Color(0xFFFB923C)
                          : const Color(0xFF22D3EE),
                ),
              ),
            // Loot crates & airdrops.
            for (final item in engine.loot.where((l) => !l.claimed))
              Marker(
                point: _toLatLng(item.position),
                width: 22,
                height: 22,
                child: Container(
                  decoration: BoxDecoration(
                    color: item.type == LootType.airdrop
                        ? const Color(0xFFDC2626)
                        : const Color(0xFF10B981),
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: item.type == LootType.airdrop
                          ? const Color(0xFFFACC15)
                          : Colors.white,
                      width: 1.5,
                    ),
                  ),
                  child: Icon(
                    item.type == LootType.airdrop
                        ? Icons.inventory_2
                        : Icons.add_box_outlined,
                    size: 12,
                    color: Colors.white,
                  ),
                ),
              ),
            // Players (self, squadmates, enemies).
            for (final p in engine.players.values
                .where((p) => p.status != PlayerStatus.eliminated))
              Marker(
                point: _toLatLng(p.position),
                width: isMiniMap ? 18 : 68,
                height: isMiniMap ? 18 : 34,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: p.id == self.id ? 14 : 12,
                      height: p.id == self.id ? 14 : 12,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: p.status == PlayerStatus.knocked
                            ? const Color(0xFFF59E0B)
                            : p.id == self.id
                                ? const Color(0xFF38BDF8)
                                : p.teamId == self.teamId
                                    ? const Color(0xFF34D399)
                                    : const Color(0xFFEF4444),
                        border: Border.all(color: Colors.white, width: 2),
                      ),
                    ),
                    if (!isMiniMap)
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                        decoration: BoxDecoration(
                          color: Colors.black87,
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          p.id == self.id ? 'YOU' : p.name.split(' ').first,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9,
                            fontWeight: FontWeight.w700,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ],
    );

    if (widget.onTap == null) return map;
    return GestureDetector(onTap: widget.onTap, child: map);
  }
}
