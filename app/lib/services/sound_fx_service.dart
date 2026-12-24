import 'package:audioplayers/audioplayers.dart';

/// Low-latency weapon, hit, ping, and revive sound effects backed by bundled WAV assets.
class SoundFxService {
  final AudioPlayer _shotPlayer = AudioPlayer();
  final AudioPlayer _sfxPlayer = AudioPlayer();
  bool _muted = false;
  bool _initialized = false;

  bool get isMuted => _muted;

  void toggleMute() => _muted = !_muted;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      await _shotPlayer.setReleaseMode(ReleaseMode.stop);
      await _sfxPlayer.setReleaseMode(ReleaseMode.stop);
      await _shotPlayer.setPlayerMode(PlayerMode.lowLatency);
      await _sfxPlayer.setPlayerMode(PlayerMode.lowLatency);
    } catch (_) {
      // Safe fallback in environments without audio hardware (e.g. tests).
    }
  }

  Future<void> _play(AudioPlayer player, String assetPath, {double volume = 1.0}) async {
    if (_muted) return;
    try {
      await player.stop();
      await player.play(AssetSource(assetPath), volume: volume);
    } catch (_) {
      // Never block gameplay if audio playback fails on a device.
    }
  }

  Future<void> playShot(String weaponId) {
    final file = switch (weaponId) {
      'ump_smg' => 'audio/shot_smg.wav',
      'kar_dmr' => 'audio/shot_sniper.wav',
      'sg_pump' => 'audio/shot_shotgun.wav',
      _ => 'audio/shot_ar.wav',
    };
    return _play(_shotPlayer, file, volume: 0.9);
  }

  Future<void> playReload() => _play(_sfxPlayer, 'audio/reload.wav', volume: 0.85);
  Future<void> playEmpty() => _play(_sfxPlayer, 'audio/empty.wav', volume: 0.75);
  Future<void> playHit({required bool isHeadshot}) => _play(
        _sfxPlayer,
        isHeadshot ? 'audio/headshot.wav' : 'audio/hit.wav',
        volume: isHeadshot ? 1.0 : 0.85,
      );
  Future<void> playPing() => _play(_sfxPlayer, 'audio/ping.wav', volume: 0.7);
  Future<void> playReviveDone() => _play(_sfxPlayer, 'audio/revive_done.wav', volume: 0.9);

  Future<void> dispose() async {
    try {
      await _shotPlayer.dispose();
      await _sfxPlayer.dispose();
    } catch (_) {}
  }
}
