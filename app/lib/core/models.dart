import 'geo_math.dart';

enum PlayerStatus { alive, knocked, eliminated }

enum MatchStatus { lobby, active, victory, defeated }

enum LootType { medkit, bandage, lv2Vest, lv3Vest, airdrop, ammo }

enum PingType { enemy, revive, airdrop, zone, gunfire }

class WeaponSpec {
  const WeaponSpec({
    required this.id,
    required this.name,
    required this.shortName,
    required this.damage,
    required this.headshotMult,
    required this.magSize,
    required this.reloadSec,
    required this.maxRangeM,
    required this.fireIntervalMs,
    required this.recoilKick,
    required this.baseConeDeg,
    required this.accentHex,
  });

  final String id;
  final String name;
  final String shortName;
  final int damage;
  final double headshotMult;
  final int magSize;
  final double reloadSec;
  final double maxRangeM;
  final int fireIntervalMs;
  final double recoilKick;
  final double baseConeDeg;
  final int accentHex;

  static const List<WeaponSpec> arsenal = [
    WeaponSpec(
      id: 'm4_ar',
      name: 'M416 Tactical',
      shortName: 'M416',
      damage: 24,
      headshotMult: 1.85,
      magSize: 30,
      reloadSec: 2.0,
      maxRangeM: 110,
      fireIntervalMs: 120,
      recoilKick: 1.0,
      baseConeDeg: 22,
      accentHex: 0xFF38BDF8,
    ),
    WeaponSpec(
      id: 'ump_smg',
      name: 'UMP-45 Pulse',
      shortName: 'UMP45',
      damage: 19,
      headshotMult: 1.5,
      magSize: 25,
      reloadSec: 1.5,
      maxRangeM: 65,
      fireIntervalMs: 85,
      recoilKick: 0.7,
      baseConeDeg: 28,
      accentHex: 0xFFF59E0B,
    ),
    WeaponSpec(
      id: 'kar_dmr',
      name: 'Kar98k Recon',
      shortName: 'KAR98',
      damage: 52,
      headshotMult: 2.1,
      magSize: 5,
      reloadSec: 2.8,
      maxRangeM: 190,
      fireIntervalMs: 950,
      recoilKick: 2.2,
      baseConeDeg: 16,
      accentHex: 0xFFEF4444,
    ),
    WeaponSpec(
      id: 'sg_pump',
      name: 'S12K Breacher',
      shortName: 'S12K',
      damage: 44,
      headshotMult: 1.4,
      magSize: 8,
      reloadSec: 2.3,
      maxRangeM: 32,
      fireIntervalMs: 420,
      recoilKick: 1.9,
      baseConeDeg: 34,
      accentHex: 0xFFA855F7,
    ),
  ];

  static WeaponSpec byId(String id) => arsenal.firstWhere(
        (w) => w.id == id,
        orElse: () => arsenal.first,
      );
}

class PlayerState {
  PlayerState({
    required this.id,
    required this.name,
    required this.teamId,
    required this.position,
    this.headingDeg = 0,
    this.accuracyM = 4.0,
    this.speedMps = 0.0,
    this.hp = 100,
    this.maxHp = 100,
    this.armor = 25,
    this.status = PlayerStatus.alive,
    this.bleedOutRemainingSec = 45.0,
    this.reviveProgress = 0.0,
    this.weaponId = 'm4_ar',
    this.ammoInMag = 30,
    this.reserveAmmo = 90,
    this.medkits = 1,
    this.kills = 0,
    this.damageDealt = 0,
    this.isBot = false,
    this.mockFlag = false,
    this.updatedAtMs = 0,
  });

  final String id;
  final String name;
  final String teamId;
  GeoCoord position;
  double headingDeg;
  double accuracyM;
  double speedMps;
  int hp;
  int maxHp;
  int armor;
  PlayerStatus status;
  double bleedOutRemainingSec;
  double reviveProgress;
  String weaponId;
  int ammoInMag;
  int reserveAmmo;
  int medkits;
  int kills;
  int damageDealt;
  bool isBot;
  bool mockFlag;
  int updatedAtMs;

  WeaponSpec get weapon => WeaponSpec.byId(weaponId);

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'teamId': teamId,
        'lat': position.lat,
        'lng': position.lng,
        'headingDeg': headingDeg,
        'accuracyM': accuracyM,
        'speedMps': speedMps,
        'hp': hp,
        'armor': armor,
        'status': status.name,
        'bleedOutRemainingSec': bleedOutRemainingSec,
        'weaponId': weaponId,
        'kills': kills,
        'damageDealt': damageDealt,
        'isBot': isBot,
        'mockFlag': mockFlag,
        'updatedAtMs': updatedAtMs,
      };
}

class LootItem {
  LootItem({
    required this.id,
    required this.type,
    required this.position,
    this.claimed = false,
    this.claimedBy,
  });

  final String id;
  final LootType type;
  final GeoCoord position;
  bool claimed;
  String? claimedBy;

  String get label => switch (type) {
        LootType.medkit => 'MEDKIT (+60 HP)',
        LootType.bandage => 'BANDAGE (+20 HP)',
        LootType.lv2Vest => 'LV.2 VEST (+50 ARMOR)',
        LootType.lv3Vest => 'LV.3 VEST (+80 ARMOR)',
        LootType.airdrop => 'AIRDROP CRATE',
        LootType.ammo => 'AMMO PACK (+45)',
      };

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.name,
        'lat': position.lat,
        'lng': position.lng,
        'claimed': claimed,
        'claimedBy': claimedBy,
      };
}

class ExclusionPolygon {
  const ExclusionPolygon({
    required this.id,
    required this.label,
    required this.points,
  });

  final String id;
  final String label;
  final List<GeoCoord> points;

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'points': points.map((p) => p.toJson()).toList(),
      };
}

class ZoneState {
  ZoneState({
    required this.phase,
    required this.center,
    required this.currentRadiusM,
    required this.nextCenter,
    required this.nextRadiusM,
    required this.isShrinking,
    required this.phaseTimeLeftSec,
    required this.damagePerSec,
  });

  int phase;
  GeoCoord center;
  double currentRadiusM;
  GeoCoord nextCenter;
  double nextRadiusM;
  bool isShrinking;
  double phaseTimeLeftSec;
  double damagePerSec;

  Map<String, dynamic> toJson() => {
        'phase': phase,
        'center': center.toJson(),
        'currentRadiusM': currentRadiusM,
        'nextCenter': nextCenter.toJson(),
        'nextRadiusM': nextRadiusM,
        'isShrinking': isShrinking,
        'phaseTimeLeftSec': phaseTimeLeftSec,
        'damagePerSec': damagePerSec,
      };
}

class TacticalPing {
  TacticalPing({
    required this.id,
    required this.type,
    required this.position,
    required this.actorName,
    required this.label,
    required this.createdAtMs,
    this.ttlMs = 8000,
  });

  final String id;
  final PingType type;
  final GeoCoord position;
  final String actorName;
  final String label;
  final int createdAtMs;
  final int ttlMs;

  bool isExpired(int nowMs) => nowMs - createdAtMs > ttlMs;

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.name,
        'lat': position.lat,
        'lng': position.lng,
        'actorName': actorName,
        'label': label,
        'createdAtMs': createdAtMs,
      };
}

class KillFeedEntry {
  const KillFeedEntry({
    required this.id,
    required this.message,
    required this.isHeadshot,
    required this.isZone,
    required this.timestampMs,
  });

  final String id;
  final String message;
  final bool isHeadshot;
  final bool isZone;
  final int timestampMs;

  Map<String, dynamic> toJson() => {
        'id': id,
        'message': message,
        'isHeadshot': isHeadshot,
        'isZone': isZone,
        'timestampMs': timestampMs,
      };
}

/// Optional Stage 2 hook for plugging in on-device LiteRT / TFLite person detection.
class VisionHitTarget {
  const VisionHitTarget({
    required this.confidence,
    required this.isHeadshot,
  });

  final double confidence;
  final bool isHeadshot;
}

class ShotOutcome {
  const ShotOutcome({
    required this.fired,
    required this.blockedReason,
    this.hitTargetId,
    this.hitTargetName,
    this.damage = 0,
    this.isHeadshot = false,
    this.isKnock = false,
    this.isElimination = false,
    this.distanceM = 0,
    this.bearingDeltaDeg = 0,
  });

  final bool fired;
  final String? blockedReason;
  final String? hitTargetId;
  final String? hitTargetName;
  final int damage;
  final bool isHeadshot;
  final bool isKnock;
  final bool isElimination;
  final double distanceM;
  final double bearingDeltaDeg;

  bool get didHit => hitTargetId != null;
}
