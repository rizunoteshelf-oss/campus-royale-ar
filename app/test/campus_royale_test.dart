import 'dart:ui';

import 'package:campus_royale/core/anti_cheat.dart';
import 'package:campus_royale/core/game_engine.dart';
import 'package:campus_royale/core/geo_math.dart';
import 'package:campus_royale/core/models.dart';
import 'package:campus_royale/services/person_detector_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const campusCenter = GeoCoord(22.5726, 88.3639);

  group('GeoMath', () {
    test('haversineMeters and offsetMeters round-trip accurately', () {
      final east100 = GeoMath.offsetMeters(campusCenter, 100.0, 90.0);
      final dist = GeoMath.haversineMeters(campusCenter, east100);
      expect(dist, closeTo(100.0, 0.5));
      expect(GeoMath.initialBearingDeg(campusCenter, east100), closeTo(90.0, 0.5));
    });

    test('wrapAngleDeltaDeg handles North 0/360 wraparound', () {
      expect(GeoMath.wrapAngleDeltaDeg(2.0, 358.0), closeTo(4.0, 1e-6));
      expect(GeoMath.wrapAngleDeltaDeg(358.0, 2.0), closeTo(-4.0, 1e-6));
    });

    test('isPointInPolygon blocks points inside exclusion zone', () {
      final box = [
        GeoMath.offsetMeters(campusCenter, 30, 315),
        GeoMath.offsetMeters(campusCenter, 30, 45),
        GeoMath.offsetMeters(campusCenter, 30, 135),
        GeoMath.offsetMeters(campusCenter, 30, 225),
      ];
      expect(GeoMath.isPointInPolygon(campusCenter, box), isTrue);
      final far = GeoMath.offsetMeters(campusCenter, 120, 90);
      expect(GeoMath.isPointInPolygon(far, box), isFalse);
    });
  });

  group('AntiCheatGuard', () {
    test('blocks firing on mock GPS', () {
      final p = PlayerState(
        id: 'u1',
        name: 'Test',
        teamId: 'alpha',
        position: campusCenter,
        mockFlag: true,
      );
      final verdict = AntiCheatGuard.evaluate(p);
      expect(verdict.canFire, isFalse);
      expect(verdict.reason, contains('MOCK GPS'));
    });

    test('blocks firing above 25 km/h speed cap', () {
      final p = PlayerState(
        id: 'u1',
        name: 'Test',
        teamId: 'alpha',
        position: campusCenter,
        speedMps: 9.0,
      );
      final verdict = AntiCheatGuard.evaluate(p);
      expect(verdict.canFire, isFalse);
      expect(verdict.reason, contains('SPEED CAP'));
    });
  });

  group('CampusRoyaleEngine', () {
    test('blue zone transitions from wait to shrink and reduces radius', () {
      final engine = CampusRoyaleEngine(
        roomCode: 'CR01',
        arenaCenter: campusCenter,
        initialRadiusM: 240,
      );
      expect(engine.zone.isShrinking, isFalse);
      // Fast-forward past 25s wait window.
      for (var i = 0; i < 30; i++) {
        engine.tick(1.0);
      }
      expect(engine.zone.isShrinking, isTrue);
      expect(engine.zone.currentRadiusM, lessThan(240));
    });

    test('layered hit resolver hits enemy inside compass cone and misses behind', () {
      final engine = CampusRoyaleEngine(
        roomCode: 'CR02',
        arenaCenter: campusCenter,
        initialRadiusM: 240,
      );
      // Keep only bot_1 so no other bot sits behind the shooter.
      engine.players.removeWhere((id, p) => p.teamId != 'alpha' && id != 'bot_1');
      final enemy = engine.players['bot_1']!;
      final bearingToEnemy =
          GeoMath.initialBearingDeg(engine.localPlayer.position, enemy.position);

      // Aim directly away -> miss.
      engine.updateLocalTelemetry(
        position: campusCenter,
        headingDeg: (bearingToEnemy + 180) % 360,
      );
      final miss = engine.fireLocalWeapon();
      expect(miss.fired, isTrue);
      expect(miss.didHit, isFalse);

      // Aim directly at enemy -> headshot hit!
      engine.updateLocalTelemetry(
        position: campusCenter,
        headingDeg: bearingToEnemy,
      );
      final hit = engine.fireLocalWeapon();
      expect(hit.fired, isTrue);
      expect(hit.didHit, isTrue);
      expect(hit.isHeadshot, isTrue);
      expect(hit.damage, greaterThan(0));
    });

    test('mock GPS suppresses weapon fire', () {
      final engine = CampusRoyaleEngine(
        roomCode: 'CR03',
        arenaCenter: campusCenter,
      );
      engine.updateLocalTelemetry(
        position: campusCenter,
        headingDeg: 0,
        mockFlag: true,
      );
      final shot = engine.fireLocalWeapon();
      expect(shot.fired, isFalse);
      expect(shot.blockedReason, contains('MOCK GPS'));
    });

    test('loot pickup within 8m claims item and restores inventory', () {
      final engine = CampusRoyaleEngine(
        roomCode: 'CR04',
        arenaCenter: campusCenter,
      );
      final crate = LootItem(
        id: 'test_med',
        type: LootType.medkit,
        position: GeoMath.offsetMeters(campusCenter, 4, 0),
      );
      engine.loot.add(crate);
      final prev = engine.localPlayer.medkits;
      final picked = engine.tryPickupNearbyLoot(pickupRadiusM: 8.0);
      expect(picked?.id, 'test_med');
      expect(engine.localPlayer.medkits, prev + 1);
    });

    test('squad revive restores knocked ally within 6m', () {
      final engine = CampusRoyaleEngine(
        roomCode: 'CR05',
        arenaCenter: campusCenter,
      );
      final ally = engine.players['ally_1']!;
      ally.position = GeoMath.offsetMeters(campusCenter, 3, 90);
      ally.status = PlayerStatus.knocked;
      ally.hp = 0;

      for (var i = 0; i < 5; i++) {
        engine.tryReviveNearbyAlly(1.0);
      }
      expect(ally.status, PlayerStatus.alive);
      expect(ally.hp, 45);
    });
  });

  group('PersonDetectorService helpers', () {
    test('crosshairTarget detects head zone vs body zone accurately', () {
      const headBox = DetectedPersonBox(
        rect: Rect.fromLTRB(0.35, 0.42, 0.65, 0.90),
        confidence: 0.88,
      );
      expect(headBox.coversCrosshair, isTrue);
      expect(headBox.isCrosshairInHeadZone, isTrue);
      final headHit = PersonDetectorService.crosshairTarget([headBox]);
      expect(headHit, isNotNull);
      expect(headHit!.isHeadshot, isTrue);
      expect(headHit.confidence, closeTo(0.88, 1e-6));

      const bodyBox = DetectedPersonBox(
        rect: Rect.fromLTRB(0.35, 0.10, 0.65, 0.90),
        confidence: 0.76,
      );
      expect(bodyBox.coversCrosshair, isTrue);
      expect(bodyBox.isCrosshairInHeadZone, isFalse);
      final bodyHit = PersonDetectorService.crosshairTarget([bodyBox]);
      expect(bodyHit, isNotNull);
      expect(bodyHit!.isHeadshot, isFalse);

      const offTarget = DetectedPersonBox(
        rect: Rect.fromLTRB(0.05, 0.10, 0.30, 0.80),
        confidence: 0.95,
      );
      expect(PersonDetectorService.crosshairTarget([offTarget]), isNull);
    });
  });
}
