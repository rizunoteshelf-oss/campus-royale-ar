import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;

/// Optional live sync to a free Firebase Realtime Database (Spark plan) via REST.
/// Zero native C++ SDK dependencies; works seamlessly with spectator-web/.
class FirebaseRtdbTransport {
  FirebaseRtdbTransport({required String databaseUrl})
      : _baseUrl = databaseUrl.trim().replaceAll(RegExp(r'/$'), '');

  final String _baseUrl;
  final http.Client _client = http.Client();
  Timer? _pushTimer;
  bool _disposed = false;

  bool get isConfigured =>
      _baseUrl.startsWith('https://') && _baseUrl.contains('firebase');

  void startAutoPush({
    required String roomCode,
    required Map<String, dynamic> Function() snapshotBuilder,
    Duration interval = const Duration(seconds: 2),
  }) {
    stop();
    if (!isConfigured) return;
    _pushTimer = Timer.periodic(interval, (_) {
      if (!_disposed) {
        unawaited(pushMatchSnapshot(roomCode, snapshotBuilder()));
      }
    });
  }

  Future<bool> pushMatchSnapshot(
    String roomCode,
    Map<String, dynamic> snapshot,
  ) async {
    if (!isConfigured) return false;
    try {
      final uri = Uri.parse('$_baseUrl/matches/${roomCode.toUpperCase()}.json');
      final res = await _client
          .put(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(snapshot),
          )
          .timeout(const Duration(seconds: 4));
      return res.statusCode >= 200 && res.statusCode < 300;
    } catch (_) {
      // Offline-resilient: match keeps running locally and retries next tick.
      return false;
    }
  }

  void stop() {
    _pushTimer?.cancel();
    _pushTimer = null;
  }

  void dispose() {
    _disposed = true;
    stop();
    _client.close();
  }
}
