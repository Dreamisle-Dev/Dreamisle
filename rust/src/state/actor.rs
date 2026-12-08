use std::collections::{HashMap, HashSet};
use std::path::PathBuf;
use std::sync::Arc;
use std::time::{Duration, Instant};

use anyhow::{anyhow, Result};
use rand::seq::SliceRandom;
use tokio::sync::{broadcast, mpsc, oneshot, watch};

use crate::audio::engine::{AudioEngine, AudioEvent};
use crate::audio::eq::{build_eq_state, normalize_gains};
use crate::library::cover::{
    cache_remote_cover_bytes, extract_and_cache_local_cover, extract_ambient_palette,
    find_cached_remote_cover,
};
use crate::library::scanner::{
    build_folder_tree, build_letter_index, compare_by_initial, folder_subtree_tracks,
    group_tracks_by_album, sync_library,
};
use crate::lyrics::load_local_lyrics;
use crate::models::{
    ActiveQueueInfo, ActiveQueueKind, AlbumGroup, AppSettings, EqState, FolderNode,
    LetterIndexItem, LibrarySyncResult, LyricLine, OnlineExploreResult, OnlinePlaylistItem,
    OnlineSearchResult, PaletteRgb, PlayMode, PlaybackClockEvent, PlaybackSnapshot, PlaybackStatus,
    PlayerEvent, Playlist, QrLoginInit, QrLoginPollResult, SortMode, SpectrumFrame, StatsRankItem,
    StatsSnapshot, Track, TrackSource,
};
use crate::online::OnlineManager;
use crate::state::shuffle::ShuffleBag;
use crate::state::storage::{chrono_like_now_ms, ConfigStore, PersistedConfig, PlayCount};

pub enum ActorCmd {
    GetSnapshot(oneshot::Sender<PlaybackSnapshot>),
    GetClock(oneshot::Sender<PlaybackClockEvent>),
    GetQueue(oneshot::Sender<Vec<Track>>),
    GetQueueLetterIndex(oneshot::Sender<Vec<LetterIndexItem>>),
    GetLibraryTracks(oneshot::Sender<Vec<Track>>),
    GetAlbums(oneshot::Sender<Vec<AlbumGroup>>),
    GetFolderTree(oneshot::Sender<Vec<FolderNode>>),
    GetPlaylists(oneshot::Sender<Vec<Playlist>>),
    GetStats(oneshot::Sender<StatsSnapshot>),
    GetSettings(oneshot::Sender<AppSettings>),

    // Playback controls
    TogglePlay(oneshot::Sender<()>),
    Play(oneshot::Sender<()>),
    Pause(oneshot::Sender<()>),
    Next(oneshot::Sender<()>),
    Previous(oneshot::Sender<()>),
    Seek(u64, oneshot::Sender<()>),
    SetVolume(f32, oneshot::Sender<()>),
    ToggleMute(oneshot::Sender<()>),
    CyclePlayMode(oneshot::Sender<PlayMode>),
    SetPlayMode(PlayMode, oneshot::Sender<()>),
    PlayIndex(usize, oneshot::Sender<()>),

    // Queue management
    SetQueueAndPlay {
        tracks: Vec<Track>,
        start_index: usize,
        active_queue: ActiveQueueInfo,
        sort_mode: Option<SortMode>,
        reply: oneshot::Sender<()>,
    },
    PlayNextInQueue(Track, oneshot::Sender<()>),
    AddToQueue(Track, oneshot::Sender<()>),
    RemoveFromQueue(usize, oneshot::Sender<()>),
    ReorderQueue(usize, usize, oneshot::Sender<()>),
    ClearQueue(oneshot::Sender<()>),
    SetQueueSortMode(SortMode, oneshot::Sender<()>),
    PlayFolderSubtree(String, String, oneshot::Sender<()>),
    PlaySingleTrack(Track, oneshot::Sender<()>),

    // Local Library
    AddMusicFolder(String, oneshot::Sender<Result<LibrarySyncResult>>),
    RemoveMusicFolder(String, oneshot::Sender<Result<LibrarySyncResult>>),
    SyncLibrary(oneshot::Sender<Result<LibrarySyncResult>>),
    GetCoverThumb {
        track: Track,
        max_size: u32,
        reply: oneshot::Sender<Option<String>>,
    },

    // Custom Playlists
    CreatePlaylist(String, oneshot::Sender<Playlist>),
    RenamePlaylist(String, String, oneshot::Sender<Result<()>>),
    DeletePlaylist(String, oneshot::Sender<Result<()>>),
    AddTrackToPlaylist(String, Track, oneshot::Sender<Result<()>>),
    RemoveTrackFromPlaylist(String, String, oneshot::Sender<Result<()>>),
    PlayPlaylist(String, Option<usize>, oneshot::Sender<Result<()>>),

    // EQ
    SetEq(bool, Vec<f64>, oneshot::Sender<EqState>),
    ApplyEqPreset(String, oneshot::Sender<EqState>),
    ResetEq(oneshot::Sender<EqState>),

    // Settings & Accounts
    UpdateSettings {
        theme_mode: Option<String>,
        language: Option<String>,
        show_lyrics_translation: Option<bool>,
        performance_mode: Option<bool>,
        auto_hide_bar: Option<bool>,
        hide_vinyl_hole: Option<bool>,
        online_quality: Option<String>,
        reply: oneshot::Sender<AppSettings>,
    },
    SetNeteaseCookie(String, oneshot::Sender<Result<AppSettings>>),
    SetQqCookie(String, oneshot::Sender<Result<AppSettings>>),
    NeteaseQrInit(oneshot::Sender<Result<QrLoginInit>>),
    NeteaseQrPoll(String, oneshot::Sender<Result<QrLoginPollResult>>),

    // Online Music browsing
    OnlineSearch {
        source: TrackSource,
        query: String,
        kind: String,
        page: u32,
        page_size: u32,
        reply: oneshot::Sender<Result<OnlineSearchResult>>,
    },
    OnlineExplore {
        source: TrackSource,
        reply: oneshot::Sender<Result<OnlineExploreResult>>,
    },
    OnlineUserPlaylists {
        source: TrackSource,
        reply: oneshot::Sender<Result<Vec<OnlinePlaylistItem>>>,
    },
    OnlineAlbumTracks {
        source: TrackSource,
        album_id: String,
        reply: oneshot::Sender<Result<Vec<Track>>>,
    },
    OnlinePlaylistTracks {
        source: TrackSource,
        playlist_id: String,
        reply: oneshot::Sender<Result<Vec<Track>>>,
    },

    // Internal generation-stamped async completions (race-free!)
    InternalOnlineAudioReady {
        generation: u64,
        result: Result<PathBuf>,
        auto_play: bool,
        start_ms: u64,
    },
    InternalCoverReady {
        generation: u64,
        cover_path: Option<String>,
        palette: Vec<PaletteRgb>,
    },
    InternalLyricsReady {
        generation: u64,
        lyrics: Vec<LyricLine>,
    },
    InternalLibrarySyncDone {
        sync_seq: u64,
        tracks: Vec<Track>,
        added: u32,
        removed: u32,
        reply: oneshot::Sender<Result<LibrarySyncResult>>,
    },
    InternalNeteaseNicknameReady(Option<String>),
    InternalConfigSaved,
}

#[derive(Clone)]
pub struct PlayerHandle {
    cmd_tx: mpsc::UnboundedSender<ActorCmd>,
    state_tx: watch::Sender<PlaybackSnapshot>,
    clock_tx: watch::Sender<PlaybackClockEvent>,
    spectrum_tx: broadcast::Sender<SpectrumFrame>,
    event_tx: broadcast::Sender<PlayerEvent>,
}

impl PlayerHandle {
    pub fn start(data_dir: PathBuf) -> Self {
        let (cmd_tx, cmd_rx) = mpsc::unbounded_channel();
        let (state_tx, _) = watch::channel(PlaybackSnapshot::default());
        let (clock_tx, _) = watch::channel(PlaybackClockEvent::default());
        let (spectrum_tx, _) = broadcast::channel(16);
        let (event_tx, _) = broadcast::channel(128);
        let (audio_ev_tx, audio_ev_rx) = mpsc::unbounded_channel();

        let store = Arc::new(ConfigStore::new(data_dir));
        let cfg = store.load();
        let online = Arc::new(OnlineManager::new(
            if cfg.netease_cookie.is_empty() {
                None
            } else {
                Some(cfg.netease_cookie.clone())
            },
            if cfg.qq_cookie.is_empty() {
                None
            } else {
                Some(cfg.qq_cookie.clone())
            },
        ));
        let engine = Arc::new(AudioEngine::new(audio_ev_tx));

        let actor_cmd_tx = cmd_tx.clone();
        let actor_state_tx = state_tx.clone();
        let actor_clock_tx = clock_tx.clone();
        let actor_spectrum_tx = spectrum_tx.clone();
        let actor_event_tx = event_tx.clone();

        // Spawn single-owner actor task on a dedicated background Tokio runtime thread
        std::thread::Builder::new()
            .name("dreamisle-actor".into())
            .spawn(move || {
                let rt = tokio::runtime::Builder::new_multi_thread()
                    .enable_all()
                    .worker_threads(4)
                    .build()
                    .expect("failed to build dreamisle tokio runtime");
                rt.block_on(async move {
                    let mut actor = PlayerActor::new(
                        cfg,
                        store,
                        engine,
                        online,
                        actor_cmd_tx,
                        actor_state_tx,
                        actor_clock_tx,
                        actor_spectrum_tx,
                        actor_event_tx,
                    );
                    actor.run(cmd_rx, audio_ev_rx).await;
                });
            })
            .expect("failed to spawn actor thread");

        Self {
            cmd_tx,
            state_tx,
            clock_tx,
            spectrum_tx,
            event_tx,
        }
    }

    pub fn subscribe_state(&self) -> watch::Receiver<PlaybackSnapshot> {
        self.state_tx.subscribe()
    }

    pub fn subscribe_clock(&self) -> watch::Receiver<PlaybackClockEvent> {
        self.clock_tx.subscribe()
    }

    pub fn subscribe_spectrum(&self) -> broadcast::Receiver<SpectrumFrame> {
        self.spectrum_tx.subscribe()
    }

    pub fn subscribe_events(&self) -> broadcast::Receiver<PlayerEvent> {
        self.event_tx.subscribe()
    }

    /// Fire-and-forget commands for native platform services (Android MediaSession / iOS MPRemoteCommandCenter)
    /// when Flutter UI may be detached.
    pub fn fire_play(&self) {
        let (tx, _rx) = oneshot::channel();
        let _ = self.cmd_tx.send(ActorCmd::Play(tx));
    }

    pub fn fire_pause(&self) {
        let (tx, _rx) = oneshot::channel();
        let _ = self.cmd_tx.send(ActorCmd::Pause(tx));
    }

    pub fn fire_toggle_play(&self) {
        let (tx, _rx) = oneshot::channel();
        let _ = self.cmd_tx.send(ActorCmd::TogglePlay(tx));
    }

    pub fn fire_next(&self) {
        let (tx, _rx) = oneshot::channel();
        let _ = self.cmd_tx.send(ActorCmd::Next(tx));
    }

    pub fn fire_previous(&self) {
        let (tx, _rx) = oneshot::channel();
        let _ = self.cmd_tx.send(ActorCmd::Previous(tx));
    }

    pub fn fire_seek_ms(&self, position_ms: u64) {
        let (tx, _rx) = oneshot::channel();
        let _ = self.cmd_tx.send(ActorCmd::Seek(position_ms, tx));
    }

    pub async fn call<T>(&self, build: impl FnOnce(oneshot::Sender<T>) -> ActorCmd) -> Result<T> {
        let (tx, rx) = oneshot::channel();
        self.cmd_tx
            .send(build(tx))
            .map_err(|_| anyhow!("PlayerActor 已停止"))?;
        rx.await.map_err(|_| anyhow!("PlayerActor 响应中断"))
    }
}

struct PlayerActor {
    cfg: PersistedConfig,
    store: Arc<ConfigStore>,
    engine: Arc<AudioEngine>,
    online: Arc<OnlineManager>,
    self_tx: mpsc::UnboundedSender<ActorCmd>,
    state_tx: watch::Sender<PlaybackSnapshot>,
    clock_tx: watch::Sender<PlaybackClockEvent>,
    spectrum_tx: broadcast::Sender<SpectrumFrame>,
    event_tx: broadcast::Sender<PlayerEvent>,

    started_at: Instant,
    state_seq: u64,
    queue_version: u64,
    clock_seq: u64,
    sync_seq: u64,
    generation: u64,
    status: PlaybackStatus,
    desired_playing: bool,
    error_message: Option<String>,
    shuffle_bag: ShuffleBag,

    current_cover_path: Option<String>,
    current_palette: Vec<PaletteRgb>,
    current_lyrics: Vec<LyricLine>,
    current_duration_ms: u64,
    last_position_ms: u64,
    dirty_config: bool,
    save_in_flight: bool,
    last_save_ms: i64,
    netease_nickname: Option<String>,
}

impl PlayerActor {
    #[allow(clippy::too_many_arguments)]
    fn new(
        mut cfg: PersistedConfig,
        store: Arc<ConfigStore>,
        engine: Arc<AudioEngine>,
        online: Arc<OnlineManager>,
        self_tx: mpsc::UnboundedSender<ActorCmd>,
        state_tx: watch::Sender<PlaybackSnapshot>,
        clock_tx: watch::Sender<PlaybackClockEvent>,
        spectrum_tx: broadcast::Sender<SpectrumFrame>,
        event_tx: broadcast::Sender<PlayerEvent>,
    ) -> Self {
        // Restore audio engine volume/mute/EQ
        engine.set_volume(cfg.volume);
        engine.set_muted(cfg.muted);
        let eq_gains = normalize_gains(&cfg.eq_gains);
        cfg.eq_gains = eq_gains.to_vec();
        engine.set_eq(cfg.eq_enabled, eq_gains);

        if cfg.queue.is_empty() && !cfg.library_tracks.is_empty() {
            cfg.original_queue = cfg.library_tracks.clone();
            cfg.queue = sort_tracks(&cfg.original_queue, cfg.sort_mode);
        }
        if cfg.current_index >= cfg.queue.len() as i32 {
            cfg.current_index = if cfg.queue.is_empty() { -1 } else { 0 };
        }

        let initial_pos = cfg.position_ms;
        let initial_dur = cfg
            .queue
            .get(cfg.current_index.max(0) as usize)
            .map(|t| t.duration_ms)
            .unwrap_or(0);

        let mut actor = Self {
            cfg,
            store,
            engine,
            online,
            self_tx,
            state_tx,
            clock_tx,
            spectrum_tx,
            event_tx,
            started_at: Instant::now(),
            state_seq: 0,
            queue_version: 1,
            clock_seq: 0,
            sync_seq: 0,
            generation: 0,
            status: PlaybackStatus::Stopped,
            desired_playing: false,
            error_message: None,
            shuffle_bag: ShuffleBag::default(),
            current_cover_path: None,
            current_palette: Vec::new(),
            current_lyrics: Vec::new(),
            current_duration_ms: initial_dur,
            last_position_ms: initial_pos,
            dirty_config: false,
            save_in_flight: false,
            last_save_ms: chrono_like_now_ms(),
            netease_nickname: None,
        };

        // Pre-load restored track in paused state (with cover & lyrics)
        if actor.cfg.current_index >= 0 && (actor.cfg.current_index as usize) < actor.cfg.queue.len() {
            let idx = actor.cfg.current_index as usize;
            actor.load_current_track(idx, initial_pos, false);
        } else {
            actor.broadcast_snapshot();
        }

        actor
    }

    async fn run(
        &mut self,
        mut cmd_rx: mpsc::UnboundedReceiver<ActorCmd>,
        mut audio_ev_rx: mpsc::UnboundedReceiver<AudioEvent>,
    ) {
        // Refresh NetEase nickname silently in background if cookie present
        if self.online.netease.is_logged_in() {
            let online = Arc::clone(&self.online);
            let tx = self.self_tx.clone();
            tokio::spawn(async move {
                if let Ok((_, nick)) = online.netease.fetch_account_info().await {
                    let _ = tx.send(ActorCmd::InternalNeteaseNicknameReady(nick));
                }
            });
        }

        // Separate low-frequency clock anchor (~2 Hz) from high-frequency spectrum stream (~30 Hz)
        let mut clock_tick = tokio::time::interval(Duration::from_millis(500));
        clock_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

        let mut spectrum_tick = tokio::time::interval(Duration::from_millis(33));
        spectrum_tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);

        loop {
            tokio::select! {
                Some(cmd) = cmd_rx.recv() => {
                    self.handle_cmd(cmd);
                }
                Some(ev) = audio_ev_rx.recv() => {
                    self.handle_audio_event(ev);
                }
                _ = clock_tick.tick() => {
                    self.on_clock_tick();
                }
                _ = spectrum_tick.tick() => {
                    self.on_spectrum_tick();
                }
            }
        }
    }

    /// Low-frequency (~2 Hz) authoritative clock anchor & debounced config flush.
    /// Does NOT re-broadcast full PlaybackSnapshot (zero redundant lyrics/track serialization).
    fn on_clock_tick(&mut self) {
        if let Some(nick) = self.online.netease.cached_nickname() {
            self.netease_nickname = Some(nick);
        }

        if self.status == PlaybackStatus::Playing {
            let pos = self.engine.position_ms();
            self.last_position_ms = pos;
            self.cfg.position_ms = pos;
            self.broadcast_clock();
        }

        // Debounced atomic config save (at most once every 2 seconds)
        let now = chrono_like_now_ms();
        if self.dirty_config && now - self.last_save_ms >= 2000 {
            self.flush_config();
        }
    }

    /// Dedicated high-frequency (~30 Hz) FFT spectrum feed; zero CPU cost when Flutter is detached!
    fn on_spectrum_tick(&mut self) {
        if self.spectrum_tx.receiver_count() == 0 {
            return;
        }
        if self.status == PlaybackStatus::Playing {
            let bars = self.engine.sample_spectrum();
            let _ = self.spectrum_tx.send(SpectrumFrame { bars });
        } else if self.status == PlaybackStatus::Paused || self.status == PlaybackStatus::Loading {
            let bars = self.engine.sample_spectrum();
            if bars.iter().any(|&v| v > 0.006) {
                let _ = self.spectrum_tx.send(SpectrumFrame { bars });
            }
        }
    }

    fn flush_config(&mut self) {
        if self.save_in_flight {
            self.dirty_config = true;
            return;
        }
        self.dirty_config = false;
        self.save_in_flight = true;
        self.last_save_ms = chrono_like_now_ms();
        let cfg_clone = self.cfg.clone();
        let store = Arc::clone(&self.store);
        let tx = self.self_tx.clone();
        tokio::task::spawn_blocking(move || {
            store.save_atomic(&cfg_clone);
            let _ = tx.send(ActorCmd::InternalConfigSaved);
        });
    }

    fn mark_dirty(&mut self) {
        self.dirty_config = true;
    }

    fn current_duration_ms(&self) -> u64 {
        let track_dur = if self.cfg.current_index >= 0 {
            self.cfg
                .queue
                .get(self.cfg.current_index as usize)
                .map(|t| t.duration_ms)
                .unwrap_or(0)
        } else {
            0
        };
        self.current_duration_ms
            .max(self.engine.duration_ms())
            .max(track_dur)
    }

    fn build_snapshot(&self) -> PlaybackSnapshot {
        let current_track = if self.cfg.current_index >= 0 {
            self.cfg.queue.get(self.cfg.current_index as usize).cloned()
        } else {
            None
        };
        let dur = self.current_duration_ms();
        let has_tr = self
            .current_lyrics
            .iter()
            .any(|l| l.translation.as_ref().map(|s| !s.is_empty()).unwrap_or(false));

        PlaybackSnapshot {
            state_seq: self.state_seq,
            queue_version: self.queue_version,
            generation: self.generation,
            status: self.status,
            error_message: self.error_message.clone(),
            current_track,
            current_index: self.cfg.current_index,
            queue_length: self.cfg.queue.len() as u32,
            active_queue: self.cfg.active_queue.clone(),
            play_mode: self.cfg.play_mode,
            sort_mode: self.cfg.sort_mode,
            duration_ms: dur,
            volume: self.cfg.volume,
            muted: self.cfg.muted,
            cover_path: self.current_cover_path.clone(),
            ambient_palette: self.current_palette.clone(),
            lyrics: self.current_lyrics.clone(),
            lyrics_has_translation: has_tr,
            eq: build_eq_state(self.cfg.eq_enabled, &self.cfg.eq_gains),
        }
    }

    fn build_clock(&self) -> PlaybackClockEvent {
        let is_playing = self.status == PlaybackStatus::Playing;
        let pos = if is_playing {
            self.engine.position_ms()
        } else {
            self.last_position_ms
        };
        PlaybackClockEvent {
            seq: self.clock_seq,
            generation: self.generation,
            position_ms: pos,
            duration_ms: self.current_duration_ms(),
            output_latency_ms: self.engine.output_latency_ms(),
            is_playing,
            speed: if is_playing { 1.0 } else { 0.0 },
            anchor_monotonic_ms: self.started_at.elapsed().as_millis() as u64,
        }
    }

    fn broadcast_snapshot(&mut self) {
        self.state_seq = self.state_seq.saturating_add(1);
        let snap = self.build_snapshot();
        let _ = self.state_tx.send(snap);
        self.broadcast_clock();
    }

    fn broadcast_clock(&mut self) {
        self.clock_seq = self.clock_seq.saturating_add(1);
        let ev = self.build_clock();
        let _ = self.clock_tx.send(ev);
    }

    fn bump_queue_version(&mut self) {
        self.queue_version = self.queue_version.saturating_add(1);
        self.emit_event("queue_changed", None);
    }

    fn emit_event(&self, kind: &str, message: Option<String>) {
        let _ = self.event_tx.send(PlayerEvent {
            kind: kind.to_string(),
            message,
        });
    }

    fn current_settings(&self) -> AppSettings {
        AppSettings {
            theme_mode: self.cfg.theme_mode.clone(),
            language: self.cfg.language.clone(),
            show_lyrics_translation: self.cfg.show_lyrics_translation,
            performance_mode: self.cfg.performance_mode,
            auto_hide_bar: self.cfg.auto_hide_bar,
            hide_vinyl_hole: self.cfg.hide_vinyl_hole,
            online_quality: self.cfg.online_quality.clone(),
            music_folders: self.cfg.music_folders.clone(),
            netease_logged_in: self.online.netease.is_logged_in(),
            netease_user: self
                .netease_nickname
                .clone()
                .or_else(|| self.online.netease.cached_nickname()),
            qq_logged_in: self.online.qq.is_logged_in(),
            qq_user: if self.online.qq.is_logged_in() {
                let uin = self.online.qq.extract_uin();
                if uin != "0" { Some(format!("QQ {uin}")) } else { Some("已登录".into()) }
            } else {
                None
            },
        }
    }

    fn handle_audio_event(&mut self, ev: AudioEvent) {
        match ev {
            AudioEvent::Loaded {
                generation,
                duration_ms,
                is_playing,
            } => {
                if generation != self.generation {
                    return; // Stale event: safely discarded!
                }
                if duration_ms > 0 {
                    self.current_duration_ms = duration_ms;
                }
                // Honor the latest user intent (e.g., if user paused while Loading)
                let should_play = self.desired_playing && is_playing;
                self.engine.set_playing(should_play);
                self.status = if should_play {
                    PlaybackStatus::Playing
                } else {
                    PlaybackStatus::Paused
                };
                self.error_message = None;
                self.broadcast_snapshot();
            }
            AudioEvent::Seeked {
                generation,
                position_ms,
            } => {
                if generation != self.generation {
                    return;
                }
                self.last_position_ms = position_ms;
                self.cfg.position_ms = position_ms;
                self.broadcast_clock();
            }
            AudioEvent::Error {
                generation,
                message,
            } => {
                if generation != self.generation {
                    return;
                }
                self.desired_playing = false;
                self.status = PlaybackStatus::Error;
                self.error_message = Some(message.clone());
                self.broadcast_snapshot();
                self.emit_event("error", Some(message));
            }
            AudioEvent::TrackEnded { generation } => {
                if generation != self.generation {
                    return; // Race-free guarantee: ignore stale TrackEnded!
                }
                self.record_current_play(self.cfg.play_mode == PlayMode::SingleLoop);
                match self.cfg.play_mode {
                    PlayMode::SingleLoop => {
                        if self.cfg.current_index >= 0 {
                            let idx = self.cfg.current_index as usize;
                            self.load_current_track(idx, 0, true);
                        }
                    }
                    PlayMode::ListLoop => {
                        self.advance_next(true);
                    }
                    PlayMode::Shuffle => {
                        let cur = if self.cfg.current_index >= 0 {
                            Some(self.cfg.current_index as usize)
                        } else {
                            None
                        };
                        if let Some(next_idx) = self.shuffle_bag.next_index(self.cfg.queue.len(), cur) {
                            self.load_current_track(next_idx, 0, true);
                        }
                    }
                }
            }
        }
    }

    fn record_current_play(&mut self, is_loop: bool) {
        let Some(track) = self.cfg.queue.get(self.cfg.current_index.max(0) as usize).cloned() else {
            return;
        };
        let entry = self
            .cfg
            .stats
            .plays
            .entry(track.id.clone())
            .or_insert_with(PlayCount::default);
        entry.full = entry.full.saturating_add(1);
        if is_loop {
            entry.loop_count = entry.loop_count.saturating_add(1);
        }
        if track.source != TrackSource::Local {
            self.cfg.stats.meta.insert(track.id.clone(), track);
        }
        if self.cfg.stats.first_play_date.is_none() {
            self.cfg.stats.first_play_date = Some(chrono_like_now_ms());
        }
        self.mark_dirty();
        self.emit_event("stats_changed", None);
    }

    fn load_current_track(&mut self, index: usize, start_ms: u64, auto_play: bool) {
        let Some(track) = self.cfg.queue.get(index).cloned() else {
            self.generation += 1;
            self.desired_playing = false;
            self.engine.stop(self.generation);
            self.cfg.current_index = -1;
            self.status = PlaybackStatus::Stopped;
            self.current_lyrics.clear();
            self.current_cover_path = None;
            self.current_palette.clear();
            self.broadcast_snapshot();
            return;
        };

        self.generation += 1;
        let gen = self.generation;
        self.desired_playing = auto_play;
        self.cfg.current_index = index as i32;
        self.cfg.position_ms = start_ms;
        self.last_position_ms = start_ms;
        self.current_duration_ms = track.duration_ms;
        self.error_message = None;
        self.current_lyrics.clear();
        self.status = if auto_play {
            PlaybackStatus::Loading
        } else {
            PlaybackStatus::Paused
        };
        self.mark_dirty();

        // 1. Load audio source (local direct vs online download-cache)
        match track.source {
            TrackSource::Local => {
                self.engine
                    .load_file(PathBuf::from(&track.id), gen, start_ms, auto_play);
            }
            TrackSource::Netease | TrackSource::QqMusic => {
                self.engine.stop(gen);
                let online = Arc::clone(&self.online);
                let cache_dir = self.store.audio_cache_dir();
                let quality = self.cfg.online_quality.clone();
                let tx = self.self_tx.clone();
                let t = track.clone();
                tokio::spawn(async move {
                    let res = async {
                        let (url, ext) = online.resolve_audio_url(&t, &quality).await?;
                        online.download_audio_to_cache(&cache_dir, &t, &url, &ext).await
                    }
                    .await;
                    let _ = tx.send(ActorCmd::InternalOnlineAudioReady {
                        generation: gen,
                        result: res,
                        auto_play,
                        start_ms,
                    });
                });
            }
        }

        // 2. Load cover & extract 4-color ambient palette asynchronously (stamped with `gen`)
        {
            let thumb_dir = self.store.thumb_dir();
            let online = Arc::clone(&self.online);
            let tx = self.self_tx.clone();
            let t = track.clone();
            tokio::spawn(async move {
                let cover_pb: Option<PathBuf> = match t.source {
                    TrackSource::Local => {
                        let local_p = PathBuf::from(&t.id);
                        let td = thumb_dir.clone();
                        let embedded = tokio::task::spawn_blocking(move || {
                            extract_and_cache_local_cover(&local_p, &td, 768)
                        })
                        .await
                        .ok()
                        .flatten();

                        if embedded.is_some() {
                            embedded
                        } else {
                            // Online fallback cover for local track without embedded art
                            let cache_key = format!("local-fb|{}|{}", t.title, t.artist);
                            if let Some(hit) = find_cached_remote_cover(&cache_key, &thumb_dir, 768) {
                                Some(hit)
                            } else if let Some(url) =
                                online.match_cover_url_for_local(&t.title, &t.artist).await
                            {
                                if let Some(bytes) = online.download_image_bytes(&url).await {
                                    let td2 = thumb_dir.clone();
                                    tokio::task::spawn_blocking(move || {
                                        cache_remote_cover_bytes(&cache_key, &bytes, &td2, 768)
                                    })
                                    .await
                                    .ok()
                                    .flatten()
                                } else {
                                    None
                                }
                            } else {
                                None
                            }
                        }
                    }
                    TrackSource::Netease | TrackSource::QqMusic => {
                        if let Some(url) = t.artwork_url.clone() {
                            let cache_key = format!("online|{}", t.id);
                            if let Some(hit) = find_cached_remote_cover(&cache_key, &thumb_dir, 768) {
                                Some(hit)
                            } else if let Some(bytes) = online.download_image_bytes(&url).await {
                                let td2 = thumb_dir.clone();
                                tokio::task::spawn_blocking(move || {
                                    cache_remote_cover_bytes(&cache_key, &bytes, &td2, 768)
                                })
                                .await
                                .ok()
                                .flatten()
                            } else {
                                None
                            }
                        } else {
                            None
                        }
                    }
                };

                let palette = if let Some(ref cp) = cover_pb {
                    let cp_clone = cp.clone();
                    tokio::task::spawn_blocking(move || extract_ambient_palette(&cp_clone))
                        .await
                        .unwrap_or_default()
                } else {
                    Vec::new()
                };

                let _ = tx.send(ActorCmd::InternalCoverReady {
                    generation: gen,
                    cover_path: cover_pb.map(|p| p.to_string_lossy().to_string()),
                    palette,
                });
            });
        }

        // 3. Load lyrics asynchronously (local .lrc -> embedded -> online fallback; online tracks direct)
        {
            let online = Arc::clone(&self.online);
            let tx = self.self_tx.clone();
            let t = track.clone();
            tokio::spawn(async move {
                let lyrics = match t.source {
                    TrackSource::Local => {
                        let p = PathBuf::from(&t.id);
                        let title = t.title.clone();
                        let artist = t.artist.clone();
                        let local = tokio::task::spawn_blocking(move || {
                            load_local_lyrics(&p, Some(&title), Some(&artist))
                        })
                        .await
                        .ok()
                        .flatten();
                        if let Some(lines) = local {
                            lines
                        } else {
                            online
                                .match_lyrics_for_local(&t.title, &t.artist)
                                .await
                                .unwrap_or_default()
                        }
                    }
                    TrackSource::Netease | TrackSource::QqMusic => {
                        online.fetch_lyrics(&t).await.unwrap_or_default()
                    }
                };
                let _ = tx.send(ActorCmd::InternalLyricsReady {
                    generation: gen,
                    lyrics,
                });
            });
        }

        self.broadcast_snapshot();
    }

    fn advance_next(&mut self, auto_play: bool) {
        if self.cfg.queue.is_empty() {
            return;
        }
        let next_idx = if self.cfg.play_mode == PlayMode::Shuffle {
            let cur = if self.cfg.current_index >= 0 {
                Some(self.cfg.current_index as usize)
            } else {
                None
            };
            self.shuffle_bag
                .next_index(self.cfg.queue.len(), cur)
                .unwrap_or(0)
        } else {
            let cur = self.cfg.current_index.max(-1);
            ((cur + 1) as usize) % self.cfg.queue.len()
        };
        self.load_current_track(next_idx, 0, auto_play);
    }

    fn advance_prev(&mut self, auto_play: bool) {
        if self.cfg.queue.is_empty() {
            return;
        }
        let cur = if self.cfg.current_index < 0 {
            0
        } else {
            self.cfg.current_index as usize
        };
        let prev_idx = if cur == 0 {
            self.cfg.queue.len() - 1
        } else {
            cur - 1
        };
        self.load_current_track(prev_idx, 0, auto_play);
    }

    fn build_stats_snapshot(&self) -> StatsSnapshot {
        let mut hires = 0u32;
        let mut sq = 0u32;
        let mut hq = 0u32;
        let mut other = 0u32;
        let mut lib_by_id: HashMap<&str, &Track> = HashMap::new();
        for t in &self.cfg.library_tracks {
            lib_by_id.insert(&t.id, t);
            match t.quality_tier.as_str() {
                "hires" => hires += 1,
                "sq" => sq += 1,
                "hq" => hq += 1,
                _ => other += 1,
            }
        }

        let mut total_plays = 0u32;
        let mut ranking = Vec::new();
        for (id, cnt) in &self.cfg.stats.plays {
            if cnt.full == 0 {
                continue;
            }
            total_plays = total_plays.saturating_add(cnt.full);
            let track_opt = lib_by_id
                .get(id.as_str())
                .copied()
                .cloned()
                .or_else(|| self.cfg.stats.meta.get(id).cloned());
            let (title, artist, album, source) = match &track_opt {
                Some(t) => (t.title.clone(), t.artist.clone(), t.album.clone(), t.source),
                None => (id.clone(), "Unknown".to_string(), None, TrackSource::Local),
            };
            ranking.push(StatsRankItem {
                track_id: id.clone(),
                title,
                artist,
                album,
                full_plays: cnt.full,
                loop_plays: cnt.loop_count,
                source,
                track_snapshot: track_opt,
            });
        }
        ranking.sort_by(|a, b| b.full_plays.cmp(&a.full_plays));

        let daily_average = match self.cfg.stats.first_play_date {
            Some(first_ms) => {
                let now_ms = chrono_like_now_ms();
                let days = (((now_ms - first_ms).max(0) / 86_400_000) + 1).max(1) as f64;
                ((total_plays as f64 / days) * 10.0).round() / 10.0
            }
            None => 0.0,
        };

        StatsSnapshot {
            total_plays,
            daily_average,
            first_play_date: self.cfg.stats.first_play_date,
            hires_count: hires,
            sq_count: sq,
            hq_count: hq,
            other_count: other,
            total_tracks: self.cfg.library_tracks.len() as u32,
            ranking,
        }
    }

    fn handle_cmd(&mut self, cmd: ActorCmd) {
        match cmd {
            ActorCmd::GetSnapshot(reply) => {
                let _ = reply.send(self.build_snapshot());
            }
            ActorCmd::GetClock(reply) => {
                let _ = reply.send(self.build_clock());
            }
            ActorCmd::GetQueue(reply) => {
                let _ = reply.send(self.cfg.queue.clone());
            }
            ActorCmd::GetQueueLetterIndex(reply) => {
                let _ = reply.send(build_letter_index(&self.cfg.queue, self.cfg.sort_mode));
            }
            ActorCmd::GetLibraryTracks(reply) => {
                let _ = reply.send(self.cfg.library_tracks.clone());
            }
            ActorCmd::GetAlbums(reply) => {
                let _ = reply.send(group_tracks_by_album(&self.cfg.library_tracks));
            }
            ActorCmd::GetFolderTree(reply) => {
                let _ = reply.send(build_folder_tree(
                    &self.cfg.library_tracks,
                    &self.cfg.music_folders,
                ));
            }
            ActorCmd::GetPlaylists(reply) => {
                let _ = reply.send(self.cfg.playlists.clone());
            }
            ActorCmd::GetStats(reply) => {
                let _ = reply.send(self.build_stats_snapshot());
            }
            ActorCmd::GetSettings(reply) => {
                let _ = reply.send(self.current_settings());
            }

            // Playback controls
            ActorCmd::TogglePlay(reply) => {
                match self.status {
                    PlaybackStatus::Playing => {
                        self.desired_playing = false;
                        self.engine.set_playing(false);
                        self.last_position_ms = self.engine.position_ms();
                        self.cfg.position_ms = self.last_position_ms;
                        self.status = PlaybackStatus::Paused;
                        self.mark_dirty();
                        self.broadcast_snapshot();
                    }
                    PlaybackStatus::Loading => {
                        // Allow user to cancel/pause a loading track immediately
                        self.desired_playing = false;
                        self.engine.set_playing(false);
                        self.status = PlaybackStatus::Paused;
                        self.broadcast_snapshot();
                    }
                    PlaybackStatus::Paused => {
                        if self.cfg.current_index >= 0
                            && (self.cfg.current_index as usize) < self.cfg.queue.len()
                        {
                            if !self.engine.has_loaded_track(self.generation) {
                                let idx = self.cfg.current_index as usize;
                                let pos = self.last_position_ms;
                                self.load_current_track(idx, pos, true);
                            } else {
                                self.desired_playing = true;
                                self.engine.set_playing(true);
                                self.status = PlaybackStatus::Playing;
                                self.broadcast_snapshot();
                            }
                        }
                    }
                    PlaybackStatus::Stopped | PlaybackStatus::Error => {
                        if !self.cfg.queue.is_empty() {
                            let idx = self.cfg.current_index.max(0) as usize;
                            self.load_current_track(idx.min(self.cfg.queue.len() - 1), 0, true);
                        }
                    }
                }
                let _ = reply.send(());
            }
            ActorCmd::Play(reply) => {
                if self.status == PlaybackStatus::Paused {
                    if self.cfg.current_index >= 0
                        && (self.cfg.current_index as usize) < self.cfg.queue.len()
                    {
                        if !self.engine.has_loaded_track(self.generation) {
                            let idx = self.cfg.current_index as usize;
                            let pos = self.last_position_ms;
                            self.load_current_track(idx, pos, true);
                        } else {
                            self.desired_playing = true;
                            self.engine.set_playing(true);
                            self.status = PlaybackStatus::Playing;
                            self.broadcast_snapshot();
                        }
                    }
                } else if self.status == PlaybackStatus::Loading {
                    self.desired_playing = true;
                } else if matches!(self.status, PlaybackStatus::Stopped | PlaybackStatus::Error)
                    && !self.cfg.queue.is_empty()
                {
                    let idx = self.cfg.current_index.max(0) as usize;
                    self.load_current_track(idx.min(self.cfg.queue.len() - 1), 0, true);
                }
                let _ = reply.send(());
            }
            ActorCmd::Pause(reply) => {
                if matches!(self.status, PlaybackStatus::Playing | PlaybackStatus::Loading) {
                    self.desired_playing = false;
                    self.engine.set_playing(false);
                    if self.status == PlaybackStatus::Playing {
                        self.last_position_ms = self.engine.position_ms();
                        self.cfg.position_ms = self.last_position_ms;
                    }
                    self.status = PlaybackStatus::Paused;
                    self.mark_dirty();
                    self.broadcast_snapshot();
                }
                let _ = reply.send(());
            }
            ActorCmd::Next(reply) => {
                self.advance_next(true);
                let _ = reply.send(());
            }
            ActorCmd::Previous(reply) => {
                self.advance_prev(true);
                let _ = reply.send(());
            }
            ActorCmd::Seek(ms, reply) => {
                self.last_position_ms = ms;
                self.cfg.position_ms = ms;
                self.engine.seek(ms, self.generation);
                self.mark_dirty();
                // Seek only emits an immediate clock anchor (no heavy snapshot rebuild)
                self.broadcast_clock();
                let _ = reply.send(());
            }
            ActorCmd::SetVolume(vol, reply) => {
                let v = if vol.is_finite() { vol.clamp(0.0, 1.0) } else { 0.75 };
                self.cfg.volume = v;
                if v > 0.0 && self.cfg.muted {
                    self.cfg.muted = false;
                    self.engine.set_muted(false);
                }
                self.engine.set_volume(v);
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(());
            }
            ActorCmd::ToggleMute(reply) => {
                self.cfg.muted = !self.cfg.muted;
                self.engine.set_muted(self.cfg.muted);
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(());
            }
            ActorCmd::CyclePlayMode(reply) => {
                self.cfg.play_mode = match self.cfg.play_mode {
                    PlayMode::ListLoop => PlayMode::SingleLoop,
                    PlayMode::SingleLoop => PlayMode::Shuffle,
                    PlayMode::Shuffle => PlayMode::ListLoop,
                };
                self.shuffle_bag.reset();
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(self.cfg.play_mode);
            }
            ActorCmd::SetPlayMode(mode, reply) => {
                self.cfg.play_mode = mode;
                self.shuffle_bag.reset();
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(());
            }
            ActorCmd::PlayIndex(index, reply) => {
                if index < self.cfg.queue.len() {
                    self.load_current_track(index, 0, true);
                }
                let _ = reply.send(());
            }

            // Queue management
            ActorCmd::SetQueueAndPlay {
                tracks,
                start_index,
                active_queue,
                sort_mode,
                reply,
            } => {
                self.cfg.active_queue = active_queue;
                self.cfg.original_queue = tracks.clone();
                let mode = sort_mode.unwrap_or(SortMode::Custom);
                self.cfg.sort_mode = mode;
                self.cfg.queue = if matches!(mode, SortMode::Custom | SortMode::Album) {
                    tracks
                } else {
                    sort_tracks(&self.cfg.original_queue, mode)
                };
                self.shuffle_bag.reset();
                self.bump_queue_version();
                if self.cfg.queue.is_empty() {
                    self.generation += 1;
                    self.desired_playing = false;
                    self.engine.stop(self.generation);
                    self.cfg.current_index = -1;
                    self.status = PlaybackStatus::Stopped;
                    self.broadcast_snapshot();
                } else {
                    let target = start_index.min(self.cfg.queue.len() - 1);
                    self.load_current_track(target, 0, true);
                }
                self.mark_dirty();
                let _ = reply.send(());
            }
            ActorCmd::PlaySingleTrack(track, reply) => {
                if let Some(pos) = self.cfg.queue.iter().position(|t| t.id == track.id) {
                    self.load_current_track(pos, 0, true);
                } else {
                    let insert_pos = if self.cfg.current_index >= 0 {
                        (self.cfg.current_index as usize + 1).min(self.cfg.queue.len())
                    } else {
                        self.cfg.queue.len()
                    };
                    self.cfg.queue.insert(insert_pos, track.clone());
                    self.cfg.original_queue.push(track);
                    self.cfg.sort_mode = SortMode::Custom;
                    self.shuffle_bag.reset();
                    self.bump_queue_version();
                    self.load_current_track(insert_pos, 0, true);
                }
                self.mark_dirty();
                let _ = reply.send(());
            }
            ActorCmd::PlayNextInQueue(track, reply) => {
                if let Some(existing) = self.cfg.queue.iter().position(|t| t.id == track.id) {
                    if existing as i32 != self.cfg.current_index {
                        let item = self.cfg.queue.remove(existing);
                        if (existing as i32) < self.cfg.current_index {
                            self.cfg.current_index -= 1;
                        }
                        let dest = (self.cfg.current_index + 1).max(0) as usize;
                        self.cfg.queue.insert(dest.min(self.cfg.queue.len()), item);
                    }
                } else {
                    let dest = (self.cfg.current_index + 1).max(0) as usize;
                    self.cfg.queue.insert(dest.min(self.cfg.queue.len()), track.clone());
                    self.cfg.original_queue.push(track);
                }
                self.cfg.sort_mode = SortMode::Custom;
                self.shuffle_bag.reset();
                self.bump_queue_version();
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(());
            }
            ActorCmd::AddToQueue(track, reply) => {
                if !self.cfg.queue.iter().any(|t| t.id == track.id) {
                    self.cfg.queue.push(track.clone());
                    self.cfg.original_queue.push(track);
                    self.cfg.sort_mode = SortMode::Custom;
                    self.shuffle_bag.reset();
                    self.bump_queue_version();
                    self.mark_dirty();
                    self.broadcast_snapshot();
                }
                let _ = reply.send(());
            }
            ActorCmd::RemoveFromQueue(idx, reply) => {
                if idx < self.cfg.queue.len() {
                    let was_current = idx as i32 == self.cfg.current_index;
                    self.cfg.queue.remove(idx);
                    self.shuffle_bag.reset();
                    self.bump_queue_version();
                    if self.cfg.queue.is_empty() {
                        self.generation += 1;
                        self.desired_playing = false;
                        self.engine.stop(self.generation);
                        self.cfg.current_index = -1;
                        self.status = PlaybackStatus::Stopped;
                        self.current_lyrics.clear();
                        self.broadcast_snapshot();
                    } else if was_current {
                        let next_i = idx.min(self.cfg.queue.len() - 1);
                        self.load_current_track(next_i, 0, self.status == PlaybackStatus::Playing);
                    } else if (idx as i32) < self.cfg.current_index {
                        self.cfg.current_index -= 1;
                        self.broadcast_snapshot();
                    } else {
                        self.broadcast_snapshot();
                    }
                    self.mark_dirty();
                }
                let _ = reply.send(());
            }
            ActorCmd::ReorderQueue(old_idx, new_idx, reply) => {
                if old_idx < self.cfg.queue.len() && new_idx < self.cfg.queue.len() && old_idx != new_idx {
                    let cur_id = self
                        .cfg
                        .queue
                        .get(self.cfg.current_index.max(0) as usize)
                        .map(|t| t.id.clone());
                    let item = self.cfg.queue.remove(old_idx);
                    self.cfg.queue.insert(new_idx, item);
                    if let Some(cid) = cur_id {
                        self.cfg.current_index = self
                            .cfg
                            .queue
                            .iter()
                            .position(|t| t.id == cid)
                            .map(|i| i as i32)
                            .unwrap_or(-1);
                    }
                    self.cfg.sort_mode = SortMode::Custom;
                    self.shuffle_bag.reset();
                    self.bump_queue_version();
                    self.mark_dirty();
                    self.broadcast_snapshot();
                }
                let _ = reply.send(());
            }
            ActorCmd::ClearQueue(reply) => {
                self.generation += 1;
                self.desired_playing = false;
                self.engine.stop(self.generation);
                self.cfg.queue.clear();
                self.cfg.original_queue.clear();
                self.cfg.current_index = -1;
                self.status = PlaybackStatus::Stopped;
                self.current_lyrics.clear();
                self.current_cover_path = None;
                self.current_palette.clear();
                self.shuffle_bag.reset();
                self.bump_queue_version();
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(());
            }
            ActorCmd::SetQueueSortMode(mode, reply) => {
                let cur_id = if self.cfg.current_index >= 0 {
                    self.cfg
                        .queue
                        .get(self.cfg.current_index as usize)
                        .map(|t| t.id.clone())
                } else {
                    None
                };
                self.cfg.sort_mode = mode;
                let source = if self.cfg.original_queue.len() == self.cfg.queue.len() {
                    &self.cfg.original_queue
                } else {
                    &self.cfg.queue
                };
                self.cfg.queue = sort_tracks(source, mode);
                if let Some(cid) = cur_id {
                    self.cfg.current_index = self
                        .cfg
                        .queue
                        .iter()
                        .position(|t| t.id == cid)
                        .map(|i| i as i32)
                        .unwrap_or(-1);
                }
                self.shuffle_bag.reset();
                self.bump_queue_version();
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(());
            }
            ActorCmd::PlayFolderSubtree(folder_path, folder_name, reply) => {
                let tracks = folder_subtree_tracks(&self.cfg.library_tracks, &folder_path);
                if !tracks.is_empty() {
                    self.cfg.active_queue = ActiveQueueInfo {
                        kind: ActiveQueueKind::Folder,
                        id: Some(folder_path),
                        title: folder_name,
                    };
                    self.cfg.original_queue = tracks.clone();
                    self.cfg.sort_mode = SortMode::Title;
                    self.cfg.queue = sort_tracks(&tracks, SortMode::Title);
                    self.shuffle_bag.reset();
                    self.bump_queue_version();
                    self.load_current_track(0, 0, true);
                    self.mark_dirty();
                }
                let _ = reply.send(());
            }

            // Local library scanning (NON-BLOCKING: runs off the actor thread via spawn_blocking!)
            ActorCmd::AddMusicFolder(folder, reply) => {
                let trimmed = folder.trim().to_string();
                if !trimmed.is_empty()
                    && !self
                        .cfg
                        .music_folders
                        .iter()
                        .any(|f| f.eq_ignore_ascii_case(&trimmed))
                {
                    self.cfg.music_folders.push(trimmed);
                    self.mark_dirty();
                    self.emit_event("settings_changed", None);
                }
                self.spawn_library_sync(reply);
            }
            ActorCmd::RemoveMusicFolder(folder, reply) => {
                self.cfg
                    .music_folders
                    .retain(|f| !f.eq_ignore_ascii_case(folder.trim()));
                self.mark_dirty();
                self.emit_event("settings_changed", None);
                self.spawn_library_sync(reply);
            }
            ActorCmd::SyncLibrary(reply) => {
                self.spawn_library_sync(reply);
            }
            ActorCmd::GetCoverThumb {
                track,
                max_size,
                reply,
            } => {
                let thumb_dir = self.store.thumb_dir();
                let online = Arc::clone(&self.online);
                tokio::spawn(async move {
                    let out = match track.source {
                        TrackSource::Local => {
                            let p = PathBuf::from(&track.id);
                            tokio::task::spawn_blocking(move || {
                                extract_and_cache_local_cover(&p, &thumb_dir, max_size)
                            })
                            .await
                            .ok()
                            .flatten()
                        }
                        TrackSource::Netease | TrackSource::QqMusic => {
                            if let Some(url) = track.artwork_url.clone() {
                                let key = format!("online|{}", track.id);
                                if let Some(hit) = find_cached_remote_cover(&key, &thumb_dir, max_size) {
                                    Some(hit)
                                } else if let Some(bytes) = online.download_image_bytes(&url).await {
                                    tokio::task::spawn_blocking(move || {
                                        cache_remote_cover_bytes(&key, &bytes, &thumb_dir, max_size)
                                    })
                                    .await
                                    .ok()
                                    .flatten()
                                } else {
                                    None
                                }
                            } else {
                                None
                            }
                        }
                    };
                    let _ = reply.send(out.map(|p| p.to_string_lossy().to_string()));
                });
            }

            // Custom playlists
            ActorCmd::CreatePlaylist(name, reply) => {
                let pl = Playlist {
                    id: uuid::Uuid::new_v4().to_string(),
                    name: name.trim().to_string(),
                    tracks: Vec::new(),
                    created_at: chrono_like_now_ms(),
                };
                self.cfg.playlists.push(pl.clone());
                self.mark_dirty();
                self.flush_config();
                self.emit_event("playlists_changed", None);
                let _ = reply.send(pl);
            }
            ActorCmd::RenamePlaylist(id, name, reply) => {
                if let Some(pl) = self.cfg.playlists.iter_mut().find(|p| p.id == id) {
                    pl.name = name.trim().to_string();
                    self.mark_dirty();
                    self.flush_config();
                    self.emit_event("playlists_changed", None);
                    let _ = reply.send(Ok(()));
                } else {
                    let _ = reply.send(Err(anyhow!("歌单不存在")));
                }
            }
            ActorCmd::DeletePlaylist(id, reply) => {
                self.cfg.playlists.retain(|p| p.id != id);
                self.mark_dirty();
                self.flush_config();
                self.emit_event("playlists_changed", None);
                let _ = reply.send(Ok(()));
            }
            ActorCmd::AddTrackToPlaylist(playlist_id, track, reply) => {
                if let Some(pl) = self.cfg.playlists.iter_mut().find(|p| p.id == playlist_id) {
                    if !pl.tracks.iter().any(|t| t.id == track.id) {
                        pl.tracks.push(track);
                        self.mark_dirty();
                        self.flush_config();
                        self.emit_event("playlists_changed", None);
                    }
                    let _ = reply.send(Ok(()));
                } else {
                    let _ = reply.send(Err(anyhow!("歌单不存在")));
                }
            }
            ActorCmd::RemoveTrackFromPlaylist(playlist_id, track_id, reply) => {
                if let Some(pl) = self.cfg.playlists.iter_mut().find(|p| p.id == playlist_id) {
                    pl.tracks.retain(|t| t.id != track_id);
                    self.mark_dirty();
                    self.flush_config();
                    self.emit_event("playlists_changed", None);
                    let _ = reply.send(Ok(()));
                } else {
                    let _ = reply.send(Err(anyhow!("歌单不存在")));
                }
            }
            ActorCmd::PlayPlaylist(playlist_id, start_index, reply) => {
                let found = self
                    .cfg
                    .playlists
                    .iter()
                    .find(|p| p.id == playlist_id)
                    .cloned();
                if let Some(pl) = found {
                    if !pl.tracks.is_empty() {
                        self.cfg.active_queue = ActiveQueueInfo {
                            kind: ActiveQueueKind::Playlist,
                            id: Some(pl.id),
                            title: pl.name,
                        };
                        self.cfg.original_queue = pl.tracks.clone();
                        self.cfg.queue = pl.tracks;
                        self.cfg.sort_mode = SortMode::Custom;
                        self.shuffle_bag.reset();
                        self.bump_queue_version();
                        let idx = start_index
                            .unwrap_or(0)
                            .min(self.cfg.queue.len().saturating_sub(1));
                        self.load_current_track(idx, 0, true);
                        self.mark_dirty();
                    }
                    let _ = reply.send(Ok(()));
                } else {
                    let _ = reply.send(Err(anyhow!("歌单不存在")));
                }
            }

            // Equalizer
            ActorCmd::SetEq(enabled, gains, reply) => {
                let norm = normalize_gains(&gains);
                self.cfg.eq_enabled = enabled;
                self.cfg.eq_gains = norm.to_vec();
                self.engine.set_eq(enabled, norm);
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(build_eq_state(enabled, &self.cfg.eq_gains));
            }
            ActorCmd::ApplyEqPreset(preset_id, reply) => {
                let gains = if preset_id == "flat" {
                    vec![0.0; 10]
                } else {
                    crate::audio::eq::eq_presets()
                        .into_iter()
                        .find(|p| p.id == preset_id)
                        .map(|p| p.gains)
                        .unwrap_or_else(|| vec![0.0; 10])
                };
                let norm = normalize_gains(&gains);
                self.cfg.eq_enabled = preset_id != "flat";
                self.cfg.eq_gains = norm.to_vec();
                self.engine.set_eq(self.cfg.eq_enabled, norm);
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(build_eq_state(self.cfg.eq_enabled, &self.cfg.eq_gains));
            }
            ActorCmd::ResetEq(reply) => {
                self.cfg.eq_enabled = false;
                self.cfg.eq_gains = vec![0.0; 10];
                self.engine.set_eq(false, [0.0; 10]);
                self.mark_dirty();
                self.broadcast_snapshot();
                let _ = reply.send(build_eq_state(false, &self.cfg.eq_gains));
            }

            // Settings & Accounts
            ActorCmd::UpdateSettings {
                theme_mode,
                language,
                show_lyrics_translation,
                performance_mode,
                auto_hide_bar,
                hide_vinyl_hole,
                online_quality,
                reply,
            } => {
                if let Some(v) = theme_mode {
                    self.cfg.theme_mode = v;
                }
                if let Some(v) = language {
                    self.cfg.language = v;
                }
                if let Some(v) = show_lyrics_translation {
                    self.cfg.show_lyrics_translation = v;
                }
                if let Some(v) = performance_mode {
                    self.cfg.performance_mode = v;
                }
                if let Some(v) = auto_hide_bar {
                    self.cfg.auto_hide_bar = v;
                }
                if let Some(v) = hide_vinyl_hole {
                    self.cfg.hide_vinyl_hole = v;
                }
                if let Some(v) = online_quality {
                    self.cfg.online_quality = v;
                }
                self.mark_dirty();
                self.flush_config();
                self.emit_event("settings_changed", None);
                let _ = reply.send(self.current_settings());
            }
            ActorCmd::SetNeteaseCookie(cookie, reply) => {
                self.cfg.netease_cookie = cookie.trim().to_string();
                self.online.netease.set_cookie(self.cfg.netease_cookie.clone());
                self.netease_nickname = None;
                self.mark_dirty();
                self.flush_config();
                self.emit_event("settings_changed", None);
                let online = Arc::clone(&self.online);
                let tx = self.self_tx.clone();
                let mut settings = self.current_settings();
                tokio::spawn(async move {
                    if let Ok((_, nick)) = online.netease.fetch_account_info().await {
                        settings.netease_user = nick.clone();
                        let _ = tx.send(ActorCmd::InternalNeteaseNicknameReady(nick));
                    }
                    let _ = reply.send(Ok(settings));
                });
            }
            ActorCmd::SetQqCookie(cookie, reply) => {
                self.cfg.qq_cookie = cookie.trim().to_string();
                self.online.qq.set_cookie(self.cfg.qq_cookie.clone());
                self.mark_dirty();
                self.flush_config();
                self.emit_event("settings_changed", None);
                let _ = reply.send(Ok(self.current_settings()));
            }
            ActorCmd::NeteaseQrInit(reply) => {
                let online = Arc::clone(&self.online);
                tokio::spawn(async move {
                    let _ = reply.send(online.netease_qr_init().await);
                });
            }
            ActorCmd::NeteaseQrPoll(unikey, reply) => {
                let online = Arc::clone(&self.online);
                let self_tx = self.self_tx.clone();
                tokio::spawn(async move {
                    match online.netease_qr_poll(&unikey).await {
                        Ok((poll, maybe_cookie)) => {
                            if let Some(c) = maybe_cookie {
                                let (tx, _rx) = oneshot::channel();
                                let _ = self_tx.send(ActorCmd::SetNeteaseCookie(c, tx));
                            }
                            let _ = reply.send(Ok(poll));
                        }
                        Err(e) => {
                            let _ = reply.send(Err(e));
                        }
                    }
                });
            }

            // Online Music browsing
            ActorCmd::OnlineSearch {
                source,
                query,
                kind,
                page,
                page_size,
                reply,
            } => {
                let online = Arc::clone(&self.online);
                tokio::spawn(async move {
                    let _ = reply.send(online.search(source, &query, &kind, page, page_size).await);
                });
            }
            ActorCmd::OnlineExplore { source, reply } => {
                let online = Arc::clone(&self.online);
                tokio::spawn(async move {
                    let _ = reply.send(online.explore(source).await);
                });
            }
            ActorCmd::OnlineUserPlaylists { source, reply } => {
                let online = Arc::clone(&self.online);
                tokio::spawn(async move {
                    let _ = reply.send(online.user_playlists(source).await);
                });
            }
            ActorCmd::OnlineAlbumTracks {
                source,
                album_id,
                reply,
            } => {
                let online = Arc::clone(&self.online);
                tokio::spawn(async move {
                    let _ = reply.send(online.album_tracks(source, &album_id).await);
                });
            }
            ActorCmd::OnlinePlaylistTracks {
                source,
                playlist_id,
                reply,
            } => {
                let online = Arc::clone(&self.online);
                tokio::spawn(async move {
                    let _ = reply.send(online.playlist_tracks(source, &playlist_id).await);
                });
            }

            // Internal generation-stamped async completions (guaranteed zero stale state!)
            ActorCmd::InternalOnlineAudioReady {
                generation,
                result,
                auto_play,
                start_ms,
            } => {
                if generation != self.generation {
                    return;
                }
                match result {
                    Ok(local_cache_path) => {
                        let effective_play = auto_play && self.desired_playing;
                        self.engine
                            .load_file(local_cache_path, generation, start_ms, effective_play);
                    }
                    Err(e) => {
                        self.desired_playing = false;
                        self.status = PlaybackStatus::Error;
                        self.error_message = Some(e.to_string());
                        self.broadcast_snapshot();
                        self.emit_event("error", Some(e.to_string()));
                    }
                }
            }
            ActorCmd::InternalCoverReady {
                generation,
                cover_path,
                palette,
            } => {
                if generation != self.generation {
                    return;
                }
                self.current_cover_path = cover_path;
                self.current_palette = palette;
                self.broadcast_snapshot();
            }
            ActorCmd::InternalLyricsReady { generation, lyrics } => {
                if generation != self.generation {
                    return;
                }
                self.current_lyrics = lyrics;
                self.broadcast_snapshot();
            }
            ActorCmd::InternalLibrarySyncDone {
                sync_seq,
                tracks,
                added,
                removed,
                reply,
            } => {
                if sync_seq < self.sync_seq {
                    // Superseded by a newer sync request; return current count without overwriting newer state
                    let _ = reply.send(Ok(LibrarySyncResult {
                        added_count: 0,
                        removed_count: 0,
                        total_count: self.cfg.library_tracks.len() as u32,
                    }));
                    return;
                }
                let res = self.apply_library_sync_result(tracks, added, removed);
                let _ = reply.send(Ok(res));
            }
            ActorCmd::InternalNeteaseNicknameReady(nick) => {
                if self.netease_nickname != nick {
                    self.netease_nickname = nick;
                    self.emit_event("settings_changed", None);
                }
            }
            ActorCmd::InternalConfigSaved => {
                self.save_in_flight = false;
            }
        }
    }

    fn spawn_library_sync(&mut self, reply: oneshot::Sender<Result<LibrarySyncResult>>) {
        self.sync_seq = self.sync_seq.saturating_add(1);
        let seq = self.sync_seq;
        let existing = self.cfg.library_tracks.clone();
        let folders = self.cfg.music_folders.clone();
        let tx = self.self_tx.clone();
        tokio::task::spawn_blocking(move || {
            let (tracks, added, removed) = sync_library(&existing, &folders);
            let _ = tx.send(ActorCmd::InternalLibrarySyncDone {
                sync_seq: seq,
                tracks,
                added,
                removed,
                reply,
            });
        });
    }

    fn apply_library_sync_result(
        &mut self,
        tracks: Vec<Track>,
        added: u32,
        removed: u32,
    ) -> LibrarySyncResult {
        let total = tracks.len() as u32;
        self.cfg.library_tracks = tracks;

        // Prune removed local tracks from stats (keep online tracks!)
        let valid_local: HashSet<&str> = self.cfg.library_tracks.iter().map(|t| t.id.as_str()).collect();
        self.cfg.stats.plays.retain(|id, _| {
            id.starts_with("netease:") || id.starts_with("qqmusic:") || valid_local.contains(id.as_str())
        });

        // If active queue is Library (or empty), update queue smoothly preserving current track
        if self.cfg.active_queue.kind == ActiveQueueKind::Library || self.cfg.queue.is_empty() {
            let cur_id = if self.cfg.current_index >= 0 {
                self.cfg
                    .queue
                    .get(self.cfg.current_index as usize)
                    .map(|t| t.id.clone())
            } else {
                None
            };
            self.cfg.active_queue = ActiveQueueInfo::default();
            self.cfg.original_queue = self.cfg.library_tracks.clone();
            self.cfg.queue = sort_tracks(&self.cfg.original_queue, self.cfg.sort_mode);
            self.cfg.current_index = cur_id
                .and_then(|cid| self.cfg.queue.iter().position(|t| t.id == cid).map(|i| i as i32))
                .unwrap_or(if self.cfg.queue.is_empty() { -1 } else { 0 });
            self.shuffle_bag.reset();
            self.bump_queue_version();
        }

        self.mark_dirty();
        self.flush_config();
        self.broadcast_snapshot();
        self.emit_event("library_changed", None);

        LibrarySyncResult {
            added_count: added,
            removed_count: removed,
            total_count: total,
        }
    }
}

fn sort_tracks(tracks: &[Track], mode: SortMode) -> Vec<Track> {
    let mut out = tracks.to_vec();
    match mode {
        SortMode::Title => {
            out.sort_by(|a, b| compare_by_initial(&a.title, &b.title));
        }
        SortMode::Artist => {
            out.sort_by(|a, b| {
                compare_by_initial(&a.artist, &b.artist)
                    .then_with(|| compare_by_initial(&a.title, &b.title))
            });
        }
        SortMode::Random => {
            let mut rng = rand::thread_rng();
            out.shuffle(&mut rng);
        }
        SortMode::Custom | SortMode::Album => {}
    }
    out
}
