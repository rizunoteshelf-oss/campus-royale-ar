import 'package:audioplayers/audioplayers.dart';

/// Multi-channel weapon, reload, hit, and UI sound effects backed by real CC0 44.1kHz WAVs.
/// Uses a 3-voice round-robin pool for overlapping gunshots and a dedicated MediaPlayer
/// channel for longer reload audio so tails never truncate each other.
class SoundFxService {
  final List<AudioPlayer> _shotPool = [
    AudioPlayer(),
    AudioPlayer(),
    AudioPlayer(),
  ];
  final AudioPlayer _reloadPlayer = AudioPlayer();
  final AudioPlayer _sfxPlayer = AudioPlayer();
  int _shotIdx = 0;
  bool _muted = false;
  bool _initialized = false;

  bool get isMuted => _muted;

  void toggleMute() => _muted = !_muted;

  Future<void> init() async {
    if (_initialized) return;
    _initialized = true;
    try {
      for (final p in _shotPool) {
        await p.setReleaseMode(ReleaseMode.stop);
        await p.setPlayerMode(PlayerMode.lowLatency);
      }
      await _reloadPlayer.setReleaseMode(ReleaseMode.stop);
      await _reloadPlayer.setPlayerMode(PlayerMode.mediaPlayer);
      await _sfxPlayer.setReleaseMode(ReleaseMode.stop);
      await _sfxPlayer.setPlayerMode(PlayerMode.lowLatency);
    } catch (_) {
      // Safe fallback in headless environments / widget tests.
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
    final player = _shotPool[_shotIdx];
    _shotIdx = (_shotIdx + 1) % _shotPool.length;
    return _play(player, file, volume: 0.92);
  }

  Future<void> playReload() => _play(_reloadPlayer, 'audio/reload.wav', volume: 0.9);
  Future<void> playEmpty() => _play(_sfxPlayer, 'audio/empty.wav', volume: 0.78);
  Future<void> playHit({required bool isHeadshot}) => _play(
        _sfxPlayer,
        isHeadshot ? 'audio/headshot.wav' : 'audio/hit.wav',
        volume: isHeadshot ? 1.0 : 0.85,
      );
  Future<void> playPing() => _play(_sfxPlayer, 'audio/ping.wav', volume: 0.72);
  Future<void> playReviveDone() => _play(_sfxPlayer, 'audio/revive_done.wav', volume: 0.9);

  Future<void> dispose() async {
    try {
      for (final p in _shotPool) {
        await p.dispose();
      }
      await _reloadPlayer.dispose();
      await _sfxPlayer.dispose();
    } catch (_) {}
  }
}
