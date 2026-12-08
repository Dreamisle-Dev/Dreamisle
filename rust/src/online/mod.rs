pub mod netease;
pub mod qqmusic;

use std::path::{Path, PathBuf};

use anyhow::{anyhow, Result};
use sha1::{Digest, Sha1};

use crate::models::{
    LyricLine, OnlineExploreResult, OnlineSearchResult, QrLoginInit, QrLoginPollResult, Track,
    TrackSource,
};

pub struct OnlineManager {
    pub netease: netease::NeteaseClient,
    pub qq: qqmusic::QqMusicClient,
    http: reqwest::Client,
}

impl OnlineManager {
    pub fn new(netease_cookie: Option<String>, qq_cookie: Option<String>) -> Self {
        let http = reqwest::Client::builder()
            .user_agent("Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36")
            .timeout(std::time::Duration::from_secs(20))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());

        Self {
            netease: netease::NeteaseClient::new(netease_cookie),
            qq: qqmusic::QqMusicClient::new(qq_cookie),
            http,
        }
    }

    pub async fn search(
        &self,
        source: TrackSource,
        query: &str,
        kind: &str,
        page: u32,
        page_size: u32,
    ) -> Result<OnlineSearchResult> {
        match source {
            TrackSource::Netease => self.netease.search(query, kind, page, page_size).await,
            TrackSource::QqMusic => self.qq.search(query, kind, page, page_size).await,
            TrackSource::Local => Ok(OnlineSearchResult::default()),
        }
    }

    pub async fn explore(&self, source: TrackSource) -> Result<OnlineExploreResult> {
        match source {
            TrackSource::Netease => self.netease.explore().await,
            TrackSource::QqMusic => self.qq.explore().await,
            TrackSource::Local => Ok(OnlineExploreResult::default()),
        }
    }

    pub async fn user_playlists(&self, source: TrackSource) -> Result<Vec<crate::models::OnlinePlaylistItem>> {
        match source {
            TrackSource::Netease => self.netease.user_playlists().await,
            TrackSource::QqMusic => self.qq.user_playlists().await,
            TrackSource::Local => Ok(Vec::new()),
        }
    }

    pub async fn album_tracks(&self, source: TrackSource, album_id: &str) -> Result<Vec<Track>> {
        match source {
            TrackSource::Netease => self.netease.album_tracks(album_id).await,
            TrackSource::QqMusic => self.qq.album_tracks(album_id).await,
            TrackSource::Local => Ok(Vec::new()),
        }
    }

    pub async fn playlist_tracks(&self, source: TrackSource, playlist_id: &str) -> Result<Vec<Track>> {
        match source {
            TrackSource::Netease => self.netease.playlist_tracks(playlist_id).await,
            TrackSource::QqMusic => self.qq.playlist_tracks(playlist_id).await,
            TrackSource::Local => Ok(Vec::new()),
        }
    }

    pub async fn resolve_audio_url(&self, track: &Track, quality: &str) -> Result<(String, String)> {
        let online_id = track
            .online_id
            .as_deref()
            .ok_or_else(|| anyhow!("曲目缺少在线 ID"))?;
        match track.source {
            TrackSource::Netease => self.netease.resolve_song_url(online_id, quality).await,
            TrackSource::QqMusic => self.qq.resolve_song_url(online_id, quality).await,
            TrackSource::Local => Err(anyhow!("本地曲目无需解析在线链接")),
        }
    }

    pub async fn fetch_lyrics(&self, track: &Track) -> Result<Vec<LyricLine>> {
        let Some(online_id) = track.online_id.as_deref() else {
            return Ok(Vec::new());
        };
        match track.source {
            TrackSource::Netease => {
                self.netease
                    .fetch_lyrics(online_id, Some(&track.title), Some(&track.artist))
                    .await
            }
            TrackSource::QqMusic => {
                self.qq
                    .fetch_lyrics(online_id, Some(&track.title), Some(&track.artist))
                    .await
            }
            TrackSource::Local => Ok(Vec::new()),
        }
    }

    /// Auto-match missing lyrics for a local track: tries NetEase first, then QQ Music.
    pub async fn match_lyrics_for_local(&self, title: &str, artist: &str) -> Option<Vec<LyricLine>> {
        let q = if artist.is_empty() || artist.eq_ignore_ascii_case("unknown") {
            title.to_string()
        } else {
            format!("{title} {artist}")
        };
        if let Ok(res) = self.netease.search(&q, "tracks", 1, 3).await {
            if let Some(best) = pick_best_match(&res.tracks, title, artist) {
                if let Ok(lines) = self.fetch_lyrics(best).await {
                    if !lines.is_empty() {
                        return Some(lines);
                    }
                }
            }
        }
        if let Ok(res) = self.qq.search(&q, "tracks", 1, 3).await {
            if let Some(best) = pick_best_match(&res.tracks, title, artist) {
                if let Ok(lines) = self.fetch_lyrics(best).await {
                    if !lines.is_empty() {
                        return Some(lines);
                    }
                }
            }
        }
        None
    }

    /// Auto-match missing cover URL for a local track: tries NetEase first, then QQ Music.
    pub async fn match_cover_url_for_local(&self, title: &str, artist: &str) -> Option<String> {
        let q = if artist.is_empty() || artist.eq_ignore_ascii_case("unknown") {
            title.to_string()
        } else {
            format!("{title} {artist}")
        };
        if let Ok(res) = self.netease.search(&q, "tracks", 1, 3).await {
            if let Some(best) = pick_best_match(&res.tracks, title, artist) {
                if let Some(url) = best.artwork_url.clone() {
                    return Some(url);
                }
            }
        }
        if let Ok(res) = self.qq.search(&q, "tracks", 1, 3).await {
            if let Some(best) = pick_best_match(&res.tracks, title, artist) {
                if let Some(url) = best.artwork_url.clone() {
                    return Some(url);
                }
            }
        }
        None
    }

    pub async fn download_image_bytes(&self, url: &str) -> Option<Vec<u8>> {
        let resp = self
            .http
            .get(url)
            .header("Referer", "https://music.163.com/")
            .send()
            .await
            .ok()?;
        if !resp.status().is_success() {
            return None;
        }
        resp.bytes().await.ok().map(|b| b.to_vec())
    }

    /// Download online audio stream to local cache file for reliable, glitch-free, seekable Symphonia playback.
    pub async fn download_audio_to_cache(
        &self,
        cache_dir: &Path,
        track: &Track,
        url: &str,
        ext: &str,
    ) -> Result<PathBuf> {
        tokio::fs::create_dir_all(cache_dir).await?;
        let mut hasher = Sha1::new();
        hasher.update(format!("{}:{}:{}", track.id, ext, url.split('?').next().unwrap_or(url)).as_bytes());
        let hash = hex::encode(hasher.finalize());
        let clean_ext = if ext.is_empty() { "mp3" } else { ext };
        let dest = cache_dir.join(format!("{hash}.{clean_ext}"));

        if let Ok(meta) = tokio::fs::metadata(&dest).await {
            if meta.is_file() && meta.len() > 8192 {
                return Ok(dest);
            }
        }

        let referer = match track.source {
            TrackSource::QqMusic => "https://y.qq.com/",
            _ => "https://music.163.com/",
        };
        let resp = self
            .http
            .get(url)
            .header("Referer", referer)
            .send()
            .await
            .map_err(|e| anyhow!("在线音频下载失败: {e}"))?;

        if !resp.status().is_success() {
            return Err(anyhow!("在线音频请求失败: HTTP {}", resp.status()));
        }

        let bytes = resp
            .bytes()
            .await
            .map_err(|e| anyhow!("读取在线音频数据失败: {e}"))?;
        if bytes.len() < 2048 {
            return Err(anyhow!("在线音频内容无效（可能需要登录或会员权限）"));
        }

        let tmp = cache_dir.join(format!("{hash}.{clean_ext}.part"));
        tokio::fs::write(&tmp, &bytes).await?;
        tokio::fs::rename(&tmp, &dest).await?;
        Ok(dest)
    }

    pub async fn netease_qr_init(&self) -> Result<QrLoginInit> {
        self.netease.qr_init().await
    }

    pub async fn netease_qr_poll(&self, unikey: &str) -> Result<(QrLoginPollResult, Option<String>)> {
        self.netease.qr_poll(unikey).await
    }
}

fn pick_best_match<'a>(tracks: &'a [Track], title: &str, artist: &str) -> Option<&'a Track> {
    let t_low = title.trim().to_lowercase();
    let a_low = artist.trim().to_lowercase();
    tracks
        .iter()
        .max_by_key(|cand| {
            let ct = cand.title.to_lowercase();
            let ca = cand.artist.to_lowercase();
            let mut score = 0i32;
            if ct == t_low {
                score += 50;
            } else if ct.contains(&t_low) || t_low.contains(&ct) {
                score += 25;
            }
            if !a_low.is_empty() && a_low != "unknown" {
                if ca == a_low {
                    score += 40;
                } else if ca.contains(&a_low) || a_low.contains(&ca) {
                    score += 20;
                }
            }
            score
        })
        .or_else(|| tracks.first())
}
