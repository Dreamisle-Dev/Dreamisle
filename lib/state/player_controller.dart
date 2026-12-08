import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'package:dreamisle/src/rust/api/player_api.dart' as api;
import 'package:dreamisle/src/rust/frb_generated.dart';
import 'package:dreamisle/src/rust/models.dart';
import 'package:dreamisle/state/playback_clock.dart';

enum ActiveOverlay {
  none,
  albums,
  online,
  settings,
  stats,
}

/// Race-free, resilient Flutter UI adapter over the Rust single-source-of-truth engine:
/// - Lossless `watch`-backed state & clock subscriptions (auto-reconnecting on unexpected stream drop)
/// - Re-entrancy-safe `attach()` + non-destructive `onAppResumed()` state reconciliation
/// - Monotonic `stateSeq` & `queueVersion` gating + per-collection request sequence tokens
/// - Coalesced high-frequency slider RPCs (`setVolume`, `setEqualizer`) preventing FFI/UI stalls
/// - Isolated `themeModeNotifier` & debounced `coverRevision` so root `CupertinoApp` never thrashes
class PlayerController extends ChangeNotifier {
  static const _nativeHostChannel =
      MethodChannel('org.dreamisledev.dreamisle/native_host');

  static Future<void>? _frbInitInFlight;

  /// Single-flight idempotent FRB initialization guard so any platform/UI call
  /// can safely await `RustLib.init()` without races or duplicate init errors.
  static Future<void> ensureFrbReady() {
    if (RustLib.instance.initialized) return Future.value();
    return _frbInitInFlight ??= RustLib.init().catchError((Object e) {
      _frbInitInFlight = null;
      throw e;
    });
  }

  final PlaybackClock clock = PlaybackClock();
  final ValueNotifier<Float32List> spectrum =
      ValueNotifier<Float32List>(Float32List(48));

  /// Isolated theme mode notifier so `DreamisleApp` only rebuilds `CupertinoApp` on theme change.
  final ValueNotifier<String> themeModeNotifier = ValueNotifier<String>('system');

  /// Debounced cover thumbnail revision so cover loads never trigger whole-app rebuild storms.
  final ValueNotifier<int> coverRevision = ValueNotifier<int>(0);

  PlaybackSnapshot? _snapshot;
  AppSettings _settings = const AppSettings(
    themeMode: 'system',
    language: 'zh-CN',
    showLyricsTranslation: true,
    performanceMode: false,
    autoHideBar: true,
    hideVinylHole: false,
    onlineQuality: 'exhigh',
    musicFolders: [],
    neteaseLoggedIn: false,
    qqLoggedIn: false,
  );

  List<Track> _queue = [];
  List<LetterIndexItem> _queueLetterIndex = [];
  List<Track> _libraryTracks = [];
  List<AlbumGroup> _albums = [];
  List<FolderNode> _folderTree = [];
  List<Playlist> _playlists = [];
  StatsSnapshot? _stats;
  List<EqPresetInfo> _eqPresets = [];

  ActiveOverlay _overlay = ActiveOverlay.none;
  bool _queueDrawerOpen = false;
  bool _libraryDrawerOpen = false;
  bool _isSyncing = false;
  String? _toastMessage;
  int _toastSeq = 0;

  final Map<String, String?> _coverCache = {};
  final Set<String> _coverInflight = {};
  Timer? _coverNotifyDebounce;

  StreamSubscription<PlaybackSnapshot>? _stateSub;
  StreamSubscription<PlaybackClockEvent>? _clockSub;
  StreamSubscription<SpectrumFrame>? _spectrumSub;
  StreamSubscription<PlayerEvent>? _eventSub;

  bool _disposed = false;
  bool _attached = false;
  Future<void>? _attachInFlight;
  Timer? _reconnectTimer;

  BigInt _lastStateSeq = BigInt.zero;
  BigInt _lastQueueVersion = BigInt.zero;

  // Per-collection monotonic request tokens preventing stale out-of-order overwrites
  int _queueReqSeq = 0;
  int _libraryReqSeq = 0;
  int _albumsReqSeq = 0;
  int _folderReqSeq = 0;
  int _playlistsReqSeq = 0;
  int _statsReqSeq = 0;
  int _settingsReqSeq = 0;

  // Coalescing state for high-frequency volume / EQ drags (at most 1 in-flight + 1 pending)
  bool _volumeRpcBusy = false;
  double? _pendingVolume;
  bool _eqRpcBusy = false;
  (bool, List<double>)? _pendingEq;

  PlaybackSnapshot? get snapshot => _snapshot;
  AppSettings get settings => _settings;
  List<Track> get queue => _queue;
  List<LetterIndexItem> get queueLetterIndex => _queueLetterIndex;
  List<Track> get libraryTracks => _libraryTracks;
  List<AlbumGroup> get albums => _albums;
  List<FolderNode> get folderTree => _folderTree;
  List<Playlist> get playlists => _playlists;
  StatsSnapshot? get stats => _stats;
  List<EqPresetInfo> get eqPresets => _eqPresets;

  ActiveOverlay get overlay => _overlay;
  bool get queueDrawerOpen => _queueDrawerOpen;
  bool get libraryDrawerOpen => _libraryDrawerOpen;
  bool get isSyncing => _isSyncing;
  String? get toastMessage => _toastMessage;

  bool get isPlaying => _snapshot?.status == PlaybackStatus.playing;
  bool get isLoading => _snapshot?.status == PlaybackStatus.loading;
  Track? get currentTrack => _snapshot?.currentTrack;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void _applySettings(AppSettings next) {
    _settings = next;
    if (themeModeNotifier.value != next.themeMode) {
      themeModeNotifier.value = next.themeMode;
    }
  }

  void _applySnapshot(PlaybackSnapshot snap) {
    if (snap.stateSeq != BigInt.zero && snap.stateSeq < _lastStateSeq) {
      return; // Stale snapshot rejected
    }
    _lastStateSeq = snap.stateSeq;
    _snapshot = snap;
    clock.updateLyrics(snap.lyrics);
    clock.syncStatus(snap);

    if (snap.queueVersion != _lastQueueVersion) {
      _lastQueueVersion = snap.queueVersion;
      unawaited(refreshQueue());
    }

    _syncNativeNowPlaying(snap);
    _safeNotify();
  }

  /// Idempotently attach Flutter UI to the running Rust engine singleton.
  /// Guarded against concurrent invocations; safe to call at startup or after detach.
  Future<void> attach() {
    if (_disposed) return Future.value();
    if (_attached && _stateSub != null && _clockSub != null) {
      return reconcileState();
    }
    final existing = _attachInFlight;
    if (existing != null) return existing;

    final fut = _attachImpl();
    _attachInFlight = fut;
    return fut.whenComplete(() {
      if (identical(_attachInFlight, fut)) {
        _attachInFlight = null;
      }
    });
  }

  Future<void> _attachImpl() async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;

    await ensureFrbReady();
    if (_disposed) return;

    String? dataDir;
    try {
      final dir = await getApplicationSupportDirectory();
      dataDir = dir.path;
    } catch (_) {}

    final initialSnap = await api.initPlayer(dataDir: dataDir);
    if (_disposed) return;

    _eqPresets = api.getEqPresets();
    _applySettings(await api.getSettings());
    if (_disposed) return;

    _applySnapshot(initialSnap);
    try {
      final initialClock = await api.getClock();
      if (!_disposed) clock.applyAnchor(initialClock);
    } catch (_) {}

    await _cancelSubscriptionsOnly();
    if (_disposed) return;

    _stateSub = api.subscribeState().listen(
      _applySnapshot,
      onError: (_) => _scheduleReconnect(),
      onDone: () {
        if (_attached && !_disposed) _scheduleReconnect();
      },
    );

    _clockSub = api.subscribeClock().listen(
      (ev) {
        if (!_disposed) clock.applyAnchor(ev);
      },
      onError: (_) => _scheduleReconnect(),
      onDone: () {
        if (_attached && !_disposed) _scheduleReconnect();
      },
    );

    _spectrumSub = api.subscribeSpectrum().listen(
      (frame) {
        if (!_disposed) spectrum.value = frame.bars;
      },
      onError: (_) {},
    );

    _eventSub = api.subscribeEvents().listen(
      (ev) {
        if (_disposed) return;
        switch (ev.kind) {
          case 'library_changed':
            unawaited(refreshLibrary());
            unawaited(refreshAlbums());
            unawaited(refreshFolderTree());
            break;
          case 'queue_changed':
            unawaited(refreshQueue());
            break;
          case 'playlists_changed':
            unawaited(refreshPlaylists());
            break;
          case 'settings_changed':
            unawaited(refreshSettings());
            break;
          case 'stats_changed':
            if (_overlay == ActiveOverlay.stats) unawaited(refreshStats());
            break;
          case 'error':
          case 'toast':
            if (ev.message != null && ev.message!.isNotEmpty) {
              showToast(ev.message!);
            }
            break;
        }
      },
      onError: (_) => _scheduleReconnect(),
      onDone: () {
        if (_attached && !_disposed) _scheduleReconnect();
      },
    );

    _attached = true;
    unawaited(refreshAllCollections());
  }

  /// Lightweight state reconciliation on app focus/resume — NEVER tears down healthy streams!
  Future<void> onAppResumed() async {
    if (_disposed) return;
    if (!_attached || _stateSub == null || _clockSub == null) {
      await attach();
      return;
    }
    await reconcileState();
  }

  /// Pulls authoritative snapshot + clock + settings from Rust to guarantee zero drift.
  Future<void> reconcileState() async {
    if (_disposed) return;
    try {
      final results = await Future.wait<Object>([
        api.getSnapshot(),
        api.getClock(),
        api.getSettings(),
      ]);
      if (_disposed) return;
      _applySettings(results[2] as AppSettings);
      _applySnapshot(results[0] as PlaybackSnapshot);
      clock.applyAnchor(results[1] as PlaybackClockEvent);
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    if (_disposed || _reconnectTimer != null) return;
    _attached = false;
    _reconnectTimer = Timer(const Duration(milliseconds: 600), () {
      _reconnectTimer = null;
      if (!_disposed) {
        unawaited(attach());
      }
    });
  }

  Future<void> _cancelSubscriptionsOnly() async {
    final subs = [_stateSub, _clockSub, _spectrumSub, _eventSub];
    _stateSub = null;
    _clockSub = null;
    _spectrumSub = null;
    _eventSub = null;
    for (final s in subs) {
      if (s != null) {
        // Never block forever on an idle FRB stream cancellation
        unawaited(s.cancel().catchError((_) {}));
      }
    }
  }

  /// Detach Flutter stream listeners cleanly without stopping the native Rust engine.
  Future<void> detach() async {
    _attached = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _cancelSubscriptionsOnly();
  }

  void _syncNativeNowPlaying(PlaybackSnapshot snap) {
    if (!isMobile) return;
    final track = snap.currentTrack;
    if (track == null) return;
    _nativeHostChannel.invokeMethod('syncNowPlaying', {
      'title': track.title,
      'artist': track.artist,
      'album': track.album,
      'durationMs': snap.durationMs.toInt(),
      'positionMs': clock.positionMs.value.round(),
      'isPlaying': snap.status == PlaybackStatus.playing,
      'coverPath': snap.coverPath,
    }).catchError((_) {});
  }

  @override
  void dispose() {
    _disposed = true;
    _coverNotifyDebounce?.cancel();
    _reconnectTimer?.cancel();
    unawaited(detach());
    clock.dispose();
    spectrum.dispose();
    themeModeNotifier.dispose();
    coverRevision.dispose();
    super.dispose();
  }

  void showToast(String msg) {
    if (_disposed) return;
    final seq = ++_toastSeq;
    _toastMessage = msg;
    _safeNotify();
    Future<void>.delayed(const Duration(seconds: 3)).then((_) {
      if (!_disposed && seq == _toastSeq) {
        _toastMessage = null;
        _safeNotify();
      }
    });
  }

  Future<void> _runCmd(Future<void> Function() action) async {
    try {
      await ensureFrbReady();
      await action();
    } catch (e) {
      showToast('$e');
    }
  }

  // ── Overlays & Drawers ───────────────────────────────────────────────────

  void setOverlay(ActiveOverlay next) {
    if (_overlay == next) {
      _overlay = ActiveOverlay.none;
    } else {
      _overlay = next;
      _queueDrawerOpen = false;
      _libraryDrawerOpen = false;
      if (next == ActiveOverlay.albums) {
        unawaited(refreshAlbums());
      } else if (next == ActiveOverlay.stats) {
        unawaited(refreshStats());
      } else if (next == ActiveOverlay.settings) {
        unawaited(refreshSettings());
      }
    }
    _safeNotify();
  }

  void closeOverlays() {
    bool changed = false;
    if (_queueDrawerOpen) {
      _queueDrawerOpen = false;
      changed = true;
    } else if (_libraryDrawerOpen) {
      _libraryDrawerOpen = false;
      changed = true;
    } else if (_overlay != ActiveOverlay.none) {
      _overlay = ActiveOverlay.none;
      changed = true;
    }
    if (changed) _safeNotify();
  }

  void toggleQueueDrawer([bool? open]) {
    final next = open ?? !_queueDrawerOpen;
    _queueDrawerOpen = next;
    if (next) {
      _libraryDrawerOpen = false;
      unawaited(refreshQueue());
    }
    _safeNotify();
  }

  void toggleLibraryDrawer([bool? open]) {
    final next = open ?? !_libraryDrawerOpen;
    _libraryDrawerOpen = next;
    if (next) {
      _queueDrawerOpen = false;
      unawaited(refreshPlaylists());
      unawaited(refreshFolderTree());
    }
    _safeNotify();
  }

  // ── Refresh Collections (sequence-guarded against out-of-order overwrites) ─

  Future<void> refreshAllCollections() async {
    await Future.wait([
      refreshQueue(),
      refreshLibrary(),
      refreshAlbums(),
      refreshFolderTree(),
      refreshPlaylists(),
      refreshStats(),
    ]);
  }

  Future<void> refreshQueue() async {
    final seq = ++_queueReqSeq;
    try {
      final results = await Future.wait<Object>([
        api.getQueue(),
        api.getQueueLetterIndex(),
      ]);
      if (_disposed || seq != _queueReqSeq) return;
      _queue = results[0] as List<Track>;
      _queueLetterIndex = results[1] as List<LetterIndexItem>;
      _safeNotify();
    } catch (_) {}
  }

  Future<void> refreshLibrary() async {
    final seq = ++_libraryReqSeq;
    try {
      final tracks = await api.getLibraryTracks();
      if (_disposed || seq != _libraryReqSeq) return;
      _libraryTracks = tracks;
      _safeNotify();
    } catch (_) {}
  }

  Future<void> refreshAlbums() async {
    final seq = ++_albumsReqSeq;
    try {
      final list = await api.getAlbums();
      if (_disposed || seq != _albumsReqSeq) return;
      _albums = list;
      _safeNotify();
    } catch (_) {}
  }

  Future<void> refreshFolderTree() async {
    final seq = ++_folderReqSeq;
    try {
      final tree = await api.getFolderTree();
      if (_disposed || seq != _folderReqSeq) return;
      _folderTree = tree;
      _safeNotify();
    } catch (_) {}
  }

  Future<void> refreshPlaylists() async {
    final seq = ++_playlistsReqSeq;
    try {
      final list = await api.getPlaylists();
      if (_disposed || seq != _playlistsReqSeq) return;
      _playlists = list;
      _safeNotify();
    } catch (_) {}
  }

  Future<void> refreshStats() async {
    final seq = ++_statsReqSeq;
    try {
      final s = await api.getStats();
      if (_disposed || seq != _statsReqSeq) return;
      _stats = s;
      _safeNotify();
    } catch (_) {}
  }

  Future<void> refreshSettings() async {
    final seq = ++_settingsReqSeq;
    try {
      final s = await api.getSettings();
      if (_disposed || seq != _settingsReqSeq) return;
      _applySettings(s);
      _safeNotify();
    } catch (_) {}
  }

  // ── Cover Thumbnail Helper (debounced revision, never rebuilds whole app) ──

  String? getCachedCover(Track track, {int maxSize = 320}) {
    if (!RustLib.instance.initialized) return null;
    final key = '${track.id}@$maxSize';
    if (_coverCache.containsKey(key)) return _coverCache[key];
    if (!_coverInflight.contains(key)) {
      _coverInflight.add(key);
      api.getCoverThumb(track: track, maxSize: maxSize).then((path) {
        _coverCache[key] = path;
        _coverInflight.remove(key);
        if (!_disposed && path != null) {
          _coverNotifyDebounce ??=
              Timer(const Duration(milliseconds: 60), () {
            _coverNotifyDebounce = null;
            if (!_disposed) {
              coverRevision.value++;
            }
          });
        }
      }).catchError((_) {
        _coverCache[key] = null;
        _coverInflight.remove(key);
      });
    }
    return null;
  }

  // ── Playback Commands (sent to Rust only, error-safe & coalesced) ────────

  Future<void> togglePlay() => _runCmd(api.togglePlay);
  Future<void> nextTrack() => _runCmd(api.nextTrack);
  Future<void> previousTrack() => _runCmd(api.previousTrack);
  Future<void> seekToMs(int ms) =>
      _runCmd(() => api.seekTo(positionMs: BigInt.from(ms.clamp(0, 1 << 50))));
  Future<void> toggleMute() => _runCmd(api.toggleMute);
  Future<void> cyclePlayMode() => _runCmd(() async {
        await api.cyclePlayMode();
      });
  Future<void> playQueueIndex(int index) =>
      _runCmd(() => api.playQueueIndex(index: index));

  /// Coalesced volume update: at most 1 RPC in flight so 120Hz slider drags never stall FFI.
  Future<void> setVolume(double v) async {
    final clamped = v.clamp(0.0, 1.0);
    _pendingVolume = clamped;
    if (_volumeRpcBusy) return;
    _volumeRpcBusy = true;
    try {
      while (_pendingVolume != null && !_disposed) {
        final next = _pendingVolume!;
        _pendingVolume = null;
        await api.setVolume(volume: next);
      }
    } catch (_) {
    } finally {
      _volumeRpcBusy = false;
    }
  }

  Future<void> playSingleTrack(Track track) =>
      _runCmd(() => api.playSingleTrack(track: track));

  Future<void> setQueueAndPlay({
    required List<Track> tracks,
    required int startIndex,
    required ActiveQueueInfo activeQueue,
    SortMode? sortMode,
  }) =>
      _runCmd(() => api.setQueueAndPlay(
            tracks: tracks,
            startIndex: startIndex,
            activeQueue: activeQueue,
            sortMode: sortMode,
          ));

  Future<void> playNextInQueue(Track track) => _runCmd(() async {
        await api.playNextInQueue(track: track);
        showToast('下一首播放');
      });

  Future<void> addToQueue(Track track) => _runCmd(() async {
        await api.addToQueue(track: track);
        showToast('已加入队列');
      });

  Future<void> removeFromQueue(int index) =>
      _runCmd(() => api.removeFromQueue(index: index));

  Future<void> reorderQueue(int oldIndex, int newIndex) =>
      _runCmd(() => api.reorderQueue(oldIndex: oldIndex, newIndex: newIndex));

  Future<void> clearQueue() => _runCmd(api.clearQueue);

  Future<void> setQueueSortMode(SortMode mode) =>
      _runCmd(() => api.setQueueSortMode(mode: mode));

  Future<void> playFolderSubtree(String folderPath, String folderName) =>
      _runCmd(() => api.playFolderSubtree(
            folderPath: folderPath,
            folderName: folderName,
          ));

  // ── Library & Folders ────────────────────────────────────────────────────

  Future<bool> ensureAudioPermission() async {
    if (!Platform.isAndroid) return true;
    try {
      final granted =
          await _nativeHostChannel.invokeMethod<bool>('requestAudioPermission');
      return granted ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _resolvePickedDirectoryPath(Uri uri) async {
    if (uri.scheme == 'file') return uri.toFilePath();
    if (Platform.isAndroid) {
      try {
        final resolved = await _nativeHostChannel.invokeMethod<String>(
          'resolveDirectoryUri',
          {'uri': uri.toString()},
        );
        if (resolved != null && resolved.trim().isNotEmpty) {
          return resolved.trim();
        }
      } catch (_) {}
    }
    final raw = uri.path.trim();
    if (raw.isNotEmpty && await Directory(raw).exists()) {
      return raw;
    }
    return null;
  }

  Future<bool> discoverAndAddAndroidMusicFolders() async {
    if (!Platform.isAndroid) return false;
    if (!await ensureAudioPermission()) {
      showToast('请先授予本地音乐读取权限');
      return false;
    }
    _isSyncing = true;
    _safeNotify();
    try {
      final discovered = await _nativeHostChannel
              .invokeListMethod<String>('discoverAudioFolders') ??
          const <String>[];
      final clean = discovered
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toSet()
          .toList();
      if (clean.isEmpty) {
        showToast('未发现本机音乐目录');
        return false;
      }
      LibrarySyncResult? lastRes;
      for (final dir in clean) {
        lastRes = await api.addMusicFolder(folderPath: dir);
      }
      await refreshSettings();
      await refreshAllCollections();
      if (lastRes != null) {
        showToast('已扫描 ${lastRes.totalCount} 首');
      }
      return true;
    } catch (e) {
      showToast('扫描本机音乐失败: $e');
      return false;
    } finally {
      _isSyncing = false;
      _safeNotify();
    }
  }

  Future<void> pickAndAddMusicFolder() async {
    if (Platform.isAndroid && !await ensureAudioPermission()) {
      showToast('请先授予本地音乐读取权限');
      return;
    }
    try {
      final uri = await FilePicker.pickDirectory(
        dialogTitle: '选择本地音乐文件夹',
      );
      if (uri == null) return;
      final path = await _resolvePickedDirectoryPath(uri);
      if (path != null && path.trim().isNotEmpty) {
        await addMusicFolder(path);
        return;
      }
      if (Platform.isAndroid) {
        await discoverAndAddAndroidMusicFolders();
      } else {
        showToast('无法解析所选文件夹路径');
      }
    } on PlatformException catch (e) {
      if (Platform.isAndroid) {
        final ok = await discoverAndAddAndroidMusicFolders();
        if (ok) return;
      }
      showToast('选择文件夹失败: ${e.message ?? e.code}');
    } catch (e) {
      showToast('选择文件夹失败: $e');
    }
  }

  Future<void> addMusicFolder(String path) async {
    if (Platform.isAndroid && !await ensureAudioPermission()) {
      showToast('请先授予本地音乐读取权限');
      return;
    }
    _isSyncing = true;
    _safeNotify();
    try {
      final res = await api.addMusicFolder(folderPath: path);
      await refreshSettings();
      await refreshAllCollections();
      showToast('${res.totalCount} 首');
    } catch (e) {
      showToast('$e');
    } finally {
      _isSyncing = false;
      _safeNotify();
    }
  }

  Future<void> removeMusicFolder(String path) async {
    _isSyncing = true;
    _safeNotify();
    try {
      await api.removeMusicFolder(folderPath: path);
      await refreshSettings();
      await refreshAllCollections();
    } catch (e) {
      showToast('$e');
    } finally {
      _isSyncing = false;
      _safeNotify();
    }
  }

  Future<void> syncLibrary() async {
    if (Platform.isAndroid && !await ensureAudioPermission()) {
      showToast('请先授予本地音乐读取权限');
      return;
    }
    _isSyncing = true;
    _safeNotify();
    try {
      final res = await api.syncLibraryFolders();
      await refreshAllCollections();
      showToast('+${res.addedCount} / -${res.removedCount}');
    } catch (e) {
      showToast('$e');
    } finally {
      _isSyncing = false;
      _safeNotify();
    }
  }

  // ── Custom Playlists ─────────────────────────────────────────────────────

  Future<void> createPlaylist(String name) => _runCmd(() async {
        if (name.trim().isEmpty) return;
        await api.createPlaylist(name: name.trim());
        await refreshPlaylists();
      });

  Future<void> renamePlaylist(String id, String name) => _runCmd(() async {
        if (name.trim().isEmpty) return;
        await api.renamePlaylist(playlistId: id, name: name.trim());
        await refreshPlaylists();
      });

  Future<void> deletePlaylist(String id) => _runCmd(() async {
        await api.deletePlaylist(playlistId: id);
        await refreshPlaylists();
      });

  Future<void> addTrackToPlaylist(String playlistId, Track track) =>
      _runCmd(() async {
        await api.addTrackToPlaylist(playlistId: playlistId, track: track);
        await refreshPlaylists();
        showToast('已加入歌单');
      });

  Future<void> removeTrackFromPlaylist(String playlistId, String trackId) =>
      _runCmd(() async {
        await api.removeTrackFromPlaylist(
          playlistId: playlistId,
          trackId: trackId,
        );
        await refreshPlaylists();
      });

  Future<void> playPlaylist(String playlistId, {int? startIndex}) =>
      _runCmd(() => api.playPlaylist(
            playlistId: playlistId,
            startIndex: startIndex,
          ));

  // ── Equalizer (coalesced for smooth 120Hz fader dragging) ────────────────

  Future<void> setEqualizer(bool enabled, List<double> gains) async {
    _pendingEq = (enabled, List<double>.from(gains));
    if (_eqRpcBusy) return;
    _eqRpcBusy = true;
    try {
      while (_pendingEq != null && !_disposed) {
        final (en, g) = _pendingEq!;
        _pendingEq = null;
        await api.setEqualizer(enabled: en, gains: g);
      }
    } catch (e) {
      showToast('$e');
    } finally {
      _eqRpcBusy = false;
    }
  }

  Future<void> applyEqPreset(String presetId) => _runCmd(() async {
        await api.applyEqualizerPreset(presetId: presetId);
      });

  Future<void> resetEq() => _runCmd(() async {
        await api.resetEqualizer();
      });

  // ── Settings & Accounts ──────────────────────────────────────────────────

  Future<void> updateSettings({
    String? themeMode,
    String? language,
    bool? showLyricsTranslation,
    bool? performanceMode,
    bool? autoHideBar,
    bool? hideVinylHole,
    String? onlineQuality,
  }) async {
    final seq = ++_settingsReqSeq;
    try {
      final next = await api.updateSettings(
        themeMode: themeMode,
        language: language,
        showLyricsTranslation: showLyricsTranslation,
        performanceMode: performanceMode,
        autoHideBar: autoHideBar,
        hideVinylHole: hideVinylHole,
        onlineQuality: onlineQuality,
      );
      if (_disposed || seq != _settingsReqSeq) return;
      _applySettings(next);
      _safeNotify();
    } catch (e) {
      showToast('$e');
    }
  }

  Future<void> setNeteaseCookie(String cookie) async {
    final seq = ++_settingsReqSeq;
    try {
      final next = await api.setNeteaseCookie(cookie: cookie);
      if (_disposed || seq != _settingsReqSeq) return;
      _applySettings(next);
      _safeNotify();
    } catch (e) {
      showToast('$e');
    }
  }

  Future<void> setQqCookie(String cookie) async {
    final seq = ++_settingsReqSeq;
    try {
      final next = await api.setQqCookie(cookie: cookie);
      if (_disposed || seq != _settingsReqSeq) return;
      _applySettings(next);
      _safeNotify();
    } catch (e) {
      showToast('$e');
    }
  }

  static bool get isDesktop =>
      !kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux);

  static bool get isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);
}
