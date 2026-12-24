import 'dart:async';
import 'dart:math' as math;
import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_compass/flutter_compass.dart';
import 'package:geolocator/geolocator.dart';

import '../core/anti_cheat.dart';
import '../core/game_engine.dart';
import '../core/geo_math.dart';
import '../core/models.dart';
import '../services/match_transport.dart';
import '../services/person_detector_service.dart';
import '../services/sound_fx_service.dart';
import '../widgets/tactical_map_view.dart';
import '../widgets/weapon_hud_painter.dart';

class MatchScreen extends StatefulWidget {
  const MatchScreen({
    super.key,
    required this.playerName,
    required this.roomCode,
    this.firebaseDbUrl = '',
  });

  final String playerName;
  final String roomCode;
  final String firebaseDbUrl;

  @override
  State<MatchScreen> createState() => _MatchScreenState();
}

class _MatchScreenState extends State<MatchScreen> {
  static const _fallbackCenter = GeoCoord(22.5726, 88.3639);

  late CampusRoyaleEngine _engine;
  final SoundFxService _sfx = SoundFxService();
  final PersonDetectorService _detector = PersonDetectorService();
  FirebaseRtdbTransport? _transport;
  CameraController? _cameraCtrl;
  StreamSubscription<Position>? _posSub;
  StreamSubscription<CompassEvent>? _compassSub;
  Timer? _gameLoop;

  bool _mapExpanded = false;
  bool _cameraReady = false;
  bool _gpsLocked = false;
  bool _isHoldingRevive = false;
  List<DetectedPersonBox> _detectedPersons = const [];
  double _muzzleFlash = 0.0;
  double _recoilOffset = 0.0;
  double _hitMarker = 0.0;
  bool _lastHitHeadshot = false;
  String? _statusToast;
  double _statusToastTimer = 0.0;
  DateTime _lastShotAt = DateTime.fromMillisecondsSinceEpoch(0);
  double _manualHeading = 0.0;
  int _mapRefreshCounter = 0;
  double _swayPhase = 0.0;
  Timer? _autoFireTimer;
  final ValueNotifier<int> _mapTick = ValueNotifier<int>(0);

  @override
  void initState() {
    super.initState();
    _engine = CampusRoyaleEngine(
      roomCode: widget.roomCode,
      arenaCenter: _fallbackCenter,
      localPlayerName: widget.playerName,
    );
    _initTransport();
    unawaited(_sfx.init());
    unawaited(_detector.init());
    unawaited(_initSensors());
    unawaited(_initCamera());
    _startGameLoop();
  }

  void _initTransport() {
    if (widget.firebaseDbUrl.isEmpty) return;
    _transport = FirebaseRtdbTransport(databaseUrl: widget.firebaseDbUrl);
    _transport!.startAutoPush(
      roomCode: widget.roomCode,
      snapshotBuilder: _engine.toSnapshotJson,
    );
  }

  Future<void> _initCamera() async {
    try {
      final cams = await availableCameras();
      if (cams.isEmpty) return;
      final rear = cams.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => cams.first,
      );
      final ctrl = CameraController(
        rear,
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup: ImageFormatGroup.yuv420,
      );
      await ctrl.initialize();
      if (!mounted) {
        await ctrl.dispose();
        return;
      }
      final sensorDeg = rear.sensorOrientation;
      unawaited(
        ctrl.startImageStream((image) {
          if (_mapExpanded || !_detector.shouldAcceptFrame()) return;
          unawaited(
            _detector
                .processFrame(image, sensorOrientationDeg: sensorDeg)
                .then((boxes) {
              if (boxes != null && mounted) {
                setState(() => _detectedPersons = boxes);
              }
            }),
          );
        }),
      );
      setState(() {
        _cameraCtrl = ctrl;
        _cameraReady = true;
      });
    } catch (_) {
      // Gracefully falls back to dark tactical HUD if camera unavailable/denied.
    }
  }

  Future<void> _initSensors() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (enabled) {
        var perm = await Geolocator.checkPermission();
        if (perm == LocationPermission.denied) {
          perm = await Geolocator.requestPermission();
        }
        if (perm == LocationPermission.always ||
            perm == LocationPermission.whileInUse) {
          final current = await Geolocator.getCurrentPosition(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
            ),
          );
          if (mounted) {
            final realPos = GeoCoord(current.latitude, current.longitude);
            setState(() {
              _gpsLocked = true;
              _engine = CampusRoyaleEngine(
                roomCode: widget.roomCode,
                arenaCenter: realPos,
                localPlayerName: widget.playerName,
              );
              _engine.updateLocalTelemetry(
                position: realPos,
                headingDeg: _manualHeading,
                accuracyM: current.accuracy,
                speedMps: math.max(0, current.speed),
                mockFlag: current.isMocked,
              );
            });
          }
          _posSub = Geolocator.getPositionStream(
            locationSettings: const LocationSettings(
              accuracy: LocationAccuracy.high,
              distanceFilter: 2,
            ),
          ).listen((pos) {
            _engine.updateLocalTelemetry(
              position: GeoCoord(pos.latitude, pos.longitude),
              headingDeg: _manualHeading,
              accuracyM: pos.accuracy,
              speedMps: math.max(0, pos.speed),
              mockFlag: pos.isMocked,
            );
          });
        }
      }
    } catch (_) {
      // Continues in playable indoor/fallback GPS demo mode.
    }

    try {
      _compassSub = FlutterCompass.events?.listen((event) {
        final h = event.heading;
        if (h != null && h.isFinite) {
          _manualHeading = (h + 360) % 360;
          _engine.localPlayer.headingDeg = _manualHeading;
        }
      });
    } catch (_) {}
  }

  void _startGameLoop() {
    const dt = 0.05; // 20 Hz UI/logic loop
    _gameLoop = Timer.periodic(const Duration(milliseconds: 50), (_) {
      if (!mounted) return;
      _engine.tick(dt);
      final pickedLoot = _engine.tryPickupNearbyLoot();
      if (pickedLoot != null) {
        HapticFeedback.mediumImpact();
        unawaited(_sfx.playPing());
        _showToast('LOOTED ${pickedLoot.label}');
      }
      if (_isHoldingRevive) {
        final nearby = _findKnockedAllyInRange();
        if (nearby != null) {
          final wasKnocked = nearby.status == PlayerStatus.knocked;
          _engine.tryReviveNearbyAlly(dt);
          if (wasKnocked && nearby.status == PlayerStatus.alive) {
            _isHoldingRevive = false;
            HapticFeedback.vibrate();
            unawaited(_sfx.playReviveDone());
            _showToast('REVIVED ${nearby.name}!');
          }
        } else {
          _isHoldingRevive = false;
        }
      }
      _mapRefreshCounter += 1;
      if (_mapRefreshCounter >= 10) {
        // Refresh mini-map/full-map at 2 Hz instead of 20 Hz.
        _mapRefreshCounter = 0;
        _mapTick.value += 1;
      }
      setState(() {
        _swayPhase += dt * 1.4;
        _muzzleFlash = math.max(0.0, _muzzleFlash - dt * 11.0);
        _recoilOffset = math.max(0.0, _recoilOffset - dt * 7.0);
        _hitMarker = math.max(0.0, _hitMarker - dt * 3.5);
        if (_statusToastTimer > 0) {
          _statusToastTimer = math.max(0.0, _statusToastTimer - dt);
          if (_statusToastTimer == 0) _statusToast = null;
        }
      });
    });
  }

  void _showToast(String msg) {
    setState(() {
      _statusToast = msg;
      _statusToastTimer = 1.8;
    });
  }

  PlayerState? _findKnockedAllyInRange({double radiusM = 6.0}) {
    final self = _engine.localPlayer;
    if (self.status != PlayerStatus.alive) return null;
    for (final p in _engine.players.values) {
      if (p.id == self.id || p.teamId != self.teamId) continue;
      if (p.status != PlayerStatus.knocked) continue;
      if (GeoMath.haversineMeters(self.position, p.position) <= radiusM) {
        return p;
      }
    }
    return null;
  }

  void _fire() {
    final now = DateTime.now();
    final minInterval = _engine.localPlayer.weapon.fireIntervalMs;
    if (now.difference(_lastShotAt).inMilliseconds < minInterval) return;
    _lastShotAt = now;

    final wasReloading = _engine.isReloading;
    final visionTarget = PersonDetectorService.crosshairTarget(_detectedPersons);
    final outcome = _engine.fireLocalWeapon(visionTarget: visionTarget);
    if (!outcome.fired) {
      HapticFeedback.lightImpact();
      if (!wasReloading && _engine.isReloading) {
        unawaited(_sfx.playReload());
      } else {
        unawaited(_sfx.playEmpty());
      }
      if (outcome.blockedReason != null) _showToast(outcome.blockedReason!);
      return;
    }

    HapticFeedback.heavyImpact();
    unawaited(_sfx.playShot(_engine.localPlayer.weaponId));
    if (!wasReloading && _engine.isReloading) {
      unawaited(_sfx.playReload());
    }
    setState(() {
      _muzzleFlash = 1.0;
      _recoilOffset = _engine.localPlayer.weapon.recoilKick;
    });

    if (outcome.didHit) {
      HapticFeedback.vibrate();
      unawaited(_sfx.playHit(isHeadshot: outcome.isHeadshot));
      setState(() {
        _hitMarker = 1.0;
        _lastHitHeadshot = outcome.isHeadshot;
      });
      final label = outcome.isElimination
          ? 'ELIMINATED ${outcome.hitTargetName}!'
          : outcome.isKnock
              ? 'KNOCKED ${outcome.hitTargetName}!'
              : '${outcome.isHeadshot ? "HEADSHOT " : ""}-${outcome.damage} HP • ${outcome.distanceM.toStringAsFixed(0)}m';
      _showToast(label);
    }
  }

  void _startAutoFire() {
    _fire();
    _autoFireTimer?.cancel();
    final intervalMs = _engine.localPlayer.weapon.fireIntervalMs;
    _autoFireTimer = Timer.periodic(
      Duration(milliseconds: math.max(85, intervalMs)),
      (_) {
        if (!mounted || _engine.status != MatchStatus.active) {
          _stopAutoFire();
          return;
        }
        _fire();
      },
    );
  }

  void _stopAutoFire() {
    _autoFireTimer?.cancel();
    _autoFireTimer = null;
  }

  void _onHorizontalAimDrag(DragUpdateDetails d) {
    setState(() {
      _manualHeading = (_manualHeading + d.delta.dx * 0.45 + 360) % 360;
      _engine.localPlayer.headingDeg = _manualHeading;
    });
  }

  @override
  void dispose() {
    _stopAutoFire();
    _gameLoop?.cancel();
    _posSub?.cancel();
    _compassSub?.cancel();
    _cameraCtrl?.dispose();
    _detector.dispose();
    unawaited(_sfx.dispose());
    _mapTick.dispose();
    _transport?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final self = _engine.localPlayer;
    final zone = _engine.zone;
    final outsideZone = _engine.isOutsideZone(self.position);
    final antiCheat = AntiCheatGuard.evaluate(self);
    final accent = Color(self.weapon.accentHex);

    final enemies = _engine.players.values
        .where((p) => p.teamId != self.teamId && p.status != PlayerStatus.eliminated)
        .toList();
    final airdrops = _engine.loot
        .where((l) => !l.claimed && l.type == LootType.airdrop)
        .toList();

    final shakeX = (math.sin(_recoilOffset * 18) * _recoilOffset * 4.5);
    final shakeY = _recoilOffset * 5.5;

    final damageArcRel = _engine.lastIncomingDamageBearingDeg == null
        ? 0.0
        : GeoMath.wrapAngleDeltaDeg(
            _engine.lastIncomingDamageBearingDeg!,
            self.headingDeg,
          );

    return Scaffold(
      backgroundColor: const Color(0xFF06090F),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // 1. Background layer: either AR Camera Preview or full Tactical Map.
          if (_mapExpanded)
            ValueListenableBuilder<int>(
              valueListenable: _mapTick,
              builder: (_, _, _) => RepaintBoundary(
                child: TacticalMapView(engine: _engine, isMiniMap: false),
              ),
            )
          else
            GestureDetector(
              onHorizontalDragUpdate: _onHorizontalAimDrag,
              child: Transform.translate(
                offset: Offset(shakeX, shakeY),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (_cameraReady && _cameraCtrl != null)
                      RepaintBoundary(
                        child: CameraPreview(_cameraCtrl!),
                      )
                    else
                      Container(
                        decoration: const BoxDecoration(
                          gradient: RadialGradient(
                            colors: [Color(0xFF14213D), Color(0xFF05080F)],
                            radius: 1.0,
                          ),
                        ),
                      ),
                    // Subtle tactical vignette.
                    Container(
                      decoration: BoxDecoration(
                        gradient: RadialGradient(
                          colors: [
                            Colors.transparent,
                            outsideZone
                                ? const Color(0xFF1D4ED8).withValues(alpha: 0.45)
                                : Colors.black.withValues(alpha: 0.42),
                          ],
                          radius: 1.05,
                        ),
                      ),
                    ),
                    // Live on-device AI person detection bounding boxes.
                    if (_detectedPersons.isNotEmpty)
                      CustomPaint(
                        painter: PersonBoxesPainter(boxes: _detectedPersons),
                      ),
                    // Photorealistic FPS weapon viewmodel + sway + muzzle flash + brass shell.
                    RealisticWeaponOverlay(
                      weapon: self.weapon,
                      muzzleFlashAlpha: _muzzleFlash,
                      recoilOffset: _recoilOffset,
                      swayPhase: _swayPhase,
                    ),
                    // Crosshair reticle + hit marker + damage arc.
                    CustomPaint(
                      painter: TacticalReticlePainter(
                        accentColor: accent,
                        hitMarkerAlpha: _hitMarker,
                        isHeadshotHit: _lastHitHeadshot,
                        recoilSpread: _recoilOffset,
                        damageArcAlpha: (_engine.lastIncomingDamageTimerSec / 2.0)
                            .clamp(0.0, 1.0),
                        damageArcRelativeDeg: damageArcRel,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // 2. Top HUD Bar: Alive, Kills, Room, Zone Timer, Map Toggle.
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  child: Row(
                    children: [
                      _HudBadge(
                        label: 'ALIVE',
                        value: '${_engine.aliveCount}',
                        color: const Color(0xFF10B981),
                      ),
                      const SizedBox(width: 6),
                      _HudBadge(
                        label: 'KILLS',
                        value: '${self.kills}',
                        color: const Color(0xFFEF4444),
                      ),
                      const SizedBox(width: 6),
                      _HudBadge(
                        label: zone.isShrinking ? 'SHRINK' : 'P${zone.phase}',
                        value: '${zone.phaseTimeLeftSec.clamp(0, 999).toStringAsFixed(0)}s',
                        color: const Color(0xFF3B82F6),
                      ),
                      const Spacer(),
                      GestureDetector(
                        onTap: () {
                          setState(() {
                            _detector.toggleEnabled();
                            if (!_detector.isEnabled) {
                              _detectedPersons = const [];
                            }
                          });
                        },
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: Colors.black54,
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: !_detector.isEnabled
                                  ? Colors.white38
                                  : _gpsLocked
                                      ? Colors.greenAccent
                                      : Colors.amber,
                            ),
                          ),
                          child: Text(
                            '${widget.roomCode} • ${_detector.statusLabel}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 9,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton.filledTonal(
                        onPressed: () => setState(() => _sfx.toggleMute()),
                        icon: Icon(
                          _sfx.isMuted ? Icons.volume_off : Icons.volume_up,
                          size: 18,
                        ),
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black87,
                          foregroundColor:
                              _sfx.isMuted ? Colors.white38 : Colors.amber,
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton.filledTonal(
                        onPressed: () => setState(() => _mapExpanded = !_mapExpanded),
                        icon: Icon(_mapExpanded ? Icons.videocam : Icons.map, size: 18),
                        style: IconButton.styleFrom(
                          backgroundColor: Colors.black87,
                          foregroundColor: const Color(0xFF38BDF8),
                        ),
                      ),
                    ],
                  ),
                ),
                // Compass bearing tape in AR view.
                if (!_mapExpanded)
                  CompassTapeWidget(
                    headingDeg: self.headingDeg,
                    selfPos: self.position,
                    enemies: enemies,
                    airdrops: airdrops,
                  ),
                // Anti-cheat / Safety warning banner.
                if (!antiCheat.canFire && antiCheat.reason != null)
                  Container(
                    margin: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    decoration: BoxDecoration(
                      color: const Color(0xFFDC2626).withValues(alpha: 0.9),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      antiCheat.reason!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
              ],
            ),
          ),

          // 3. Kill Feed (top-left below compass).
          Positioned(
            left: 12,
            top: 110,
            child: IgnorePointer(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: _engine.killFeed.take(3).map((e) {
                  return Container(
                    margin: const EdgeInsets.only(bottom: 4),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.65),
                      borderRadius: BorderRadius.circular(6),
                      border: Border(
                        left: BorderSide(
                          color: e.isHeadshot
                              ? const Color(0xFFEF4444)
                              : e.isZone
                                  ? const Color(0xFF3B82F6)
                                  : const Color(0xFFFACC15),
                          width: 3,
                        ),
                      ),
                    ),
                    child: Text(
                      e.message,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  );
                }).toList(),
              ),
            ),
          ),

          // 4. Floating corner mini-map in AR mode.
          if (!_mapExpanded)
            Positioned(
              right: 12,
              top: 110,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Container(
                  width: 118,
                  height: 118,
                  decoration: BoxDecoration(
                    border: Border.all(color: Colors.white38, width: 1.5),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: RepaintBoundary(
                    child: ValueListenableBuilder<int>(
                      valueListenable: _mapTick,
                      builder: (_, _, _) => TacticalMapView(
                        engine: _engine,
                        isMiniMap: true,
                        onTap: () => setState(() => _mapExpanded = true),
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // 5. Center hit / status toast.
          if (_statusToast != null)
            Positioned(
              left: 32,
              right: 32,
              bottom: 185,
              child: IgnorePointer(
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.78),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: accent),
                    ),
                    child: Text(
                      _statusToast!,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ),
              ),
            ),

          // 6. Bottom Controls: Tactical Pings, Weapon Switch, HP/Armor, FIRE!
          Positioned(
            left: 12,
            right: 12,
            bottom: 16,
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Hold-to-Revive button (appears automatically near a knocked squadmate).
                  Builder(
                    builder: (_) {
                      final knockedAlly = _findKnockedAllyInRange();
                      if (knockedAlly == null) return const SizedBox.shrink();
                      final pct = (knockedAlly.reviveProgress * 100).round();
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: GestureDetector(
                          onLongPressStart: (_) {
                            setState(() => _isHoldingRevive = true);
                            HapticFeedback.selectionClick();
                          },
                          onLongPressEnd: (_) =>
                              setState(() => _isHoldingRevive = false),
                          onLongPressCancel: () =>
                              setState(() => _isHoldingRevive = false),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 10,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0xFFF59E0B).withValues(alpha: 0.92),
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: Colors.white, width: 1.5),
                            ),
                            child: Column(
                              children: [
                                Text(
                                  _isHoldingRevive
                                      ? 'REVIVING ${knockedAlly.name}... $pct%'
                                      : 'HOLD TO REVIVE ${knockedAlly.name}',
                                  style: const TextStyle(
                                    color: Colors.black,
                                    fontSize: 12,
                                    fontWeight: FontWeight.w900,
                                    letterSpacing: 1.1,
                                  ),
                                ),
                                const SizedBox(height: 5),
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(6),
                                  child: LinearProgressIndicator(
                                    value: knockedAlly.reviveProgress,
                                    minHeight: 6,
                                    backgroundColor: Colors.black26,
                                    valueColor: const AlwaysStoppedAnimation<Color>(
                                      Color(0xFF10B981),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                  // 1-Tap Tactical Callout Ping Bar (replaces heavy voice backend!).
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _PingChip(
                          label: 'Enemy!',
                          color: const Color(0xFFEF4444),
                          onTap: () {
                            _engine.sendPing(PingType.enemy, 'ENEMY SPOTTED!');
                            unawaited(_sfx.playPing());
                          },
                        ),
                        _PingChip(
                          label: 'Revive!',
                          color: const Color(0xFFF59E0B),
                          onTap: () {
                            _engine.sendPing(PingType.revive, 'NEED REVIVE!');
                            unawaited(_sfx.playPing());
                          },
                        ),
                        _PingChip(
                          label: 'Zone!',
                          color: const Color(0xFF3B82F6),
                          onTap: () {
                            _engine.sendPing(PingType.zone, 'MOVE TO ZONE!');
                            unawaited(_sfx.playPing());
                          },
                        ),
                        _PingChip(
                          label: 'Drop Crate',
                          color: const Color(0xFFFACC15),
                          onTap: () {
                            _engine.spawnAirdrop();
                            unawaited(_sfx.playPing());
                          },
                        ),
                        _PingChip(
                          label: 'Medkit (${self.medkits})',
                          color: const Color(0xFF10B981),
                          onTap: () {
                            if (!_engine.useMedkit()) _showToast('No medkit needed/left');
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  // HP + Armor bars.
                  Row(
                    children: [
                      Expanded(
                        child: _StatBar(
                          label: 'HP ${self.hp}',
                          ratio: self.hp / self.maxHp,
                          color: self.hp < 35
                              ? const Color(0xFFEF4444)
                              : const Color(0xFF10B981),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: _StatBar(
                          label: 'ARMOR ${self.armor}',
                          ratio: (self.armor / 100.0).clamp(0.0, 1.0),
                          color: const Color(0xFF38BDF8),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  // Weapon Selector + Reload + FIRE Trigger.
                  Row(
                    children: [
                      Expanded(
                        child: SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: WeaponSpec.arsenal.map((w) {
                              final selected = w.id == self.weaponId;
                              return Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ChoiceChip(
                                  label: Text(w.shortName),
                                  selected: selected,
                                  showCheckmark: false,
                                  visualDensity: VisualDensity.compact,
                                  labelPadding: const EdgeInsets.symmetric(horizontal: 4),
                                  onSelected: (_) =>
                                      setState(() => _engine.switchWeapon(w.id)),
                                  selectedColor: Color(w.accentHex),
                                  backgroundColor: Colors.black87,
                                  labelStyle: TextStyle(
                                    color: selected ? Colors.black : Colors.white70,
                                    fontSize: 10,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                      IconButton.filled(
                        onPressed: () {
                          final wasReloading = _engine.isReloading;
                          _engine.startReload();
                          if (!wasReloading && _engine.isReloading) {
                            unawaited(_sfx.playReload());
                          }
                        },
                        icon: const Icon(Icons.refresh, size: 20),
                        style: IconButton.styleFrom(
                          backgroundColor: const Color(0xFF1E293B),
                          foregroundColor: Colors.white,
                        ),
                      ),
                      const SizedBox(width: 8),
                      GestureDetector(
                        onTapDown: (_) => _startAutoFire(),
                        onTapUp: (_) => _stopAutoFire(),
                        onTapCancel: _stopAutoFire,
                        child: Container(
                          width: 84,
                          height: 54,
                          decoration: BoxDecoration(
                            color: accent,
                            borderRadius: BorderRadius.circular(16),
                            boxShadow: [
                              BoxShadow(
                                color: accent.withValues(alpha: 0.55),
                                blurRadius: 16,
                              ),
                            ],
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Text(
                                'FIRE',
                                style: TextStyle(
                                  color: Colors.black,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 14,
                                  letterSpacing: 1.2,
                                ),
                              ),
                              Text(
                                _engine.isReloading
                                    ? 'RLD...'
                                    : '${self.ammoInMag}/${self.reserveAmmo}',
                                style: const TextStyle(
                                  color: Colors.black87,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),

          // 7. Victory / Defeat Overlay.
          if (_engine.status == MatchStatus.victory ||
              _engine.status == MatchStatus.defeated)
            Container(
              color: Colors.black.withValues(alpha: 0.8),
              child: Center(
                child: Container(
                  margin: const EdgeInsets.all(24),
                  padding: const EdgeInsets.all(24),
                  decoration: BoxDecoration(
                    color: const Color(0xFF0F172A),
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: _engine.status == MatchStatus.victory
                          ? const Color(0xFFFACC15)
                          : const Color(0xFFEF4444),
                      width: 2,
                    ),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        _engine.status == MatchStatus.victory
                            ? 'VICTORY ROYALE'
                            : 'ELIMINATED',
                        style: TextStyle(
                          color: _engine.status == MatchStatus.victory
                              ? const Color(0xFFFACC15)
                              : const Color(0xFFEF4444),
                          fontSize: 26,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 2,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Text(
                        'Kills: ${self.kills}  •  Damage: ${self.damageDealt}  •  Room: ${widget.roomCode}',
                        style: const TextStyle(color: Colors.white70, fontSize: 13),
                      ),
                      const SizedBox(height: 20),
                      ElevatedButton(
                        onPressed: () => Navigator.of(context).pop(),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: const Color(0xFF38BDF8),
                          foregroundColor: Colors.black,
                        ),
                        child: const Text(
                          'BACK TO LOBBY',
                          style: TextStyle(fontWeight: FontWeight.w900),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _HudBadge extends StatelessWidget {
  const _HudBadge({
    required this.label,
    required this.value,
    required this.color,
  });

  final String label;
  final String value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.8)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$label ',
            style: TextStyle(
              color: color,
              fontSize: 10,
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }
}

class _PingChip extends StatelessWidget {
  const _PingChip({
    required this.label,
    required this.color,
    required this.onTap,
  });

  final String label;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ActionChip(
        onPressed: onTap,
        label: Text(label),
        backgroundColor: Colors.black.withValues(alpha: 0.75),
        side: BorderSide(color: color.withValues(alpha: 0.8)),
        labelStyle: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
        visualDensity: VisualDensity.compact,
      ),
    );
  }
}

class _StatBar extends StatelessWidget {
  const _StatBar({
    required this.label,
    required this.ratio,
    required this.color,
  });

  final String label;
  final double ratio;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 18,
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: Colors.white24),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          FractionallySizedBox(
            widthFactor: ratio.clamp(0.0, 1.0),
            child: Container(color: color.withValues(alpha: 0.85)),
          ),
          Center(
            child: Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.w900,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
