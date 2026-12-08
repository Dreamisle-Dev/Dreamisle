use std::collections::HashMap;
use std::fs;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};

use serde::{Deserialize, Serialize};

use crate::models::{ActiveQueueInfo, PlayMode, Playlist, SortMode, Track};

static WRITE_SEQ: AtomicU64 = AtomicU64::new(0);

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct PlayCount {
    pub full: u32,
    pub loop_count: u32,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
pub struct PersistedStats {
    #[serde(default)]
    pub plays: HashMap<String, PlayCount>,
    #[serde(default)]
    pub meta: HashMap<String, Track>,
    pub first_play_date: Option<i64>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct PersistedConfig {
    #[serde(default)]
    pub music_folders: Vec<String>,
    #[serde(default)]
    pub library_tracks: Vec<Track>,
    #[serde(default)]
    pub playlists: Vec<Playlist>,
    #[serde(default)]
    pub queue: Vec<Track>,
    #[serde(default)]
    pub original_queue: Vec<Track>,
    #[serde(default = "default_neg_one")]
    pub current_index: i32,
    #[serde(default)]
    pub active_queue: ActiveQueueInfo,
    #[serde(default)]
    pub play_mode: PlayMode,
    #[serde(default)]
    pub sort_mode: SortMode,
    #[serde(default)]
    pub position_ms: u64,
    #[serde(default = "default_volume")]
    pub volume: f32,
    #[serde(default)]
    pub muted: bool,
    #[serde(default)]
    pub eq_enabled: bool,
    #[serde(default = "default_eq_gains")]
    pub eq_gains: Vec<f64>,
    #[serde(default)]
    pub stats: PersistedStats,
    #[serde(default = "default_theme")]
    pub theme_mode: String,
    #[serde(default = "default_lang")]
    pub language: String,
    #[serde(default = "default_true")]
    pub show_lyrics_translation: bool,
    #[serde(default)]
    pub performance_mode: bool,
    #[serde(default = "default_true")]
    pub auto_hide_bar: bool,
    #[serde(default)]
    pub hide_vinyl_hole: bool,
    #[serde(default = "default_quality")]
    pub online_quality: String,
    #[serde(default)]
    pub netease_cookie: String,
    #[serde(default)]
    pub qq_cookie: String,
}

fn default_neg_one() -> i32 {
    -1
}
fn default_volume() -> f32 {
    0.75
}
fn default_eq_gains() -> Vec<f64> {
    vec![0.0; 10]
}
fn default_theme() -> String {
    "system".to_string()
}
fn default_lang() -> String {
    "zh-CN".to_string()
}
fn default_true() -> bool {
    true
}
fn default_quality() -> String {
    "exhigh".to_string()
}

impl Default for PersistedConfig {
    fn default() -> Self {
        Self {
            music_folders: Vec::new(),
            library_tracks: Vec::new(),
            playlists: Vec::new(),
            queue: Vec::new(),
            original_queue: Vec::new(),
            current_index: -1,
            active_queue: ActiveQueueInfo::default(),
            play_mode: PlayMode::ListLoop,
            sort_mode: SortMode::Title,
            position_ms: 0,
            volume: 0.75,
            muted: false,
            eq_enabled: false,
            eq_gains: vec![0.0; 10],
            stats: PersistedStats::default(),
            theme_mode: "system".to_string(),
            language: "zh-CN".to_string(),
            show_lyrics_translation: true,
            performance_mode: false,
            auto_hide_bar: true,
            hide_vinyl_hole: false,
            online_quality: "exhigh".to_string(),
            netease_cookie: String::new(),
            qq_cookie: String::new(),
        }
    }
}

pub struct ConfigStore {
    pub data_dir: PathBuf,
    config_path: PathBuf,
}

impl ConfigStore {
    pub fn new(data_dir: PathBuf) -> Self {
        let _ = fs::create_dir_all(&data_dir);
        let config_path = data_dir.join("config.json");
        Self {
            data_dir,
            config_path,
        }
    }

    pub fn thumb_dir(&self) -> PathBuf {
        let p = self.data_dir.join("cover-thumbs");
        let _ = fs::create_dir_all(&p);
        p
    }

    pub fn audio_cache_dir(&self) -> PathBuf {
        let p = self.data_dir.join("audio-cache");
        let _ = fs::create_dir_all(&p);
        p
    }

    pub fn load(&self) -> PersistedConfig {
        if !self.config_path.exists() {
            return PersistedConfig::default();
        }
        match fs::read_to_string(&self.config_path)
            .ok()
            .and_then(|s| serde_json::from_str::<PersistedConfig>(&s).ok())
        {
            Some(cfg) => cfg,
            None => {
                // Backup corrupted config before resetting
                let bak = self.data_dir.join(format!(
                    "config.corrupt-{}.json",
                    chrono_like_now_ms()
                ));
                let _ = fs::copy(&self.config_path, bak);
                PersistedConfig::default()
            }
        }
    }

    /// Atomic write (temp file + rename) to prevent half-written JSON on crashes.
    pub fn save_atomic(&self, cfg: &PersistedConfig) {
        let Ok(json) = serde_json::to_string_pretty(cfg) else {
            return;
        };
        let seq = WRITE_SEQ.fetch_add(1, Ordering::Relaxed);
        let tmp = self
            .data_dir
            .join(format!("config.tmp-{}-{}.json", std::process::id(), seq));
        if fs::write(&tmp, json).is_ok() {
            if fs::rename(&tmp, &self.config_path).is_err() {
                let _ = fs::remove_file(&self.config_path);
                let _ = fs::rename(&tmp, &self.config_path);
            }
        }
    }
}

pub fn chrono_like_now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}

pub fn default_data_dir() -> PathBuf {
    dirs::data_dir()
        .unwrap_or_else(|| Path::new(".").to_path_buf())
        .join("dreamisle")
}
