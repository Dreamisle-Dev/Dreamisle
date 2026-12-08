import 'dart:ui';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:dreamisle/src/rust/api/player_api.dart' as api;
import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/state/player_controller.dart';
import 'package:dreamisle/theme/dream_tokens.dart';
import 'package:dreamisle/theme/liquid_glass_system.dart';

/// Built-in NetEase Cloud Music & QQ Music exploration and search stage styled with Liquid Glass:
/// - Source switch via standalone `GlassSegmentedControl`
/// - Sub-navigation via `GlassToggle.button` pills & `GlassIconButton` actions
/// - Loading feedback via `GlassProgressIndicator.circular`
/// - Zero desktop scrollbars via `DreamScrollBehavior`
class OnlineExploreOverlay extends StatefulWidget {
  final PlayerController controller;
  final bool isCompact;

  const OnlineExploreOverlay({
    super.key,
    required this.controller,
    required this.isCompact,
  });

  @override
  State<OnlineExploreOverlay> createState() => _OnlineExploreOverlayState();
}

class _OnlineExploreOverlayState extends State<OnlineExploreOverlay> {
  TrackSource _source = TrackSource.netease;
  String _tab = 'explore';
  final TextEditingController _searchCtrl = TextEditingController();
  String _query = '';
  bool _loading = false;
  String? _error;

  OnlineExploreResult _explore =
      const OnlineExploreResult(playlists: [], albums: [], tracks: []);
  List<OnlinePlaylistItem> _myPlaylists = [];
  OnlineSearchResult _searchRes = const OnlineSearchResult(
    tracks: [],
    albums: [],
    playlists: [],
    hasMore: false,
  );
  int _page = 1;

  String? _detailTitle;
  String? _detailSubtitle;
  List<Track> _detailTracks = [];
  bool _loadingDetail = false;

  int _reqSeq = 0;

  @override
  void initState() {
    super.initState();
    _loadCurrentView();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadCurrentView({bool loadMore = false}) async {
    final seq = ++_reqSeq;
    setState(() {
      _loading = true;
      _error = null;
      if (!loadMore) _page = 1;
    });

    try {
      await PlayerController.ensureFrbReady();
      final q = _query.trim();
      if (q.isEmpty) {
        if (_tab == 'myPlaylists') {
          final list = await api.onlineUserPlaylists(source: _source);
          if (mounted && seq == _reqSeq) {
            setState(() => _myPlaylists = list);
          }
        } else {
          final res = await api.onlineExplore(source: _source);
          if (mounted && seq == _reqSeq) {
            setState(() => _explore = res);
          }
        }
      } else {
        final nextPage = loadMore ? _page + 1 : 1;
        final kind = (_tab == 'albums' || _tab == 'playlists') ? _tab : 'tracks';
        final res = await api.onlineSearch(
          source: _source,
          query: q,
          kind: kind,
          page: nextPage,
          pageSize: 30,
        );
        if (mounted && seq == _reqSeq) {
          setState(() {
            _page = nextPage;
            if (loadMore) {
              _searchRes = OnlineSearchResult(
                tracks: [..._searchRes.tracks, ...res.tracks],
                albums: [..._searchRes.albums, ...res.albums],
                playlists: [..._searchRes.playlists, ...res.playlists],
                hasMore: res.hasMore,
              );
            } else {
              _searchRes = res;
            }
          });
        }
      }
    } catch (e) {
      if (mounted && seq == _reqSeq) {
        setState(() => _error = e.toString());
      }
    } finally {
      if (mounted && seq == _reqSeq) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _openPlaylistDetail(OnlinePlaylistItem pl) async {
    setState(() {
      _detailTitle = pl.name;
      _detailSubtitle = pl.creator;
      _detailTracks = [];
      _loadingDetail = true;
      _error = null;
    });
    try {
      await PlayerController.ensureFrbReady();
      final tracks = await api.onlinePlaylistTracks(
        source: pl.source,
        playlistId: pl.id,
      );
      if (mounted) setState(() => _detailTracks = tracks);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loadingDetail = false);
    }
  }

  Future<void> _openAlbumDetail(OnlineAlbumItem alb) async {
    setState(() {
      _detailTitle = alb.name;
      _detailSubtitle = alb.artist;
      _detailTracks = [];
      _loadingDetail = true;
      _error = null;
    });
    try {
      await PlayerController.ensureFrbReady();
      final tracks = await api.onlineAlbumTracks(
        source: alb.source,
        albumId: alb.id,
      );
      if (mounted) setState(() => _detailTracks = tracks);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loadingDetail = false);
    }
  }

  void _switchSource(TrackSource src) {
    if (_source == src) return;
    setState(() {
      _source = src;
      _detailTitle = null;
      _detailTracks = [];
    });
    _loadCurrentView();
  }

  void _submitSearch(String value) {
    final trimmed = value.trim();
    setState(() {
      _query = trimmed;
      _detailTitle = null;
      if (trimmed.isEmpty) {
        if (_tab != 'explore' && _tab != 'myPlaylists') _tab = 'explore';
      } else {
        if (_tab != 'tracks' && _tab != 'albums' && _tab != 'playlists') {
          _tab = 'tracks';
        }
      }
    });
    _loadCurrentView();
  }

  @override
  Widget build(BuildContext context) {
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
    final hasQuery = _query.trim().isNotEmpty;

    final stage = Column(
      children: [
        // Top header bar
        Padding(
          padding: EdgeInsets.fromLTRB(
            widget.isCompact ? 14 : 28,
            widget.isCompact ? 8 : 14,
            widget.isCompact ? 14 : 28,
            10,
          ),
          child: Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(CupertinoIcons.globe, size: 19, color: tokens.ink1),
                  const SizedBox(width: 8),
                  Text(
                    '在线音源',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -0.2,
                      color: tokens.ink1,
                    ),
                  ),
                  const SizedBox(width: 14),
                  SizedBox(
                    width: 190,
                    child: GlassSegmentedControl(
                      segments: const [
                        GlassSegment(label: '网易云'),
                        GlassSegment(label: 'QQ音乐'),
                      ],
                      selectedIndex: _source == TrackSource.netease ? 0 : 1,
                      onSegmentSelected: (idx) => _switchSource(
                        idx == 0 ? TrackSource.netease : TrackSource.qqMusic,
                      ),
                      height: 32,
                      borderRadius: 16,
                      useOwnLayer: true,
                      quality: quality,
                      backgroundColor: tokens.glassRecessedFill,
                      indicatorColor: tokens.solidCardBg,
                      selectedTextStyle: TextStyle(
                        fontFamily: kDreamFontFamily,
                        fontFamilyFallback: kDreamFontFallback,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: tokens.ink1,
                      ),
                      unselectedTextStyle: TextStyle(
                        fontFamily: kDreamFontFamily,
                        fontFamilyFallback: kDreamFontFallback,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w500,
                        color: tokens.ink3,
                      ),
                    ),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: widget.isCompact ? 186 : 264,
                    child: DreamGlassTextField(
                      controller: _searchCtrl,
                      placeholder: '搜索单曲、专辑或歌单',
                      prefixIcon: CupertinoIcons.search,
                      height: 34,
                      borderRadius: 17,
                      performanceMode: perf,
                      onSubmitted: _submitSearch,
                      onClear: () => _submitSearch(''),
                    ),
                  ),
                  const SizedBox(width: 8),
                  GlassIconButton(
                    icon: const Icon(CupertinoIcons.refresh),
                    size: 36,
                    iconSize: 16,
                    iconColor: tokens.ink1,
                    useOwnLayer: !perf,
                    surfaceStyle: perf ? GlassSurfaceStyle.solid : null,
                    color: perf ? tokens.glassRecessedFill : null,
                    settings: perf ? null : pillSettings,
                    quality: perf ? null : quality,
                    onPressed: () => _loadCurrentView(),
                  ),
                  const SizedBox(width: 6),
                  GlassIconButton(
                    icon: const Icon(CupertinoIcons.xmark),
                    size: 36,
                    iconSize: 16,
                    iconColor: tokens.ink1,
                    useOwnLayer: !perf,
                    surfaceStyle: perf ? GlassSurfaceStyle.solid : null,
                    color: perf ? tokens.glassRecessedFill : null,
                    settings: perf ? null : pillSettings,
                    quality: perf ? null : quality,
                    onPressed: () =>
                        widget.controller.setOverlay(ActiveOverlay.none),
                  ),
                ],
              ),
            ],
          ),
        ),

        // Sub-bar: Detail header OR Liquid Glass mode pills
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: widget.isCompact ? 14 : 28,
          ),
          child: _detailTitle != null
              ? Row(
                  children: [
                    DreamGlassButton(
                      variant: DreamButtonVariant.glass,
                      icon: const Icon(CupertinoIcons.chevron_back, size: 15),
                      label: '返回',
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 7,
                      ),
                      performanceMode: perf,
                      onPressed: () => setState(() {
                        _detailTitle = null;
                        _detailTracks = [];
                      }),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _detailTitle!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w700,
                              color: tokens.ink1,
                            ),
                          ),
                          if (_detailSubtitle != null)
                            Text(
                              '$_detailSubtitle · ${_detailTracks.length} 首',
                              style:
                                  TextStyle(fontSize: 12, color: tokens.ink3),
                            ),
                        ],
                      ),
                    ),
                    if (_detailTracks.isNotEmpty)
                      DreamGlassButton(
                        variant: DreamButtonVariant.filled,
                        icon: const Icon(CupertinoIcons.play_fill, size: 14),
                        label: '播放全部',
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 8,
                        ),
                        performanceMode: perf,
                        onPressed: () => widget.controller.setQueueAndPlay(
                          tracks: _detailTracks,
                          startIndex: 0,
                          activeQueue: ActiveQueueInfo(
                            kind: ActiveQueueKind.online,
                            title: _detailTitle ?? '在线歌单',
                          ),
                          sortMode: SortMode.custom,
                        ),
                      ),
                  ],
                )
              : Align(
                  alignment: Alignment.centerLeft,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: hasQuery
                        ? [
                            _subTab(tokens, quality, 'tracks', '单曲'),
                            const SizedBox(width: 8),
                            _subTab(tokens, quality, 'albums', '专辑'),
                            const SizedBox(width: 8),
                            _subTab(tokens, quality, 'playlists', '歌单'),
                          ]
                        : [
                            _subTab(tokens, quality, 'explore', '发现'),
                            const SizedBox(width: 8),
                            _subTab(tokens, quality, 'myPlaylists', '我的歌单'),
                          ],
                  ),
                ),
        ),
        const SizedBox(height: 10),
        GlassDivider(thickness: 0.7, height: 1, color: tokens.hair),

        // Main Scrollable Content (desktop scrollbar suppressed)
        Expanded(
          child: ScrollConfiguration(
            behavior: const DreamScrollBehavior(),
            child: _buildBody(tokens, quality, perf, hasQuery),
          ),
        ),
      ],
    );

    return Padding(
      padding: EdgeInsets.only(bottom: widget.isCompact ? 132 : 130),
      child: perf
          ? ColoredBox(
              color: tokens.baseBg.withValues(alpha: 0.92),
              child: stage,
            )
          : ClipRect(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 26, sigmaY: 26),
                child: ColoredBox(
                  color: tokens.isLight
                      ? const Color(0x70F6F3FB)
                      : const Color(0x88140D1E),
                  child: stage,
                ),
              ),
            ),
    );
  }

  Widget _subTab(
    DreamTokens tokens,
    GlassQuality quality,
    String id,
    String label,
  ) {
    final active = _tab == id;
    return GlassToggle.button(
      value: active,
      label: label,
      activeColor: tokens.accent,
      minHeight: 30,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      surfaceStyle: GlassSurfaceStyle.solid,
      labelStyle: TextStyle(
        fontFamily: kDreamFontFamily,
        fontFamilyFallback: kDreamFontFallback,
        fontSize: 12.5,
        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
        color: active ? tokens.onAccent : tokens.ink2,
      ),
      onChanged: (_) {
        setState(() => _tab = id);
        _loadCurrentView();
      },
    );
  }

  Widget _buildBody(
    DreamTokens tokens,
    GlassQuality quality,
    bool perf,
    bool hasQuery,
  ) {
    if (_detailTitle != null) {
      if (_loadingDetail) {
        return Center(
          child: GlassProgressIndicator.circular(
            size: 28,
            strokeWidth: 2.6,
            color: tokens.accent,
            useOwnLayer: !perf,
            quality: quality,
          ),
        );
      }
      if (_error != null) return _errorView(tokens, perf, _error!);
      return _buildTrackList(tokens, quality, _detailTracks, _detailTitle!);
    }

    if (_loading && _page == 1) {
      return Center(
        child: GlassProgressIndicator.circular(
          size: 28,
          strokeWidth: 2.6,
          color: tokens.accent,
          useOwnLayer: !perf,
          quality: quality,
        ),
      );
    }
    if (_error != null) return _errorView(tokens, perf, _error!);

    if (!hasQuery) {
      if (_tab == 'myPlaylists') {
        if (_myPlaylists.isEmpty) {
          return Center(
            child: DreamGlassButton(
              variant: DreamButtonVariant.glass,
              icon: const Icon(CupertinoIcons.person_crop_circle, size: 17),
              label: '登录',
              performanceMode: perf,
              onPressed: () =>
                  widget.controller.setOverlay(ActiveOverlay.settings),
            ),
          );
        }
        return _buildPlaylistGrid(tokens, _myPlaylists);
      }

      return ListView(
        padding: EdgeInsets.all(widget.isCompact ? 14 : 28),
        children: [
          if (_explore.playlists.isNotEmpty) ...[
            Text(
              '推荐歌单',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: tokens.ink1,
              ),
            ),
            const SizedBox(height: 14),
            _buildCardWrap(
              _explore.playlists
                  .map(
                    (pl) => _CoverCard(
                      title: pl.name,
                      subtitle: pl.creator,
                      imageUrl: pl.coverUrl,
                      tokens: tokens,
                      onTap: () => _openPlaylistDetail(pl),
                    ),
                  )
                  .toList(),
            ),
            const SizedBox(height: 26),
          ],
          if (_explore.albums.isNotEmpty) ...[
            Text(
              '最新专辑',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w700,
                color: tokens.ink1,
              ),
            ),
            const SizedBox(height: 14),
            _buildCardWrap(
              _explore.albums
                  .map(
                    (alb) => _CoverCard(
                      title: alb.name,
                      subtitle: alb.artist,
                      imageUrl: alb.coverUrl,
                      tokens: tokens,
                      onTap: () => _openAlbumDetail(alb),
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      );
    }

    if (_tab == 'albums') {
      return ListView(
        padding: EdgeInsets.all(widget.isCompact ? 14 : 28),
        children: [
          _buildCardWrap(
            _searchRes.albums
                .map(
                  (alb) => _CoverCard(
                    title: alb.name,
                    subtitle: alb.artist,
                    imageUrl: alb.coverUrl,
                    tokens: tokens,
                    onTap: () => _openAlbumDetail(alb),
                  ),
                )
                .toList(),
          ),
          if (_searchRes.hasMore) _loadMoreButton(perf),
        ],
      );
    }

    if (_tab == 'playlists') {
      return ListView(
        padding: EdgeInsets.all(widget.isCompact ? 14 : 28),
        children: [
          _buildCardWrap(
            _searchRes.playlists
                .map(
                  (pl) => _CoverCard(
                    title: pl.name,
                    subtitle: pl.creator,
                    imageUrl: pl.coverUrl,
                    tokens: tokens,
                    onTap: () => _openPlaylistDetail(pl),
                  ),
                )
                .toList(),
          ),
          if (_searchRes.hasMore) _loadMoreButton(perf),
        ],
      );
    }

    return _buildTrackList(
      tokens,
      quality,
      _searchRes.tracks,
      '搜索: $_query',
      showLoadMore: _searchRes.hasMore,
      perf: perf,
    );
  }

  Widget _buildPlaylistGrid(DreamTokens tokens, List<OnlinePlaylistItem> items) {
    return ListView(
      padding: EdgeInsets.all(widget.isCompact ? 14 : 28),
      children: [
        _buildCardWrap(
          items
              .map(
                (pl) => _CoverCard(
                  title: pl.name,
                  subtitle: pl.creator,
                  imageUrl: pl.coverUrl,
                  tokens: tokens,
                  onTap: () => _openPlaylistDetail(pl),
                ),
              )
              .toList(),
        ),
      ],
    );
  }

  Widget _buildCardWrap(List<Widget> children) {
    return Wrap(
      spacing: 16,
      runSpacing: 18,
      children: children,
    );
  }

  Widget _buildTrackList(
    DreamTokens tokens,
    GlassQuality quality,
    List<Track> tracks,
    String queueTitle, {
    bool showLoadMore = false,
    bool perf = false,
  }) {
    if (tracks.isEmpty) {
      return Center(
        child: Icon(CupertinoIcons.search, size: 36, color: tokens.ink4),
      );
    }
    final c = widget.controller;
    return ListView.builder(
      padding: EdgeInsets.symmetric(
        horizontal: widget.isCompact ? 10 : 24,
        vertical: 10,
      ),
      itemCount: tracks.length + (showLoadMore ? 1 : 0),
      itemBuilder: (context, idx) {
        if (idx >= tracks.length) return _loadMoreButton(perf);
        final t = tracks[idx];
        final isPlaying = c.currentTrack?.id == t.id;
        final tier = tokens.tierStyle(t.qualityTier);

        return DreamPressable(
          borderRadius: 12,
          onTap: () => c.playSingleTrack(t),
          child: DecoratedBox(
            decoration: ShapeDecoration(
              color: isPlaying ? tokens.rowOn : const Color(0x00000000),
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  ClipRSuperellipse(
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: 44,
                      height: 44,
                      color: tokens.cardBg,
                      child: t.artworkUrl != null
                          ? Image.network(
                              t.artworkUrl!,
                              fit: BoxFit.cover,
                              errorBuilder: (_, _, _) => Icon(
                                CupertinoIcons.music_note,
                                size: 19,
                                color: tokens.ink4,
                              ),
                            )
                          : Icon(
                              CupertinoIcons.music_note,
                              size: 19,
                              color: tokens.ink4,
                            ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                t.title,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 14,
                                  fontWeight: isPlaying
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: isPlaying ? tokens.accent : tokens.ink1,
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            DecoratedBox(
                              decoration: ShapeDecoration(
                                color: tier.$3,
                                shape: RoundedSuperellipseBorder(
                                  borderRadius: BorderRadius.circular(5),
                                  side: BorderSide(color: tier.$2, width: 0.7),
                                ),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 5,
                                  vertical: 1,
                                ),
                                child: Text(
                                  tier.$4,
                                  style: TextStyle(
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700,
                                    color: tier.$1,
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${t.artist}${t.album != null ? ' · ${t.album}' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12, color: tokens.ink3),
                        ),
                      ],
                    ),
                  ),
                  Text(
                    formatDurationMs(t.durationMs),
                    style: TextStyle(
                      fontSize: 12,
                      color: tokens.ink4,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  const SizedBox(width: 8),
                  GlassIconButton(
                    icon: const Icon(CupertinoIcons.text_insert),
                    size: 30,
                    iconSize: 15,
                    iconColor: tokens.ink2,
                    surfaceStyle: GlassSurfaceStyle.solid,
                    color: const Color(0x00000000),
                    style: GlassButtonStyle.transparent,
                    onPressed: () => c.playNextInQueue(t),
                  ),
                  GlassIconButton(
                    icon: const Icon(CupertinoIcons.plus),
                    size: 30,
                    iconSize: 16,
                    iconColor: tokens.ink2,
                    surfaceStyle: GlassSurfaceStyle.solid,
                    color: const Color(0x00000000),
                    style: GlassButtonStyle.transparent,
                    onPressed: () => c.addToQueue(t),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _loadMoreButton(bool perf) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Center(
        child: DreamGlassButton(
          variant: DreamButtonVariant.glass,
          label: _loading ? '加载中...' : '加载更多',
          performanceMode: perf,
          onPressed: _loading ? null : () => _loadCurrentView(loadMore: true),
        ),
      ),
    );
  }

  Widget _errorView(DreamTokens tokens, bool perf, String msg) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(CupertinoIcons.wifi_slash, size: 38, color: tokens.ink4),
            const SizedBox(height: 10),
            Text(
              msg,
              textAlign: TextAlign.center,
              style: TextStyle(color: tokens.ink3, fontSize: 13),
            ),
            const SizedBox(height: 14),
            DreamGlassButton(
              variant: DreamButtonVariant.glass,
              label: '重试',
              performanceMode: perf,
              onPressed: () => _loadCurrentView(),
            ),
          ],
        ),
      ),
    );
  }
}

class _CoverCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final String? imageUrl;
  final DreamTokens tokens;
  final VoidCallback onTap;

  const _CoverCard({
    required this.title,
    required this.subtitle,
    required this.imageUrl,
    required this.tokens,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 140,
      child: DreamPressable(
        borderRadius: 16,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DecoratedBox(
                decoration: ShapeDecoration(
                  shape: RoundedSuperellipseBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                  shadows: [
                    BoxShadow(
                      color: tokens.shadowSoft,
                      blurRadius: 16,
                      offset: const Offset(0, 6),
                    ),
                  ],
                ),
                child: ClipRSuperellipse(
                  borderRadius: BorderRadius.circular(14),
                  child: Container(
                    width: 140,
                    height: 140,
                    color: tokens.cardBg,
                    child: imageUrl != null && imageUrl!.isNotEmpty
                        ? Image.network(
                            imageUrl!,
                            fit: BoxFit.cover,
                            errorBuilder: (_, _, _) => Center(
                              child: Icon(
                                CupertinoIcons.music_albums,
                                size: 38,
                                color: tokens.ink4,
                              ),
                            ),
                          )
                        : Center(
                            child: Icon(
                              CupertinoIcons.music_albums,
                              size: 38,
                              color: tokens.ink4,
                            ),
                          ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: tokens.ink1,
                  height: 1.25,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 11.5, color: tokens.ink3),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
