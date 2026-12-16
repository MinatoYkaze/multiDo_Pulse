import 'dart:async';
import 'package:audioplayers/audioplayers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../theme/theme_controller.dart';

/// Low-latency audio effects manager powering the "Audio Reactive FX" setting.
///
/// Uses dedicated pre-configured [AudioPlayer] instances per sound effect in
/// [PlayerMode.lowLatency] so taps play without stop/re-prepare stalls.
class AudioFxService {
  AudioFxService(this._ref) {
    final ctx = AudioContext(
      android: const AudioContextAndroid(
        isSpeakerphoneOn: false,
        stayAwake: false,
        contentType: AndroidContentType.sonification,
        usageType: AndroidUsageType.assistanceSonification,
        audioFocus: AndroidAudioFocus.none,
      ),
      iOS: AudioContextIOS(
        category: AVAudioSessionCategory.ambient,
        options: const {
          AVAudioSessionOptions.mixWithOthers,
        },
      ),
    );
    _chime = _initPlayer(ctx);
    _pop = _initPlayer(ctx);
  }

  AudioFxService._noop(this._ref)
      : _chime = null,
        _pop = null;

  final Ref _ref;
  late final AudioPlayer? _chime;
  late final AudioPlayer? _pop;

  static AudioPlayer? _initPlayer(AudioContext ctx) {
    try {
      final p = AudioPlayer();
      unawaited(p.setPlayerMode(PlayerMode.lowLatency).catchError((_) {}));
      unawaited(p.setReleaseMode(ReleaseMode.stop).catchError((_) {}));
      unawaited(p.setAudioContext(ctx).catchError((_) {}));
      return p;
    } catch (_) {
      return null;
    }
  }

  bool get _enabled {
    try {
      return _ref.read(prefsProvider).audioFx;
    } catch (_) {
      return false;
    }
  }

  /// High-pitch pleasant completion chime.
  Future<void> playChime() async {
    try {
      if (!_enabled) return;
      await _chime?.play(AssetSource('sounds/chime.wav'), volume: 0.9);
    } catch (_) {}
  }

  /// Subtle tactile click/pop for UI actions.
  Future<void> playPop() async {
    try {
      if (!_enabled) return;
      await _pop?.play(AssetSource('sounds/pop.wav'), volume: 0.75);
    } catch (_) {}
  }

  void dispose() {
    try {
      _chime?.dispose();
    } catch (_) {}
    try {
      _pop?.dispose();
    } catch (_) {}
  }
}

final audioFxProvider = Provider<AudioFxService>((ref) {
  try {
    final service = AudioFxService(ref);
    ref.onDispose(service.dispose);
    return service;
  } catch (_) {
    return AudioFxService._noop(ref);
  }
});
