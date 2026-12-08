import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';

import 'package:dreamisle/src/rust/models.dart';

/// Display-synced (60/120/144Hz) Ticker clock interpolator with output-latency compensation.
///
/// Rust pushes lossless watch clock anchors (~2 Hz while playing + immediate on Play/Pause/Seek/Load).
/// This interpolator:
/// - Rejects stale anchors via monotonic `(generation, seq)` gating
/// - Subtracts `outputLatencyMs` so karaoke highlighting matches heard audio
/// - Immediately halts Ticker whenever authoritative `PlaybackSnapshot.status != playing`
/// - Uses ZERO Dart timers
class PlaybackClock {
  final Stopwatch _stopwatch = Stopwatch()..start();
  late final Ticker _ticker;

  /// Smoothly interpolated, output-latency-compensated playback position in ms.
  final ValueNotifier<double> positionMs = ValueNotifier<double>(0.0);

  /// Active lyric line index derived from `positionMs` via binary search.
  final ValueNotifier<int> activeLyricIndex = ValueNotifier<int>(-1);

  BigInt _generation = BigInt.zero;
  BigInt _lastSeq = BigInt.zero;
  double _anchorHeardMs = 0.0;
  int _anchorUs = 0;
  double _durationMs = 0.0;
  int _outputLatencyMs = 40;
  bool _isPlaying = false;
  double _speed = 0.0;

  /// Smooth phase correction residual folded out gradually to prevent backward micro-jitter.
  double _phaseResidualMs = 0.0;

  List<LyricLine> _lyrics = const [];

  PlaybackClock() {
    _ticker = Ticker(_onTick);
  }

  double get durationMs => _durationMs;
  int get outputLatencyMs => _outputLatencyMs;
  bool get isPlaying => _isPlaying;

  void updateLyrics(List<LyricLine> lyrics) {
    _lyrics = lyrics;
    _updateLyricIndex(positionMs.value);
  }

  /// Authoritative safety guard invoked whenever a PlaybackSnapshot arrives:
  /// guarantees the Ticker NEVER keeps drifting if state transitioned to Paused/Stopped/Loading/Error.
  void syncStatus(PlaybackSnapshot snap) {
    final dur = snap.durationMs.toDouble();
    if (dur > 0) {
      _durationMs = dur;
    }
    if (snap.status != PlaybackStatus.playing) {
      _isPlaying = false;
      _speed = 0.0;
      _phaseResidualMs = 0.0;
      if (_ticker.isActive) {
        _ticker.stop();
      }
      if (snap.status == PlaybackStatus.stopped) {
        positionMs.value = 0.0;
        _anchorHeardMs = 0.0;
        _updateLyricIndex(0.0);
      }
    }
  }

  /// Apply an authoritative low-frequency clock anchor pushed from Rust.
  void applyAnchor(PlaybackClockEvent ev) {
    // Reject stale out-of-order anchors (allow generation reset to 0 on clear/stop)
    if (ev.generation != BigInt.zero && ev.generation < _generation) {
      return;
    }
    if (ev.generation == _generation &&
        ev.seq != BigInt.zero &&
        ev.seq < _lastSeq) {
      return;
    }

    final nowUs = _stopwatch.elapsedMicroseconds;
    final rawPos = ev.positionMs.toDouble();
    final dur = ev.durationMs.toDouble();
    final latency = ev.outputLatencyMs;

    // Compensate for actual audio pipeline output latency only while playing
    final targetHeard = ev.isPlaying
        ? (rawPos - latency).clamp(0.0, dur > 0 ? dur : double.infinity)
        : rawPos.clamp(0.0, dur > 0 ? dur : double.infinity);

    final sameGen = ev.generation == _generation;
    final wasPlaying = _isPlaying;
    final cur = positionMs.value;
    final diff = targetHeard - cur;

    _generation = ev.generation;
    if (ev.seq > _lastSeq || !sameGen) {
      _lastSeq = ev.seq;
    }
    _durationMs = dur;
    _outputLatencyMs = latency;
    _isPlaying = ev.isPlaying;
    _speed = ev.speed;
    _anchorHeardMs = targetHeard;
    _anchorUs = nowUs;

    if (!sameGen || !ev.isPlaying || !wasPlaying || diff.abs() > 140.0) {
      // Snap immediately on track change, seek, pause, resume, or large drift
      _phaseResidualMs = 0.0;
      positionMs.value = targetHeard;
      _updateLyricIndex(targetHeard);
    } else {
      // Fold small anchor drift smoothly over subsequent vsync frames (zero backward stutter)
      _phaseResidualMs = cur - targetHeard;
    }

    if (_isPlaying && !_ticker.isActive) {
      _ticker.start();
    } else if (!_isPlaying && _ticker.isActive) {
      _ticker.stop();
    }
  }

  void _onTick(Duration _) {
    if (!_isPlaying) {
      if (_ticker.isActive) _ticker.stop();
      return;
    }

    final elapsedMs = (_stopwatch.elapsedMicroseconds - _anchorUs) / 1000.0;
    // Exponentially decay phase residual (~120ms convergence)
    _phaseResidualMs *= 0.88;
    if (_phaseResidualMs.abs() < 0.2) {
      _phaseResidualMs = 0.0;
    }

    var next = _anchorHeardMs + elapsedMs * _speed + _phaseResidualMs;
    if (_durationMs > 0) {
      next = next.clamp(0.0, _durationMs);
    } else if (next < 0) {
      next = 0.0;
    }

    // Keep monotonic forward motion during normal playback to guarantee zero karaoke flicker
    if (next >= positionMs.value || (positionMs.value - next) > 140.0) {
      positionMs.value = next;
      _updateLyricIndex(next);
    }
  }

  void _updateLyricIndex(double posMs) {
    final nextIdx = _binarySearchLyric(_lyrics, posMs);
    if (nextIdx != activeLyricIndex.value) {
      activeLyricIndex.value = nextIdx;
    }
  }

  static int _binarySearchLyric(List<LyricLine> lines, double posMs) {
    if (lines.isEmpty || lines.first.isStatic) return -1;
    if (posMs < lines.first.timeMs.toDouble()) return -1;
    var low = 0;
    var high = lines.length - 1;
    var res = 0;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (lines[mid].timeMs.toDouble() <= posMs) {
        res = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return res;
  }

  void dispose() {
    _ticker.dispose();
    positionMs.dispose();
    activeLyricIndex.dispose();
  }
}
