use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum TrackSource {
    Local,
    Netease,
    QqMusic,
}

impl Default for TrackSource {
    fn default() -> Self {
        Self::Local
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Track {
    pub id: String,
    #[serde(default)]
    pub source: TrackSource,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub track_no: Option<u32>,
    pub disc_no: Option<u32>,
    pub year: Option<i32>,
    pub duration_ms: u64,
    pub bitrate: Option<u32>,
    pub sample_rate: Option<u32>,
    pub bits_per_sample: Option<u32>,
    pub codec: Option<String>,
    #[serde(default = "default_tier")]
    pub quality_tier: String,
    pub cover_path: Option<String>,
    pub artwork_url: Option<String>,
    pub online_id: Option<String>,
    pub album_id: Option<String>,
}

fn default_tier() -> String {
    "other".to_string()
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PlayMode {
    ListLoop,
    SingleLoop,
    Shuffle,
}

impl Default for PlayMode {
    fn default() -> Self {
        Self::ListLoop
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum SortMode {
    Title,
    Artist,
    Random,
    Custom,
    Album,
}

impl Default for SortMode {
    fn default() -> Self {
        Self::Title
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum PlaybackStatus {
    Stopped,
    Loading,
    Playing,
    Paused,
    Error,
}

impl Default for PlaybackStatus {
    fn default() -> Self {
        Self::Stopped
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ActiveQueueKind {
    Library,
    Playlist,
    Folder,
    Album,
    Online,
    Custom,
}

impl Default for ActiveQueueKind {
    fn default() -> Self {
        Self::Library
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct ActiveQueueInfo {
    pub kind: ActiveQueueKind,
    pub id: Option<String>,
    pub title: String,
}

impl Default for ActiveQueueInfo {
    fn default() -> Self {
        Self {
            kind: ActiveQueueKind::Library,
            id: None,
            title: "本地曲库".to_string(),
        }
    }
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize, PartialEq, Eq)]
pub struct PaletteRgb {
    pub r: u8,
    pub g: u8,
    pub b: u8,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricWord {
    pub time_ms: u64,
    pub end_time_ms: u64,
    pub text: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LyricLine {
    pub time_ms: u64,
    pub text: String,
    pub translation: Option<String>,
    pub words: Vec<LyricWord>,
    pub is_static: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EqState {
    pub enabled: bool,
    pub gains: Vec<f64>,
    pub preset_id: String,
    pub preamp_db: f64,
}

impl Default for EqState {
    fn default() -> Self {
        Self {
            enabled: false,
            gains: vec![0.0; 10],
            preset_id: "flat".to_string(),
            preamp_db: 0.0,
        }
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct EqPresetInfo {
    pub id: String,
    pub gains: Vec<f64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Playlist {
    pub id: String,
    pub name: String,
    pub tracks: Vec<Track>,
    pub created_at: i64,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AlbumGroup {
    pub key: String,
    pub name: String,
    pub is_unknown: bool,
    pub artist: String,
    pub is_various_artists: bool,
    pub year: Option<i32>,
    pub cover_path: Option<String>,
    pub artwork_url: Option<String>,
    pub source: TrackSource,
    pub online_id: Option<String>,
    pub tracks: Vec<Track>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct FolderNode {
    pub path: String,
    pub name: String,
    pub direct_count: u32,
    pub total_count: u32,
    pub children: Vec<FolderNode>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LetterIndexItem {
    pub letter: String,
    pub index: u32,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct StatsRankItem {
    pub track_id: String,
    pub title: String,
    pub artist: String,
    pub album: Option<String>,
    pub full_plays: u32,
    pub loop_plays: u32,
    pub source: TrackSource,
    pub track_snapshot: Option<Track>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct StatsSnapshot {
    pub total_plays: u32,
    pub daily_average: f64,
    pub first_play_date: Option<i64>,
    pub hires_count: u32,
    pub sq_count: u32,
    pub hq_count: u32,
    pub other_count: u32,
    pub total_tracks: u32,
    pub ranking: Vec<StatsRankItem>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct AppSettings {
    pub theme_mode: String,
    pub language: String,
    pub show_lyrics_translation: bool,
    pub performance_mode: bool,
    pub auto_hide_bar: bool,
    pub hide_vinyl_hole: bool,
    pub online_quality: String,
    pub music_folders: Vec<String>,
    pub netease_logged_in: bool,
    pub netease_user: Option<String>,
    pub qq_logged_in: bool,
    pub qq_user: Option<String>,
}

impl Default for AppSettings {
    fn default() -> Self {
        Self {
            theme_mode: "system".to_string(),
            language: "zh-CN".to_string(),
            show_lyrics_translation: true,
            performance_mode: false,
            auto_hide_bar: true,
            hide_vinyl_hole: false,
            online_quality: "exhigh".to_string(),
            music_folders: Vec::new(),
            netease_logged_in: false,
            netease_user: None,
            qq_logged_in: false,
            qq_user: None,
        }
    }
}

/// Event-driven authoritative player state snapshot (emitted ONLY on state changes, never polled).
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlaybackSnapshot {
    pub state_seq: u64,
    pub queue_version: u64,
    pub generation: u64,
    pub status: PlaybackStatus,
    pub error_message: Option<String>,
    pub current_track: Option<Track>,
    pub current_index: i32,
    pub queue_length: u32,
    pub active_queue: ActiveQueueInfo,
    pub play_mode: PlayMode,
    pub sort_mode: SortMode,
    pub duration_ms: u64,
    pub volume: f32,
    pub muted: bool,
    pub cover_path: Option<String>,
    pub ambient_palette: Vec<PaletteRgb>,
    pub lyrics: Vec<LyricLine>,
    pub lyrics_has_translation: bool,
    pub eq: EqState,
}

impl Default for PlaybackSnapshot {
    fn default() -> Self {
        Self {
            state_seq: 0,
            queue_version: 0,
            generation: 0,
            status: PlaybackStatus::Stopped,
            error_message: None,
            current_track: None,
            current_index: -1,
            queue_length: 0,
            active_queue: ActiveQueueInfo::default(),
            play_mode: PlayMode::ListLoop,
            sort_mode: SortMode::Title,
            duration_ms: 0,
            volume: 0.75,
            muted: false,
            cover_path: None,
            ambient_palette: Vec::new(),
            lyrics: Vec::new(),
            lyrics_has_translation: false,
            eq: EqState::default(),
        }
    }
}

/// Low-frequency authoritative playback clock anchor (~2 Hz while playing + immediate on play/pause/seek/load).
/// Flutter uses a display-synced Ticker to interpolate smoothly and subtracts `output_latency_ms`
/// so word-level karaoke lyrics stay locked to what the listener actually hears.
#[derive(Debug, Clone, Copy, Serialize, Deserialize, Default)]
pub struct PlaybackClockEvent {
    pub seq: u64,
    pub generation: u64,
    pub position_ms: u64,
    pub duration_ms: u64,
    pub output_latency_ms: u32,
    pub is_playing: bool,
    pub speed: f32,
    pub anchor_monotonic_ms: u64,
}

/// Dedicated high-frequency (~30 Hz) lightweight FFT spectrum frame.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct SpectrumFrame {
    pub bars: Vec<f32>,
}

/// Discrete one-shot domain events pushed from Rust to attached UI clients.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PlayerEvent {
    pub kind: String,
    pub message: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OnlineAlbumItem {
    pub source: TrackSource,
    pub id: String,
    pub name: String,
    pub artist: String,
    pub cover_url: Option<String>,
    pub year: Option<i32>,
    pub track_count: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct OnlinePlaylistItem {
    pub source: TrackSource,
    pub id: String,
    pub name: String,
    pub creator: String,
    pub cover_url: Option<String>,
    pub play_count: Option<u64>,
    pub track_count: Option<u32>,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct OnlineSearchResult {
    pub tracks: Vec<Track>,
    pub albums: Vec<OnlineAlbumItem>,
    pub playlists: Vec<OnlinePlaylistItem>,
    pub has_more: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize, Default)]
pub struct OnlineExploreResult {
    pub playlists: Vec<OnlinePlaylistItem>,
    pub albums: Vec<OnlineAlbumItem>,
    pub tracks: Vec<Track>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct QrLoginInit {
    pub unikey: String,
    pub qr_url: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct QrLoginPollResult {
    pub status: String,
    pub message: String,
    pub nickname: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LibrarySyncResult {
    pub added_count: u32,
    pub removed_count: u32,
    pub total_count: u32,
}
