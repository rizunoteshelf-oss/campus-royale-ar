import 'dart:math' as math;

import 'anti_cheat.dart';
import 'geo_math.dart';
import 'models.dart';

class ZonePhaseConfig {
  const ZonePhaseConfig({
    required this.targetRadiusM,
    required this.waitSec,
    required this.shrinkSec,
    required this.damagePerSec,
  });

  final double targetRadiusM;
  final double waitSec;
  final double shrinkSec;
  final double damagePerSec;
}

/// Pure-Dart Campus Royale game engine.
/// Unit-testable without Flutter bindings or network access.
class CampusRoyaleEngine {
  CampusRoyaleEngine({
    required this.roomCode,
    required GeoCoord arenaCenter,
    double initialRadiusM = 240.0,
    int? seed,
    this.localPlayerId = 'player_self',
    this.localPlayerName = 'Rizwan',
    this.localTeamId = 'alpha',
  })  : _rng = math.Random(seed ?? 42),
        _arenaCenter = arenaCenter,
        zone = ZoneState(
          phase: 1,
          center: arenaCenter,
          currentRadiusM: initialRadiusM,
          nextCenter: GeoMath.offsetMeters(arenaCenter, 28, 45),
          nextRadiusM: initialRadiusM * 0.65,
          isShrinking: false,
          phaseTimeLeftSec: 25.0,
          damagePerSec: 1.5,
        ) {
    _phaseStartCenter = arenaCenter;
    _phaseStartRadiusM = initialRadiusM;
    _initDefaultExclusionZone(arenaCenter);
    _initPlayers(arenaCenter);
    _initLoot(arenaCenter, initialRadiusM);
    _pushFeed('DROP LIVE • Room $roomCode • Move inside the white ring!', false, false);
  }

  static const List<ZonePhaseConfig> phases = [
    ZonePhaseConfig(targetRadiusM: 160, waitSec: 25, shrinkSec: 35, damagePerSec: 1.5),
    ZonePhaseConfig(targetRadiusM: 95, waitSec: 20, shrinkSec: 30, damagePerSec: 3.0),
    ZonePhaseConfig(targetRadiusM: 50, waitSec: 15, shrinkSec: 25, damagePerSec: 5.5),
    ZonePhaseConfig(targetRadiusM: 20, waitSec: 12, shrinkSec: 20, damagePerSec: 8.5),
    ZonePhaseConfig(targetRadiusM: 0, waitSec: 10, shrinkSec: 20, damagePerSec: 14.0),
  ];

  final String roomCode;
  final String localPlayerId;
  final String localPlayerName;
  final String localTeamId;
  final math.Random _rng;
  final GeoCoord _arenaCenter;

  MatchStatus status = MatchStatus.active;
  final ZoneState zone;
  final Map<String, PlayerState> players = {};
  final List<LootItem> loot = [];
  final List<ExclusionPolygon> exclusionPolygons = [];
  final List<TacticalPing> pings = [];
  final List<KillFeedEntry> killFeed = [];

  GeoCoord _phaseStartCenter = const GeoCoord(0, 0);
  double _phaseStartRadiusM = 240.0;
  double _elapsedSec = 0.0;
  double _zoneDamageAccum = 0.0;
  double? lastIncomingDamageBearingDeg;
  double lastIncomingDamageTimerSec = 0.0;
  double airdropSpawnTimerSec = 45.0;
  bool isReloading = false;
  double reloadRemainingSec = 0.0;
  int _seq = 0;

  PlayerState get localPlayer => players[localPlayerId]!;
  GeoCoord get arenaCenter => _arenaCenter;

  int get aliveCount =>
      players.values.where((p) => p.status != PlayerStatus.eliminated).length;

  int get aliveEnemyCount => players.values
      .where((p) => p.teamId != localTeamId && p.status != PlayerStatus.eliminated)
      .length;

  bool isOutsideZone(GeoCoord pos) =>
      GeoMath.haversineMeters(pos, zone.center) > zone.currentRadiusM;

  bool isInExclusionZone(GeoCoord pos) =>
      exclusionPolygons.any((poly) => GeoMath.isPointInPolygon(pos, poly.points));

  void _initDefaultExclusionZone(GeoCoord center) {
    // Sample safety block (represents a nearby busy road / restricted pond edge).
    final roadA = GeoMath.offsetMeters(center, 115, 290);
    exclusionPolygons.add(
      ExclusionPolygon(
        id: 'road_north',
        label: 'RESTRICTED ROAD',
        points: [
          GeoMath.offsetMeters(roadA, 50, 20),
          GeoMath.offsetMeters(roadA, 50, 110),
          GeoMath.offsetMeters(roadA, 50, 200),
          GeoMath.offsetMeters(roadA, 50, 290),
        ],
      ),
    );
  }

  void _initPlayers(GeoCoord center) {
    players[localPlayerId] = PlayerState(
      id: localPlayerId,
      name: localPlayerName,
      teamId: localTeamId,
      position: center,
      armor: 25,
      medkits: 1,
      updatedAtMs: _nowMs(),
    );

    // 1 AI squadmate for testing Knockdown & Revive flow solo!
    players['ally_1'] = PlayerState(
      id: 'ally_1',
      name: 'Kabir (Squad)',
      teamId: localTeamId,
      position: GeoMath.offsetMeters(center, 16, 125),
      armor: 25,
      isBot: true,
      updatedAtMs: _nowMs(),
    );

    // 4 AI enemies across the campus ring for immediate playable testing & Reels.
    final enemyDefs = [
      ('bot_1', 'Viper_AI', 'bravo', 42.0, 18.0, 'm4_ar'),
      ('bot_2', 'Nova_AI', 'charlie', 68.0, 112.0, 'ump_smg'),
      ('bot_3', 'Ghost_AI', 'delta', 88.0, 215.0, 'kar_dmr'),
      ('bot_4', 'Blaze_AI', 'echo', 55.0, 310.0, 'sg_pump'),
    ];
    for (final (id, name, team, dist, brng, weap) in enemyDefs) {
      players[id] = PlayerState(
        id: id,
        name: name,
        teamId: team,
        position: GeoMath.offsetMeters(center, dist, brng),
        headingDeg: (brng + 180) % 360,
        weaponId: weap,
        armor: 25,
        isBot: true,
        updatedAtMs: _nowMs(),
      );
    }
  }

  void _initLoot(GeoCoord center, double radiusM) {
    final types = [
      LootType.medkit,
      LootType.lv2Vest,
      LootType.ammo,
      LootType.bandage,
      LootType.lv3Vest,
      LootType.medkit,
    ];
    for (var i = 0; i < types.length; i++) {
      final dist = 22.0 + _rng.nextDouble() * (radiusM * 0.55);
      final brng = (i * 60.0 + _rng.nextDouble() * 35.0) % 360.0;
      final candidate = GeoMath.offsetMeters(center, dist, brng);
      if (isInExclusionZone(candidate)) continue;
      loot.add(
        LootItem(
          id: 'loot_${_seq++}',
          type: types[i],
          position: candidate,
        ),
      );
    }
  }

  void updateLocalTelemetry({
    required GeoCoord position,
    required double headingDeg,
    double accuracyM = 4.0,
    double speedMps = 0.0,
    bool mockFlag = false,
  }) {
    final p = localPlayer;
    p.position = position;
    p.headingDeg = (headingDeg + 360) % 360;
    p.accuracyM = accuracyM;
    p.speedMps = speedMps;
    p.mockFlag = mockFlag;
    p.updatedAtMs = _nowMs();
  }

  void switchWeapon(String weaponId) {
    final p = localPlayer;
    if (p.weaponId == weaponId) return;
    p.weaponId = weaponId;
    p.ammoInMag = p.weapon.magSize;
    isReloading = false;
    reloadRemainingSec = 0;
  }

  void startReload() {
    final p = localPlayer;
    if (isReloading || p.ammoInMag >= p.weapon.magSize || p.reserveAmmo <= 0) {
      return;
    }
    isReloading = true;
    reloadRemainingSec = p.weapon.reloadSec;
  }

  bool useMedkit() {
    final p = localPlayer;
    if (p.status != PlayerStatus.alive || p.medkits <= 0 || p.hp >= p.maxHp) {
      return false;
    }
    p.medkits -= 1;
    p.hp = math.min(p.maxHp, p.hp + 60);
    _pushFeed('${p.name} used a Medkit (+60 HP)', false, false);
    return true;
  }

  void sendPing(PingType type, String label) {
    final p = localPlayer;
    pings.add(
      TacticalPing(
        id: 'ping_${_seq++}',
        type: type,
        position: p.position,
        actorName: p.name,
        label: label,
        createdAtMs: _nowMs(),
      ),
    );
    _pushFeed('[PING] ${p.name}: $label', false, false);
  }

  void spawnAirdrop() {
    final dist = _rng.nextDouble() * math.max(12.0, zone.nextRadiusM * 0.6);
    final brng = _rng.nextDouble() * 360.0;
    final pos = GeoMath.offsetMeters(zone.nextCenter, dist, brng);
    loot.add(
      LootItem(
        id: 'airdrop_${_seq++}',
        type: LootType.airdrop,
        position: pos,
      ),
    );
    pings.add(
      TacticalPing(
        id: 'ping_${_seq++}',
        type: PingType.airdrop,
        position: pos,
        actorName: 'HQ',
        label: 'AIRDROP INCOMING!',
        createdAtMs: _nowMs(),
        ttlMs: 20000,
      ),
    );
    _pushFeed('AIRDROP crate landed inside the safe zone!', false, false);
  }

  /// Collect any unclaimed loot within [pickupRadiusM] (default 8m for easy GPS play).
  LootItem? tryPickupNearbyLoot({double pickupRadiusM = 8.0}) {
    final p = localPlayer;
    if (p.status != PlayerStatus.alive) return null;
    for (final item in loot) {
      if (item.claimed) continue;
      final d = GeoMath.haversineMeters(p.position, item.position);
      if (d <= pickupRadiusM) {
        item.claimed = true;
        item.claimedBy = p.id;
        switch (item.type) {
          case LootType.medkit:
            p.medkits += 1;
          case LootType.bandage:
            p.hp = math.min(p.maxHp, p.hp + 20);
          case LootType.lv2Vest:
            p.armor = math.max(p.armor, 50);
          case LootType.lv3Vest:
            p.armor = math.max(p.armor, 80);
          case LootType.ammo:
            p.reserveAmmo += 45;
          case LootType.airdrop:
            p.armor = 100;
            p.medkits += 2;
            p.reserveAmmo += 60;
            p.weaponId = 'kar_dmr';
            p.ammoInMag = p.weapon.magSize;
        }
        _pushFeed('${p.name} looted ${item.label}', false, false);
        return item;
      }
    }
    return null;
  }

  /// Attempts to revive a knocked squadmate within 6 meters.
  bool tryReviveNearbyAlly(double dtSec, {double reviveRadiusM = 6.0}) {
    final self = localPlayer;
    if (self.status != PlayerStatus.alive) return false;
    for (final other in players.values) {
      if (other.id == self.id || other.teamId != self.teamId) continue;
      if (other.status != PlayerStatus.knocked) continue;
      final d = GeoMath.haversineMeters(self.position, other.position);
      if (d <= reviveRadiusM) {
        other.reviveProgress = math.min(1.0, other.reviveProgress + dtSec / 4.0);
        if (other.reviveProgress >= 1.0) {
          other.status = PlayerStatus.alive;
          other.hp = 45;
          other.reviveProgress = 0.0;
          other.bleedOutRemainingSec = 45.0;
          _pushFeed('${self.name} revived ${other.name}!', false, false);
        }
        return true;
      } else {
        other.reviveProgress = 0.0;
      }
    }
    return false;
  }

  /// Layered Hit Resolver:
  /// 1. Enforces AntiCheatGuard (mock GPS, speed cap, alive state).
  /// 2. Evaluates alive enemies inside shooter's compass bearing cone + weapon range.
  /// 3. Optional [visionTarget] hook ready for Stage 2 LiteRT person/pose detection.
  ShotOutcome fireLocalWeapon({VisionHitTarget? visionTarget}) {
    final shooter = localPlayer;
    final guard = AntiCheatGuard.evaluate(shooter);
    if (!guard.canFire) {
      return ShotOutcome(fired: false, blockedReason: guard.reason);
    }
    if (isReloading) {
      return const ShotOutcome(fired: false, blockedReason: 'RELOADING');
    }
    if (shooter.ammoInMag <= 0) {
      startReload();
      return const ShotOutcome(fired: false, blockedReason: 'OUT OF AMMO — Reloading');
    }

    final weapon = shooter.weapon;
    shooter.ammoInMag -= 1;
    if (shooter.ammoInMag == 0 && shooter.reserveAmmo > 0) {
      startReload();
    }

    // Gunfire ping visible on mini-map.
    pings.add(
      TacticalPing(
        id: 'gun_${_seq++}',
        type: PingType.gunfire,
        position: shooter.position,
        actorName: shooter.name,
        label: 'SHOT',
        createdAtMs: _nowMs(),
        ttlMs: 3000,
      ),
    );

    final adaptiveConeDeg =
        (weapon.baseConeDeg + shooter.accuracyM * 0.9).clamp(weapon.baseConeDeg, 42.0);

    PlayerState? bestTarget;
    double bestAbsDelta = double.infinity;
    double bestDist = 0;

    for (final candidate in players.values) {
      if (candidate.id == shooter.id || candidate.teamId == shooter.teamId) {
        continue;
      }
      if (candidate.status == PlayerStatus.eliminated) continue;
      final dist = GeoMath.haversineMeters(shooter.position, candidate.position);
      if (dist > weapon.maxRangeM) continue;

      final brng = GeoMath.initialBearingDeg(shooter.position, candidate.position);
      final delta = GeoMath.wrapAngleDeltaDeg(brng, shooter.headingDeg).abs();
      if (delta <= adaptiveConeDeg && delta < bestAbsDelta) {
        bestTarget = candidate;
        bestAbsDelta = delta;
        bestDist = dist;
      }
    }

    if (bestTarget == null) {
      return const ShotOutcome(fired: true, blockedReason: null);
    }

    // Tight center-cone shots or Stage 2 LiteRT pose confirmation score headshots.
    final isHeadshot = visionTarget != null
        ? (visionTarget.confidence >= 0.55 && visionTarget.isHeadshot)
        : bestAbsDelta <= 6.5;

    final rawDmg =
        (weapon.damage * (isHeadshot ? weapon.headshotMult : 1.0)).round();
    final result = _applyDamage(shooter, bestTarget, rawDmg, isHeadshot: isHeadshot);
    return ShotOutcome(
      fired: true,
      blockedReason: null,
      hitTargetId: bestTarget.id,
      hitTargetName: bestTarget.name,
      damage: rawDmg,
      isHeadshot: isHeadshot,
      isKnock: result.$1,
      isElimination: result.$2,
      distanceM: bestDist,
      bearingDeltaDeg: bestAbsDelta,
    );
  }

  /// Returns (isKnock, isElimination).
  (bool, bool) _applyDamage(
    PlayerState? attacker,
    PlayerState victim,
    int amount, {
    required bool isHeadshot,
    bool isZone = false,
  }) {
    if (victim.status == PlayerStatus.eliminated) return (false, false);
    var remaining = amount;
    if (!isZone && victim.armor > 0) {
      final absorbed = math.min(victim.armor, (remaining * 0.45).round());
      victim.armor -= absorbed;
      remaining -= absorbed;
    }
    victim.hp = math.max(0, victim.hp - remaining);
    if (attacker != null) attacker.damageDealt += amount;

    if (victim.id == localPlayerId && attacker != null) {
      lastIncomingDamageBearingDeg =
          GeoMath.initialBearingDeg(victim.position, attacker.position);
      lastIncomingDamageTimerSec = 2.0;
    }

    if (victim.hp > 0) return (false, false);

    final hasAliveMate = players.values.any(
      (p) =>
          p.id != victim.id &&
          p.teamId == victim.teamId &&
          p.status == PlayerStatus.alive,
    );

    if (hasAliveMate && victim.status == PlayerStatus.alive) {
      victim.status = PlayerStatus.knocked;
      victim.bleedOutRemainingSec = 45.0;
      victim.reviveProgress = 0.0;
      final tag = attacker != null
          ? '${attacker.name} KNOCKED ${victim.name}${isHeadshot ? " (HEADSHOT)" : ""}'
          : '${victim.name} knocked by BLUE ZONE';
      _pushFeed(tag, isHeadshot, isZone);
      return (true, false);
    }

    victim.status = PlayerStatus.eliminated;
    if (attacker != null) attacker.kills += 1;
    final tag = attacker != null
        ? '${attacker.name} ELIMINATED ${victim.name}${isHeadshot ? " • HS!" : ""}'
        : '${victim.name} died outside the zone';
    _pushFeed(tag, isHeadshot, isZone);
    _checkMatchEnd();
    return (false, true);
  }

  void _checkMatchEnd() {
    if (status != MatchStatus.active) return;
    if (localPlayer.status == PlayerStatus.eliminated) {
      status = MatchStatus.defeated;
    } else if (aliveEnemyCount == 0) {
      status = MatchStatus.victory;
      _pushFeed('WINNER WINNER! ${localPlayer.name} captured the campus!', true, false);
    }
  }

  /// Advances timers: Blue Zone, reloads, knock bleed-out, damage vignette, AI bots.
  void tick(double dtSec) {
    if (status != MatchStatus.active) return;
    _elapsedSec += dtSec;

    if (lastIncomingDamageTimerSec > 0) {
      lastIncomingDamageTimerSec = math.max(0, lastIncomingDamageTimerSec - dtSec);
    }

    if (isReloading) {
      reloadRemainingSec -= dtSec;
      if (reloadRemainingSec <= 0) {
        final p = localPlayer;
        final needed = p.weapon.magSize - p.ammoInMag;
        final taken = math.min(needed, p.reserveAmmo);
        p.ammoInMag += taken;
        p.reserveAmmo -= taken;
        isReloading = false;
        reloadRemainingSec = 0;
      }
    }

    _tickZone(dtSec);

    airdropSpawnTimerSec -= dtSec;
    if (airdropSpawnTimerSec <= 0) {
      spawnAirdrop();
      airdropSpawnTimerSec = 60.0;
    }

    // Bleed-out for knocked players.
    for (final p in players.values) {
      if (p.status == PlayerStatus.knocked) {
        p.bleedOutRemainingSec -= dtSec;
        if (p.bleedOutRemainingSec <= 0) {
          p.status = PlayerStatus.eliminated;
          _pushFeed('${p.name} bled out', false, false);
          _checkMatchEnd();
        }
      }
    }

    // Out-of-zone damage once per second.
    _zoneDamageAccum += dtSec;
    if (_zoneDamageAccum >= 1.0) {
      _zoneDamageAccum -= 1.0;
      final dmg = zone.damagePerSec.round().clamp(1, 20);
      for (final p in players.values) {
        if (p.status == PlayerStatus.eliminated) continue;
        if (isOutsideZone(p.position)) {
          _applyDamage(null, p, dmg, isHeadshot: false, isZone: true);
        }
      }
    }

    _tickBots(dtSec);

    // Prune expired pings.
    final now = _nowMs();
    pings.removeWhere((ping) => ping.isExpired(now));
  }

  void _tickZone(double dtSec) {
    final idx = (zone.phase - 1).clamp(0, phases.length - 1);
    final cfg = phases[idx];
    zone.damagePerSec = cfg.damagePerSec;
    zone.phaseTimeLeftSec -= dtSec;

    if (zone.isShrinking) {
      final progress =
          1.0 - (zone.phaseTimeLeftSec / cfg.shrinkSec).clamp(0.0, 1.0);
      zone.currentRadiusM = _phaseStartRadiusM +
          (zone.nextRadiusM - _phaseStartRadiusM) * progress;
      zone.center = GeoMath.lerp(_phaseStartCenter, zone.nextCenter, progress);
      if (zone.phaseTimeLeftSec <= 0) {
        zone.currentRadiusM = zone.nextRadiusM;
        zone.center = zone.nextCenter;
        zone.isShrinking = false;
        if (zone.phase < phases.length) {
          zone.phase += 1;
          final nextCfg = phases[zone.phase - 1];
          _phaseStartCenter = zone.center;
          _phaseStartRadiusM = zone.currentRadiusM;
          final shiftDist = (zone.currentRadiusM - nextCfg.targetRadiusM) * 0.25;
          zone.nextCenter =
              GeoMath.offsetMeters(zone.center, shiftDist, _rng.nextDouble() * 360);
          zone.nextRadiusM = nextCfg.targetRadiusM;
          zone.phaseTimeLeftSec = nextCfg.waitSec;
          _pushFeed('ZONE PHASE ${zone.phase} • Next ring marked!', false, true);
        } else {
          zone.phaseTimeLeftSec = 999;
        }
      }
    } else if (zone.phaseTimeLeftSec <= 0) {
      zone.isShrinking = true;
      _phaseStartCenter = zone.center;
      _phaseStartRadiusM = zone.currentRadiusM;
      zone.phaseTimeLeftSec = cfg.shrinkSec;
      _pushFeed('BLUE ZONE SHRINKING! Move inside safe zone!', false, true);
    }
  }

  void _tickBots(double dtSec) {
    final targetSelf = localPlayer;
    for (final bot in players.values) {
      if (!bot.isBot || bot.status != PlayerStatus.alive) continue;
      final distToZone = GeoMath.haversineMeters(bot.position, zone.nextCenter);
      double moveBrng;
      if (distToZone > zone.nextRadiusM * 0.85) {
        moveBrng = GeoMath.initialBearingDeg(bot.position, zone.nextCenter);
      } else {
        moveBrng = (bot.headingDeg + (_rng.nextDouble() - 0.5) * 40) % 360;
      }
      bot.headingDeg = (moveBrng + 360) % 360;
      final nextPos = GeoMath.offsetMeters(bot.position, 1.8 * dtSec, bot.headingDeg);
      if (!isInExclusionZone(nextPos)) {
        bot.position = nextPos;
      }
      bot.updatedAtMs = _nowMs();

      // Occasional bot shot if close to local player (keeps solo testing exciting!).
      if (bot.teamId != targetSelf.teamId &&
          targetSelf.status == PlayerStatus.alive &&
          _elapsedSec > 8.0) {
        final d = GeoMath.haversineMeters(bot.position, targetSelf.position);
        if (d < 55 && _rng.nextDouble() < 0.08 * dtSec) {
          _applyDamage(bot, targetSelf, 7, isHeadshot: false);
        }
      }
    }
  }

  void _pushFeed(String message, bool isHeadshot, bool isZone) {
    killFeed.insert(
      0,
      KillFeedEntry(
        id: 'kf_${_seq++}',
        message: message,
        isHeadshot: isHeadshot,
        isZone: isZone,
        timestampMs: _nowMs(),
      ),
    );
    if (killFeed.length > 20) killFeed.removeLast();
  }

  Map<String, dynamic> toSnapshotJson() => {
        'roomCode': roomCode,
        'status': status.name,
        'aliveCount': aliveCount,
        'zone': zone.toJson(),
        'players': {
          for (final e in players.entries) e.key: e.value.toJson(),
        },
        'loot': loot.map((l) => l.toJson()).toList(),
        'exclusions': exclusionPolygons.map((e) => e.toJson()).toList(),
        'pings': pings.map((p) => p.toJson()).toList(),
        'killFeed': killFeed.take(10).map((k) => k.toJson()).toList(),
        'updatedAtMs': _nowMs(),
      };

  int _nowMs() => DateTime.now().millisecondsSinceEpoch;
}
