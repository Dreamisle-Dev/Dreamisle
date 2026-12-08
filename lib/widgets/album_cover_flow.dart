import 'dart:io';
import 'dart:math' as math;

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:dreamisle/src/rust/api/player_api.dart' as api;
import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// Apple Liquid Glass 3D Cover Flow Album Wall aligned with `img2.png`:
/// - Header uses translucent Liquid Glass pills (`GlassToggle.button`, `DreamGlassTextField`, `GlassIconButton`)
/// - Concave 3D amphitheater perspective (`rotateY`, depth scaling, subtle depth shading)
/// - Spinning grooved vinyl disc peeking cleanly from right of center album
/// - Flush glossy floor reflection + Liquid Glass flipped tracklist (`DreamScrollBehavior`, zero scrollbar)
/// - Crisp title, coral "正在播放" capsule, Liquid Glass action pills, and sleek capsule scrubber
class AlbumCoverFlowOverlay extends StatefulWidget {
  final PlayerController controller;
  final bool isCompact;

  const AlbumCoverFlowOverlay({
    super.key,
    required this.controller,
    required this.isCompact,
  });

  @override
  State<AlbumCoverFlowOverlay> createState() => _AlbumCoverFlowOverlayState();
}

class _AlbumCoverFlowOverlayState extends State<AlbumCoverFlowOverlay>
    with TickerProviderStateMixin {
  TrackSource _source = TrackSource.local;
  String _search = '';
  final TextEditingController _searchCtrl = TextEditingController();

  double _pos = 0.0;
  double _target = 0.0;
  double _vel = 0.0;
  bool _dragging = false;
  bool _flipped = false;
  late final Ticker _springTicker;
  Duration _lastTick = Duration.zero;
  late final AnimationController _vinylSpin;

  bool _loadingOnline = false;
  List<OnlineAlbumItem> _onlineAlbums = [];
  final Map<String, List<Track>> _onlineTracksCache = {};
  bool _loadingOnlineTracks = false;
  int _onlineReqSeq = 0;

  bool _hasSyncedInitialAlbum = false;
  int _lastLocalCount = 0;

  static final double _tanh1 = _tanh(1.85);
  static final double _tanhZ = _tanh(2.1);

  static double _tanh(double x) {
    final e2x = math.exp(2.0 * x);
    return (e2x - 1.0) / (e2x + 1.0);
  }

  @override
  void initState() {
    super.initState();
    _springTicker = createTicker(_onSpringTick);
    _vinylSpin = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 16),
    );
    if (widget.controller.isPlaying) {
      _vinylSpin.repeat();
    }
    widget.controller.coverRevision.addListener(_onCoverRevision);
    _syncToCurrentAlbum();
  }

  void _onCoverRevision() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(covariant AlbumCoverFlowOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.coverRevision.removeListener(_onCoverRevision);
      widget.controller.coverRevision.addListener(_onCoverRevision);
    }
    _syncVinylSpin();
    if (_source == TrackSource.local) {
      final list = _filteredLocalAlbums();
      if (!_hasSyncedInitialAlbum && list.isNotEmpty) {
        _syncToCurrentAlbum();
      } else if (list.length != _lastLocalCount) {
        _lastLocalCount = list.length;
        final maxIdx = list.isEmpty ? 0.0 : (list.length - 1).toDouble();
        _pos = _pos.clamp(0.0, maxIdx);
        _target = _target.clamp(0.0, maxIdx);
      }
    }
  }

  void _syncVinylSpin() {
    final shouldSpin = widget.controller.isPlaying && !_flipped;
    if (shouldSpin && !_vinylSpin.isAnimating) {
      _vinylSpin.repeat();
    } else if (!shouldSpin && _vinylSpin.isAnimating) {
      _vinylSpin.stop(canceled: false);
    }
  }

  void _onSpringTick(Duration elapsed) {
    final dt = _lastTick == Duration.zero
        ? 0.016
        : ((elapsed - _lastTick).inMicroseconds / 1e6).clamp(0.004, 0.032);
    _lastTick = elapsed;

    if (_dragging) {
      _springTicker.stop();
      _lastTick = Duration.zero;
      return;
    }

    const stiffness = 175.0;
    const damping = 23.5;
    final force = (_target - _pos) * stiffness;
    _vel += (force - _vel * damping) * dt;
    _pos += _vel * dt;

    if ((_target - _pos).abs() < 0.0015 && _vel.abs() < 0.003) {
      _pos = _target;
      _vel = 0.0;
      _springTicker.stop();
      _lastTick = Duration.zero;
    }
    if (mounted) setState(() {});
  }

  void _animateTo(double target, int count) {
    if (count <= 0) return;
    _target = target.clamp(0.0, (count - 1).toDouble());
    if (widget.controller.settings.performanceMode) {
      _pos = _target;
      _vel = 0.0;
      setState(() {});
      return;
    }
    if (!_springTicker.isActive) {
      _lastTick = Duration.zero;
      _springTicker.start();
    }
    setState(() {});
  }

  void _syncToCurrentAlbum() {
    final list = _filteredLocalAlbums();
    _lastLocalCount = list.length;
    if (list.isEmpty) return;
    _hasSyncedInitialAlbum = true;
    final cur = widget.controller.currentTrack;
    if (cur == null || cur.source != TrackSource.local) return;
    final albumKey = (cur.album ?? '').trim().toLowerCase();
    final idx = list.indexWhere((a) => a.key == albumKey);
    if (idx >= 0) {
      _pos = idx.toDouble();
      _target = _pos;
    }
  }

  Future<void> _switchSource(TrackSource src) async {
    if (_source == src) return;
    setState(() {
      _source = src;
      _pos = 0.0;
      _target = 0.0;
      _vel = 0.0;
      _flipped = false;
    });
    if (src != TrackSource.local) {
      await _loadOnlineAlbums(src);
    }
  }

  Future<void> _loadOnlineAlbums(TrackSource src) async {
    final seq = ++_onlineReqSeq;
    setState(() => _loadingOnline = true);
    try {
      await PlayerController.ensureFrbReady();
      if (_search.trim().isNotEmpty) {
        final res = await api.onlineSearch(
          source: src,
          query: _search.trim(),
          kind: 'albums',
          page: 1,
          pageSize: 30,
        );
        if (mounted && _source == src && seq == _onlineReqSeq) {
          setState(() {
            _onlineAlbums = res.albums;
            _pos = 0.0;
            _target = 0.0;
          });
        }
      } else {
        final res = await api.onlineExplore(source: src);
        if (mounted && _source == src && seq == _onlineReqSeq) {
          setState(() {
            _onlineAlbums = res.albums;
            _pos = 0.0;
            _target = 0.0;
          });
        }
      }
    } catch (e) {
      widget.controller.showToast('加载在线专辑失败: $e');
    } finally {
      if (mounted && seq == _onlineReqSeq) {
        setState(() => _loadingOnline = false);
      }
    }
  }

  Future<List<Track>> _ensureOnlineAlbumTracks(OnlineAlbumItem album) async {
    final key = '${album.source.name}:${album.id}';
    if (_onlineTracksCache.containsKey(key)) {
      return _onlineTracksCache[key]!;
    }
    setState(() => _loadingOnlineTracks = true);
    try {
      await PlayerController.ensureFrbReady();
      final tracks = await api.onlineAlbumTracks(
        source: album.source,
        albumId: album.id,
      );
      _onlineTracksCache[key] = tracks;
      return tracks;
    } catch (e) {
      widget.controller.showToast('获取专辑曲目失败: $e');
      return [];
    } finally {
      if (mounted) setState(() => _loadingOnlineTracks = false);
    }
  }

  List<AlbumGroup> _filteredLocalAlbums() {
    final q = _search.trim().toLowerCase();
    final all = widget.controller.albums;
    if (q.isEmpty) return all;
    return all.where((a) {
      final name = a.isUnknown ? '未知专辑' : a.name.toLowerCase();
      return name.contains(q) || a.artist.toLowerCase().contains(q);
    }).toList();
  }

  void _step(int delta, int count) {
    if (count == 0) return;
    _flipped = false;
    final next = (_target.round() + delta).clamp(0, count - 1).toDouble();
    _animateTo(next, count);
  }

  @override
  void dispose() {
    widget.controller.coverRevision.removeListener(_onCoverRevision);
    _springTicker.dispose();
    _vinylSpin.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _syncVinylSpin();
    final tokens = DreamTokens.of(context);
    final perf = widget.controller.settings.performanceMode;
    final quality = DreamGlassQualityScope.resolve(
      context,
      performanceMode: perf,
    );
    final pillSettings = resolveDreamGlassSettings(
      level: DreamGlassLevel.pill,
      isLight: tokens.isLight,
      quality: quality,
    );

    final localAlbums = _filteredLocalAlbums();
    final itemCount =
        _source == TrackSource.local ? localAlbums.length : _onlineAlbums.length;
    final activeIdx =
        itemCount == 0 ? 0 : _pos.round().clamp(0, itemCount - 1);

    final activeLocal =
        _source == TrackSource.local && itemCount > 0 ? localAlbums[activeIdx] : null;
    final activeOnline =
        _source != TrackSource.local && itemCount > 0 ? _onlineAlbums[activeIdx] : null;

    final currentTrack = widget.controller.currentTrack;
    final isCurrentPlaying = currentTrack != null &&
        ((activeLocal != null &&
                currentTrack.source == TrackSource.local &&
                ((currentTrack.album ?? '').trim().toLowerCase() ==
                        activeLocal.key ||
                    (activeLocal.isUnknown &&
                        (currentTrack.album ?? '').trim().isEmpty))) ||
            (activeOnline != null &&
                currentTrack.albumId == activeOnline.id));

    final padDigits = itemCount >= 100 ? 3 : 2;
    final counterStr =
        '${(activeIdx + 1).toString().padLeft(padDigits, '0')} / ${itemCount.toString().padLeft(padDigits, '0')}';

    return Padding(
      padding: EdgeInsets.only(bottom: widget.isCompact ? 132 : 130),
      child: Column(
        children: [
          // Full-width Liquid Glass Header matching img2.png
          Padding(
            padding: EdgeInsets.fromLTRB(
              widget.isCompact ? 16 : 32,
              widget.isCompact ? 6 : 12,
              widget.isCompact ? 16 : 32,
              6,
            ),
            child: Row(
              children: [
                Icon(CupertinoIcons.music_albums, size: 19, color: tokens.ink1),
                const SizedBox(width: 8),
                Text(
                  '专辑',
                  style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.2,
                    color: tokens.ink1,
                  ),
                ),
                const SizedBox(width: 10),
                DreamGlassSurface(
                  level: DreamGlassLevel.ultraThin,
                  borderRadius: 14,
                  performanceMode: perf,
                  provideGlassScope: false,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 3.5,
                  ),
                  child: Text(
                    '$itemCount 张专辑',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: tokens.ink2,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
                if (!widget.isCompact) ...[
                  const SizedBox(width: 10),
                  _GlassSourcePills(
                    source: _source,
                    tokens: tokens,
                    quality: quality,
                    settings: pillSettings,
                    onSelect: _switchSource,
                  ),
                ],
                const Spacer(),
                SizedBox(
                  width: widget.isCompact ? 156 : 224,
                  child: DreamGlassTextField(
                    controller: _searchCtrl,
                    placeholder: '搜索专辑或歌手...',
                    prefixIcon: CupertinoIcons.search,
                    height: 32,
                    borderRadius: 16,
                    performanceMode: perf,
                    onChanged: (v) {
                      setState(() {
                        _search = v;
                        _pos = 0.0;
                        _target = 0.0;
                        _flipped = false;
                      });
                    },
                    onClear: () {
                      setState(() {
                        _search = '';
                        _pos = 0.0;
                        _target = 0.0;
                        _flipped = false;
                      });
                      if (_source != TrackSource.local) {
                        _loadOnlineAlbums(_source);
                      }
                    },
                    onSubmitted: (_) {
                      if (_source != TrackSource.local) {
                        _loadOnlineAlbums(_source);
                      }
                    },
                  ),
                ),
                if (itemCount > 0) ...[
                  const SizedBox(width: 14),
                  Text(
                    counterStr,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w500,
                      color: tokens.ink3,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
                const SizedBox(width: 10),
                GlassIconButton(
                  icon: Icon(CupertinoIcons.xmark, color: tokens.ink2),
                  size: 32,
                  iconSize: 14,
                  useOwnLayer: true,
                  quality: quality,
                  settings: pillSettings,
                  style: GlassButtonStyle.filled,
                  onPressed: () =>
                      widget.controller.setOverlay(ActiveOverlay.none),
                ),
              ],
            ),
          ),

          if (widget.isCompact)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 2, 16, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: _GlassSourcePills(
                  source: _source,
                  tokens: tokens,
                  quality: quality,
                  settings: pillSettings,
                  onSelect: _switchSource,
                ),
              ),
            ),

          // Main 3D Cover Flow Stage
          Expanded(
            child: _loadingOnline
                ? Center(
                    child: GlassProgressIndicator.circular(
                      size: 28,
                      color: tokens.accent,
                      useOwnLayer: true,
                      quality: quality,
                    ),
                  )
                : itemCount == 0
                    ? Center(
                        child: Icon(
                          CupertinoIcons.music_albums,
                          size: 48,
                          color: tokens.ink4,
                        ),
                      )
                    : Listener(
                        onPointerSignal: (ev) {
                          if (ev is PointerScrollEvent && !_flipped) {
                            _step(ev.scrollDelta.dy > 0 ? 1 : -1, itemCount);
                          }
                        },
                        child: GestureDetector(
                          behavior: HitTestBehavior.translucent,
                          onHorizontalDragStart: (_) {
                            if (_flipped) return;
                            _dragging = true;
                            _vel = 0.0;
                          },
                          onHorizontalDragUpdate: (d) {
                            if (_flipped) return;
                            setState(() {
                              _pos = (_pos - d.delta.dx / 185.0)
                                  .clamp(0.0, (itemCount - 1).toDouble());
                              _target = _pos;
                            });
                          },
                          onHorizontalDragEnd: (d) {
                            if (_flipped) return;
                            _dragging = false;
                            final vPx = d.primaryVelocity ?? 0.0;
                            final flick = (-vPx / 900.0).clamp(-1.8, 1.8);
                            final snapped = (_pos + flick)
                                .round()
                                .clamp(0, itemCount - 1)
                                .toDouble();
                            _animateTo(snapped, itemCount);
                          },
                          child: LayoutBuilder(
                            builder: (context, box) {
                              final cardSize = math
                                  .min(box.maxHeight * 0.64, box.maxWidth * 0.34)
                                  .clamp(184.0, 268.0);
                              return _buildCoverFlowStage(
                                tokens,
                                perf,
                                quality,
                                box,
                                cardSize,
                                itemCount,
                                activeIdx,
                                localAlbums,
                                isCurrentPlaying,
                              );
                            },
                          ),
                        ),
                      ),
          ),

          // Bottom Dock: Title, coral "正在播放" capsule, subtitle, Liquid Glass action pills, sleek scrubber
          if (itemCount > 0)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 14),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          activeLocal != null
                              ? (activeLocal.isUnknown ? '未知专辑' : activeLocal.name)
                              : (activeOnline?.name ?? ''),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20.5,
                            fontWeight: FontWeight.w700,
                            letterSpacing: -0.2,
                            color: tokens.ink1,
                          ),
                        ),
                      ),
                      if (isCurrentPlaying) ...[
                        const SizedBox(width: 9),
                        DecoratedBox(
                          decoration: ShapeDecoration(
                            color: tokens.accent.withValues(alpha: 0.14),
                            shape: RoundedSuperellipseBorder(
                              borderRadius: BorderRadius.circular(10),
                              side: BorderSide(
                                color: tokens.accent.withValues(alpha: 0.28),
                                width: 0.8,
                              ),
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2.5,
                            ),
                            child: Text(
                              '正在播放',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: tokens.accent,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    _subtitleFor(activeLocal, activeOnline),
                    style: TextStyle(fontSize: 13, color: tokens.ink3),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      DreamGlassButton(
                        variant: DreamButtonVariant.filled,
                        icon: const Icon(CupertinoIcons.play_fill, size: 14),
                        label: '播放专辑',
                        padding: const EdgeInsets.symmetric(
                          horizontal: 20,
                          vertical: 9,
                        ),
                        performanceMode: perf,
                        onPressed: () async {
                          if (activeLocal != null) {
                            await widget.controller.setQueueAndPlay(
                              tracks: activeLocal.tracks,
                              startIndex: 0,
                              activeQueue: ActiveQueueInfo(
                                kind: ActiveQueueKind.album,
                                id: activeLocal.key,
                                title: activeLocal.isUnknown
                                    ? '未知专辑'
                                    : activeLocal.name,
                              ),
                              sortMode: SortMode.album,
                            );
                          } else if (activeOnline != null) {
                            final tracks =
                                await _ensureOnlineAlbumTracks(activeOnline);
                            if (tracks.isNotEmpty) {
                              await widget.controller.setQueueAndPlay(
                                tracks: tracks,
                                startIndex: 0,
                                activeQueue: ActiveQueueInfo(
                                  kind: ActiveQueueKind.online,
                                  id: activeOnline.id,
                                  title: activeOnline.name,
                                ),
                                sortMode: SortMode.album,
                              );
                            }
                          }
                        },
                      ),
                      const SizedBox(width: 10),
                      DreamGlassButton(
                        variant: _flipped
                            ? DreamButtonVariant.tinted
                            : DreamButtonVariant.glass,
                        icon: Icon(
                          _flipped
                              ? CupertinoIcons.music_albums
                              : CupertinoIcons.list_bullet,
                          size: 14,
                        ),
                        label: _flipped ? '封面' : '曲目单',
                        padding: const EdgeInsets.symmetric(
                          horizontal: 18,
                          vertical: 9,
                        ),
                        performanceMode: perf,
                        onPressed: () async {
                          if (!_flipped && activeOnline != null) {
                            await _ensureOnlineAlbumTracks(activeOnline);
                          }
                          if (mounted) setState(() => _flipped = !_flipped);
                        },
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: Row(
                      children: [
                        GlassIconButton(
                          icon: Icon(CupertinoIcons.chevron_left,
                              color: tokens.ink2),
                          size: 30,
                          iconSize: 13.5,
                          useOwnLayer: true,
                          quality: quality,
                          settings: pillSettings,
                          style: GlassButtonStyle.filled,
                          onPressed: () => _step(-1, itemCount),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: _RefinedCapsuleScrubber(
                            value: itemCount <= 1
                                ? 0.0
                                : (_pos / (itemCount - 1)).clamp(0.0, 1.0),
                            enabled: itemCount > 1,
                            tokens: tokens,
                            onChanged: (r) {
                              _dragging = true;
                              setState(() {
                                _flipped = false;
                                _pos = r * (itemCount - 1);
                                _target = _pos;
                              });
                            },
                            onChangeEnd: (r) {
                              _dragging = false;
                              final snapped = (r * (itemCount - 1))
                                  .round()
                                  .clamp(0, itemCount - 1)
                                  .toDouble();
                              _animateTo(snapped, itemCount);
                            },
                          ),
                        ),
                        const SizedBox(width: 12),
                        GlassIconButton(
                          icon: Icon(CupertinoIcons.chevron_right,
                              color: tokens.ink2),
                          size: 30,
                          iconSize: 13.5,
                          useOwnLayer: true,
                          quality: quality,
                          settings: pillSettings,
                          style: GlassButtonStyle.filled,
                          onPressed: () => _step(1, itemCount),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildCoverFlowStage(
    DreamTokens tokens,
    bool perf,
    GlassQuality quality,
    BoxConstraints box,
    double cardSize,
    int itemCount,
    int activeIdx,
    List<AlbumGroup> localAlbums,
    bool isCurrentPlaying,
  ) {
    final compact = box.maxWidth < 760;
    final leftCenterGap = cardSize * (compact ? 0.68 : 0.76);
    final rightCenterGap = cardSize * (compact ? 0.78 : 0.90);
    final stackStep = cardSize * (compact ? 0.25 : 0.30);
    const maxAngleRad = 56.0 * math.pi / 180.0;

    final centerX = box.maxWidth / 2;
    final centerY = box.maxHeight * 0.44;
    final reflH = cardSize * 0.31;

    final visible = <int>[];
    final minI = (activeIdx - 4).clamp(0, itemCount - 1);
    final maxI = (activeIdx + 4).clamp(0, itemCount - 1);
    for (int i = minI; i <= maxI; i++) {
      if (i != activeIdx) visible.add(i);
    }
    visible.sort((a, b) => (b - _pos).abs().compareTo((a - _pos).abs()));
    visible.add(activeIdx);

    return Stack(
      clipBehavior: Clip.none,
      children: [
        // Elliptical stage floor glow
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: box.maxHeight * 0.44,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  center: const Alignment(0, -0.15),
                  radius: 0.85,
                  colors: [
                    tokens.isLight
                        ? const Color(0x102B2336)
                        : const Color(0x3D000000),
                    tokens.isLight
                        ? const Color(0x052B2336)
                        : const Color(0x16000000),
                    const Color(0x00000000),
                  ],
                  stops: const [0.0, 0.52, 1.0],
                ),
              ),
            ),
          ),
        ),

        ...visible.map((idx) {
          final d = idx - _pos;
          final absD = d.abs();
          final sign = d < 0 ? -1.0 : (d > 0 ? 1.0 : 0.0);
          final isCenter = idx == activeIdx && absD < 0.35;

          final smooth1 = _tanh(absD * 1.85) / _tanh1;
          final zCurve = (_tanh(absD * 2.1) / _tanhZ).clamp(0.0, 1.0);

          final sideGap = d > 0 && !_flipped ? rightCenterGap : leftCenterGap;
          final x = sign *
              (stackStep * absD +
                  (sideGap - stackStep) * smooth1.clamp(0.0, 1.04));

          final rotY = sign * maxAngleRad * smooth1.clamp(0.0, 1.0);
          final depthScale =
              (1.03 - 0.16 * zCurve - absD * 0.014).clamp(0.68, 1.03);
          final opacity =
              absD > 3.4 ? (1.0 - (absD - 3.4) / 1.2).clamp(0.0, 1.0) : 1.0;
          final shadeAlpha = (zCurve * 0.32 + (absD - 1.0).clamp(0.0, 4.0) * 0.04)
              .clamp(0.0, 0.40);

          final matrix = Matrix4.identity()
            ..setEntry(3, 2, 0.00105)
            ..rotateY(rotY)
            ..scaleByDouble(depthScale, depthScale, depthScale, 1.0);

          final localAlbum = _source == TrackSource.local ? localAlbums[idx] : null;
          final onlineAlbum =
              _source != TrackSource.local ? _onlineAlbums[idx] : null;

          String? coverPath;
          String? coverUrl;
          if (localAlbum != null) {
            coverPath = localAlbum.coverPath ??
                (localAlbum.tracks.isNotEmpty
                    ? widget.controller
                        .getCachedCover(localAlbum.tracks.first, maxSize: 400)
                    : null);
            coverUrl = localAlbum.artworkUrl;
          } else if (onlineAlbum != null) {
            coverUrl = onlineAlbum.coverUrl;
          }

          return Positioned(
            left: centerX - cardSize / 2 + x,
            top: centerY - cardSize * 0.54,
            width: cardSize,
            height: cardSize + reflH + 6,
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                onTap: () {
                  if (!isCenter) {
                    _flipped = false;
                    _animateTo(idx.toDouble(), itemCount);
                  } else {
                    setState(() => _flipped = !_flipped);
                    if (_flipped && onlineAlbum != null) {
                      _ensureOnlineAlbumTracks(onlineAlbum);
                    }
                  }
                },
                child: Opacity(
                  opacity: opacity,
                  child: Transform(
                    alignment: Alignment.center,
                    transform: matrix,
                    child: Column(
                      children: [
                        SizedBox(
                          width: cardSize,
                          height: cardSize,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              if (isCenter && !_flipped)
                                Positioned(
                                  right: -cardSize * 0.25,
                                  top: cardSize * 0.05,
                                  width: cardSize * 0.90,
                                  height: cardSize * 0.90,
                                  child: IgnorePointer(
                                    child: AnimatedBuilder(
                                      animation: _vinylSpin,
                                      builder: (_, child) => Transform.rotate(
                                        angle: isCurrentPlaying
                                            ? _vinylSpin.value * 2 * math.pi
                                            : 0.0,
                                        child: child,
                                      ),
                                      child: CustomPaint(
                                        painter: _PeekVinylPainter(
                                          tokens: tokens,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              DecoratedBox(
                                decoration: ShapeDecoration(
                                  shape: RoundedSuperellipseBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  shadows: [
                                    BoxShadow(
                                      color: tokens.discShadow.withValues(
                                        alpha: isCenter ? 0.34 : 0.16,
                                      ),
                                      blurRadius: isCenter ? 32 : 16,
                                      offset: Offset(0, isCenter ? 16 : 10),
                                    ),
                                  ],
                                ),
                                child: SizedBox(
                                  width: cardSize,
                                  height: cardSize,
                                  child: isCenter && _flipped
                                      ? _buildTracklistBack(
                                          tokens,
                                          perf,
                                          quality,
                                          localAlbum,
                                          onlineAlbum,
                                        )
                                      : ClipRSuperellipse(
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          child: ColoredBox(
                                            color: tokens.discBase,
                                            child: Stack(
                                              fit: StackFit.expand,
                                              children: [
                                                _coverImage(
                                                  tokens,
                                                  coverPath,
                                                  coverUrl,
                                                ),
                                                if (shadeAlpha > 0.01)
                                                  ColoredBox(
                                                    color: const Color(0xFF140D1D)
                                                        .withValues(
                                                      alpha: shadeAlpha,
                                                    ),
                                                  ),
                                                DecoratedBox(
                                                  decoration: ShapeDecoration(
                                                    shape:
                                                        RoundedSuperellipseBorder(
                                                      borderRadius:
                                                          BorderRadius.circular(
                                                              12),
                                                      side: BorderSide(
                                                        color: CupertinoColors
                                                            .white
                                                            .withValues(
                                                          alpha: isCenter
                                                              ? 0.38
                                                              : 0.16,
                                                        ),
                                                        width: 0.9,
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 3),
                        if (!(_flipped && isCenter))
                          SizedBox(
                            width: cardSize,
                            height: reflH,
                            child: ShaderMask(
                              blendMode: BlendMode.dstIn,
                              shaderCallback: (rect) => const LinearGradient(
                                begin: Alignment.topCenter,
                                end: Alignment.bottomCenter,
                                colors: [
                                  Color(0x40000000),
                                  Color(0x16000000),
                                  Color(0x00000000),
                                ],
                                stops: [0.0, 0.45, 1.0],
                              ).createShader(rect),
                              child: ClipRSuperellipse(
                                borderRadius: BorderRadius.circular(12),
                                child: Transform(
                                  alignment: Alignment.center,
                                  transform:
                                      Matrix4.diagonal3Values(1.0, -1.0, 1.0),
                                  child: ColoredBox(
                                    color: tokens.discBase,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        _coverImage(tokens, coverPath, coverUrl),
                                        if (shadeAlpha > 0.01)
                                          ColoredBox(
                                            color: const Color(0xFF140D1D)
                                                .withValues(
                                              alpha: shadeAlpha * 0.8,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildTracklistBack(
    DreamTokens tokens,
    bool perf,
    GlassQuality quality,
    AlbumGroup? localAlbum,
    OnlineAlbumItem? onlineAlbum,
  ) {
    final List<Track> tracks;
    if (localAlbum != null) {
      tracks = localAlbum.tracks;
    } else if (onlineAlbum != null) {
      final key = '${onlineAlbum.source.name}:${onlineAlbum.id}';
      tracks = _onlineTracksCache[key] ?? const [];
    } else {
      tracks = const [];
    }

    return DreamGlassSurface(
      level: DreamGlassLevel.elevated,
      borderRadius: 12,
      performanceMode: perf,
      child: _loadingOnlineTracks
          ? Center(
              child: GlassProgressIndicator.circular(
                size: 24,
                color: tokens.accent,
                useOwnLayer: true,
                quality: quality,
              ),
            )
          : ScrollConfiguration(
              behavior: const DreamScrollBehavior(),
              child: ListView.builder(
                padding:
                    const EdgeInsets.symmetric(vertical: 8, horizontal: 6),
                itemCount: tracks.length,
                itemBuilder: (context, i) {
                  final t = tracks[i];
                  final playing = widget.controller.currentTrack?.id == t.id;
                  return DreamPressable(
                    borderRadius: 9,
                    onTap: () async {
                      await widget.controller.setQueueAndPlay(
                        tracks: tracks,
                        startIndex: i,
                        activeQueue: ActiveQueueInfo(
                          kind: localAlbum != null
                              ? ActiveQueueKind.album
                              : ActiveQueueKind.online,
                          id: localAlbum?.key ?? onlineAlbum?.id,
                          title: localAlbum != null
                              ? (localAlbum.isUnknown ? '未知专辑' : localAlbum.name)
                              : (onlineAlbum?.name ?? '专辑'),
                        ),
                        sortMode: SortMode.album,
                      );
                    },
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        color: playing ? tokens.rowOn : const Color(0x00000000),
                        shape: RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.circular(9),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 7.5,
                        ),
                        child: Row(
                          children: [
                            SizedBox(
                              width: 22,
                              child: Text(
                                '${i + 1}',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: playing ? tokens.accent : tokens.ink4,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                            Expanded(
                              child: Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: playing
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: playing ? tokens.accent : tokens.ink1,
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              formatDurationMs(t.durationMs),
                              style: TextStyle(
                                fontSize: 11.5,
                                color: tokens.ink4,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
    );
  }

  Widget _coverImage(DreamTokens tokens, String? path, String? url) {
    if (path != null && path.isNotEmpty) {
      return Image.file(
        File(path),
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _coverFallback(tokens),
      );
    }
    if (url != null && url.isNotEmpty) {
      return Image.network(
        url,
        fit: BoxFit.cover,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _coverFallback(tokens),
      );
    }
    return _coverFallback(tokens);
  }

  Widget _coverFallback(DreamTokens tokens) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF4E3B8C), Color(0xFF241A3E)],
        ),
      ),
      child: Center(
        child: Icon(
          CupertinoIcons.music_albums,
          size: 52,
          color: CupertinoColors.white.withValues(alpha: 0.35),
        ),
      ),
    );
  }

  String _subtitleFor(AlbumGroup? local, OnlineAlbumItem? online) {
    if (local != null) {
      final parts = <String>[];
      if (local.isVariousArtists) {
        parts.add('群星合辑');
      } else if (local.artist.isNotEmpty) {
        parts.add(local.artist);
      }
      if (local.year != null) parts.add('${local.year}');
      parts.add('${local.tracks.length} 首');
      return parts.join(' · ');
    }
    if (online != null) {
      final parts = <String>[online.artist];
      if (online.year != null) parts.add('${online.year}');
      if (online.trackCount != null) parts.add('${online.trackCount} 首');
      return parts.join(' · ');
    }
    return '';
  }
}

class _GlassSourcePills extends StatelessWidget {
  final TrackSource source;
  final DreamTokens tokens;
  final GlassQuality quality;
  final LiquidGlassSettings settings;
  final ValueChanged<TrackSource> onSelect;

  const _GlassSourcePills({
    required this.source,
    required this.tokens,
    required this.quality,
    required this.settings,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final items = [
      (TrackSource.local, '本地'),
      (TrackSource.netease, '网易云'),
      (TrackSource.qqMusic, 'QQ音乐'),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: items.map((item) {
        final active = source == item.$1;
        return Padding(
          padding: const EdgeInsets.only(right: 6),
          child: GlassToggle.button(
            value: active,
            onChanged: (_) => onSelect(item.$1),
            label: item.$2,
            activeColor: tokens.accent,
            minHeight: 28,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            labelStyle: TextStyle(
              fontFamily: kDreamFontFamily,
              fontFamilyFallback: kDreamFontFallback,
              fontSize: 12,
              fontWeight: active ? FontWeight.w600 : FontWeight.w500,
            ),
            useOwnLayer: !active,
            quality: active ? null : quality,
            settings: active ? null : settings,
            semanticsInMutuallyExclusiveGroup: true,
          ),
        );
      }).toList(),
    );
  }
}

class _RefinedCapsuleScrubber extends StatefulWidget {
  final double value;
  final bool enabled;
  final DreamTokens tokens;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  const _RefinedCapsuleScrubber({
    required this.value,
    required this.enabled,
    required this.tokens,
    required this.onChanged,
    required this.onChangeEnd,
  });

  @override
  State<_RefinedCapsuleScrubber> createState() =>
      _RefinedCapsuleScrubberState();
}

class _RefinedCapsuleScrubberState extends State<_RefinedCapsuleScrubber> {
  final ValueNotifier<bool> _hovered = ValueNotifier<bool>(false);
  bool _dragging = false;

  @override
  void dispose() {
    _hovered.dispose();
    super.dispose();
  }

  double _ratioFor(double dx, double width) {
    const thumbW = 32.0;
    final usable = (width - thumbW).clamp(1.0, width);
    return ((dx - thumbW / 2) / usable).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    const thumbW = 32.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final w = constraints.maxWidth;
        final usable = (w - thumbW).clamp(0.0, w);
        final left = widget.value.clamp(0.0, 1.0) * usable;

        return MouseRegion(
          cursor: widget.enabled
              ? (_dragging
                  ? SystemMouseCursors.grabbing
                  : SystemMouseCursors.click)
              : SystemMouseCursors.basic,
          onEnter: (_) => _hovered.value = true,
          onExit: (_) => _hovered.value = false,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: widget.enabled
                ? (d) {
                    final r = _ratioFor(d.localPosition.dx, w);
                    widget.onChanged(r);
                    widget.onChangeEnd(r);
                  }
                : null,
            onHorizontalDragStart: widget.enabled
                ? (d) {
                    setState(() => _dragging = true);
                    widget.onChanged(_ratioFor(d.localPosition.dx, w));
                  }
                : null,
            onHorizontalDragUpdate: widget.enabled
                ? (d) => widget.onChanged(_ratioFor(d.localPosition.dx, w))
                : null,
            onHorizontalDragEnd: widget.enabled
                ? (_) {
                    setState(() => _dragging = false);
                    widget.onChangeEnd(widget.value);
                  }
                : null,
            child: SizedBox(
              height: 24,
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  Container(
                    height: 3.5,
                    decoration: BoxDecoration(
                      color: widget.tokens.track,
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  ValueListenableBuilder<bool>(
                    valueListenable: _hovered,
                    builder: (_, isHovered, _) {
                      final thumbH = (isHovered || _dragging) ? 8.5 : 7.0;
                      return Positioned(
                        left: left,
                        child: AnimatedContainer(
                          duration: const Duration(milliseconds: 120),
                          width: thumbW,
                          height: thumbH,
                          decoration: BoxDecoration(
                            color: widget.tokens.playBg,
                            borderRadius: BorderRadius.circular(thumbH / 2),
                            boxShadow: [
                              BoxShadow(
                                color: widget.tokens.shadowSoft,
                                blurRadius: 6,
                                offset: const Offset(0, 2),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _PeekVinylPainter extends CustomPainter {
  final DreamTokens tokens;

  const _PeekVinylPainter({required this.tokens});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    canvas.drawCircle(
      center + const Offset(4, 10),
      radius * 0.97,
      Paint()
        ..color = tokens.discShadow.withValues(alpha: 0.42)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16),
    );

    canvas.drawCircle(center, radius, Paint()..color = tokens.discBase);

    final groovePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;
    int idx = 0;
    for (double r = radius * 0.24; r < radius - 1.5; r += 2.6) {
      groovePaint.color = idx.isEven ? tokens.discGrooveA : tokens.discGrooveB;
      canvas.drawCircle(center, r, groovePaint);
      idx++;
    }

    canvas.drawCircle(
      center,
      radius * 0.98,
      Paint()
        ..shader = const SweepGradient(
          colors: [
            Color(0x00FFFFFF),
            Color(0x22FFFFFF),
            Color(0x00FFFFFF),
            Color(0x14FFFFFF),
            Color(0x00FFFFFF),
          ],
          stops: [0.0, 0.12, 0.30, 0.68, 0.85],
          transform: GradientRotation(3.4),
        ).createShader(Rect.fromCircle(center: center, radius: radius)),
    );

    canvas.drawCircle(
      center,
      radius * 0.21,
      Paint()..color = tokens.accent.withValues(alpha: 0.72),
    );
    canvas.drawCircle(
      center,
      radius * 0.21,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.1
        ..color = CupertinoColors.white.withValues(alpha: 0.35),
    );
    canvas.drawCircle(
      center,
      radius * 0.075,
      Paint()..color = const Color(0xFF100E16),
    );
    canvas.drawCircle(
      center,
      radius - 0.5,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..color = tokens.discEdge,
    );
  }

  @override
  bool shouldRepaint(covariant _PeekVinylPainter oldDelegate) =>
      oldDelegate.tokens.isLight != tokens.isLight;
}
