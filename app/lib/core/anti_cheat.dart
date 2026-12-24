import 'models.dart';

class AntiCheatVerdict {
  const AntiCheatVerdict({
    required this.canFire,
    this.reason,
  });

  final bool canFire;
  final String? reason;
}

/// Anti-cheat & real-world safety guardrail:
/// 1. Blocks firing if Android reports a mocked GPS location.
/// 2. Pauses firing above 25 km/h (7.0 m/s) so players never play from vehicles.
class AntiCheatGuard {
  static const double maxSafeSpeedMps = 7.0; // ~25.2 km/h

  static AntiCheatVerdict evaluate(PlayerState player) {
    if (player.mockFlag) {
      return const AntiCheatVerdict(
        canFire: false,
        reason: 'MOCK GPS DETECTED — Firing locked for fair play',
      );
    }
    if (player.speedMps > maxSafeSpeedMps) {
      final kmh = (player.speedMps * 3.6).toStringAsFixed(0);
      return AntiCheatVerdict(
        canFire: false,
        reason: 'SPEED CAP ($kmh km/h) — Slow down to engage',
      );
    }
    if (player.status != PlayerStatus.alive) {
      return AntiCheatVerdict(
        canFire: false,
        reason: player.status == PlayerStatus.knocked
            ? 'KNOCKED — Wait for squad revive'
            : 'ELIMINATED — Spectating',
      );
    }
    return const AntiCheatVerdict(canFire: true);
  }
}
