use std::time::Duration;

use anyhow::{anyhow, Result};
use base64::Engine;
use parking_lot::RwLock;
use serde_json::{json, Value};

use crate::lyrics::parse_lyrics_full;
use crate::models::{
    LyricLine, OnlineAlbumItem, OnlineExploreResult, OnlinePlaylistItem, OnlineSearchResult, Track,
    TrackSource,
};

const USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36";

pub struct QqMusicClient {
    http: reqwest::Client,
    cookie: RwLock<String>,
}

impl QqMusicClient {
    pub fn new(initial_cookie: Option<String>) -> Self {
        let http = reqwest::Client::builder()
            .user_agent(USER_AGENT)
            .timeout(Duration::from_secs(15))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());
        Self {
            http,
            cookie: RwLock::new(initial_cookie.unwrap_or_default()),
        }
    }

    pub fn set_cookie(&self, raw_cookie: String) {
        *self.cookie.write() = raw_cookie.trim().to_string();
    }

    pub fn get_cookie(&self) -> String {
        self.cookie.read().clone()
    }

    pub fn is_logged_in(&self) -> bool {
        let c = self.cookie.read();
        c.contains("qm_keyst=") || c.contains("qqmusic_key=")
    }

    pub fn extract_uin(&self) -> String {
        let c = self.cookie.read();
        for part in c.split(';') {
            let kv = part.trim();
            for prefix in ["uin=", "wxuin=", "p_uin="] {
                if let Some(val) = kv.strip_prefix(prefix) {
                    let digits: String = val.chars().filter(|ch| ch.is_ascii_digit()).collect();
                    if !digits.is_empty() {
                        return digits;
                    }
                }
            }
        }
        "0".to_string()
    }

    async fn musicu_post(&self, payload: Value) -> Result<Value> {
        let mut req = self
            .http
            .post("https://u.y.qq.com/cgi-bin/musicu.fcg")
            .header("Referer", "https://y.qq.com/")
            .header("Origin", "https://y.qq.com")
            .header("Content-Type", "application/json;charset=UTF-8")
            .json(&payload);

        let cookie = self.cookie.read().clone();
        if !cookie.is_empty() {
            req = req.header("Cookie", cookie);
        }

        let resp = req
            .send()
            .await
            .map_err(|e| anyhow!("QQ音乐请求失败: {e}"))?;
        let text = resp
            .text()
            .await
            .map_err(|e| anyhow!("读取QQ音乐响应失败: {e}"))?;
        serde_json::from_str(&text).map_err(|e| anyhow!("QQ音乐 JSON 解析失败: {e}"))
    }

    pub async fn search(
        &self,
        query: &str,
        kind: &str,
        page: u32,
        page_size: u32,
    ) -> Result<OnlineSearchResult> {
        let search_type = match kind {
            "albums" => 2,
            "playlists" => 3,
            _ => 0,
        };
        let payload = json!({
            "comm": {
                "ct": 19,
                "cv": 1859,
                "uin": self.extract_uin(),
            },
            "req": {
                "method": "DoSearchForQQMusicDesktop",
                "module": "music.search.SearchCgiService",
                "param": {
                    "grp": 1,
                    "num_per_page": page_size.clamp(1, 50),
                    "page_num": page.max(1),
                    "query": query,
                    "search_type": search_type,
                }
            }
        });

        let val = self.musicu_post(payload).await?;
        let body = &val["req"]["data"]["body"];
        let mut out = OnlineSearchResult::default();

        match kind {
            "albums" => {
                if let Some(arr) = body["album"]["list"].as_array() {
                    for item in arr {
                        if let Some(a) = parse_qq_album(item) {
                            out.albums.push(a);
                        }
                    }
                    out.has_more = out.albums.len() as u32 >= page_size;
                }
            }
            "playlists" => {
                if let Some(arr) = body["songlist"]["list"].as_array() {
                    for item in arr {
                        if let Some(p) = parse_qq_playlist(item) {
                            out.playlists.push(p);
                        }
                    }
                    out.has_more = out.playlists.len() as u32 >= page_size;
                }
            }
            _ => {
                if let Some(arr) = body["song"]["list"].as_array() {
                    for item in arr {
                        if let Some(t) = parse_qq_track(item) {
                            out.tracks.push(t);
                        }
                    }
                    out.has_more = out.tracks.len() as u32 >= page_size;
                }
            }
        }
        Ok(out)
    }

    pub async fn explore(&self) -> Result<OnlineExploreResult> {
        let payload = json!({
            "comm": { "ct": 24, "cv": 0 },
            "recomPlaylist": {
                "method": "get_hot_recommend",
                "param": { "async": 1, "cmd": 2 },
                "module": "playlist.HotRecommendServer"
            },
            "new_album": {
                "module": "newalbum.NewAlbumServer",
                "method": "get_new_album_info",
                "param": { "area": 1, "sin": 0, "num": 18 }
            }
        });

        let val = self.musicu_post(payload).await?;
        let mut out = OnlineExploreResult::default();

        if let Some(arr) = val["recomPlaylist"]["data"]["v_hot"].as_array() {
            for item in arr {
                let id = item["content_id"]
                    .as_u64()
                    .map(|v| v.to_string())
                    .or_else(|| item["content_id"].as_str().map(|s| s.to_string()))
                    .unwrap_or_default();
                let name = item["title"].as_str().unwrap_or("").trim().to_string();
                if id.is_empty() || name.is_empty() {
                    continue;
                }
                out.playlists.push(OnlinePlaylistItem {
                    source: TrackSource::QqMusic,
                    id,
                    name,
                    creator: item["username"].as_str().unwrap_or("QQ音乐推荐").to_string(),
                    cover_url: item["cover"].as_str().map(|s| s.to_string()),
                    play_count: item["listen_num"].as_u64(),
                    track_count: None,
                });
            }
        }

        if let Some(arr) = val["new_album"]["data"]["albums"].as_array() {
            for item in arr {
                let mid = item["mid"].as_str().unwrap_or("").to_string();
                let name = item["name"].as_str().unwrap_or("").trim().to_string();
                if mid.is_empty() || name.is_empty() {
                    continue;
                }
                let artist = item["singers"]
                    .as_array()
                    .map(|a| {
                        a.iter()
                            .filter_map(|s| s["name"].as_str())
                            .collect::<Vec<_>>()
                            .join(" / ")
                    })
                    .filter(|s| !s.is_empty())
                    .unwrap_or_else(|| "Unknown".to_string());
                let year = item["release_time"]
                    .as_str()
                    .and_then(|s| s.get(0..4))
                    .and_then(|y| y.parse().ok());
                out.albums.push(OnlineAlbumItem {
                    source: TrackSource::QqMusic,
                    id: mid.clone(),
                    name,
                    artist,
                    cover_url: Some(qq_album_cover_url(&mid)),
                    year,
                    track_count: None,
                });
            }
        }

        Ok(out)
    }

    pub async fn user_playlists(&self) -> Result<Vec<OnlinePlaylistItem>> {
        let uin = self.extract_uin();
        if uin == "0" || !self.is_logged_in() {
            return Err(anyhow!("请先在设置中配置 QQ 音乐 Cookie"));
        }
        let url = format!(
            "https://c.y.qq.com/rsc/fcgi-bin/fcg_get_profile_homepage.fcg?cid=205360838&userid={uin}&reqfrom=1&format=json"
        );
        let cookie = self.cookie.read().clone();
        let resp = self
            .http
            .get(&url)
            .header("Referer", "https://y.qq.com/")
            .header("Cookie", cookie)
            .send()
            .await
            .map_err(|e| anyhow!("获取 QQ 音乐用户歌单失败: {e}"))?;
        let val: Value = resp.json().await.map_err(|e| anyhow!("解析用户歌单失败: {e}"))?;
        let mut out = Vec::new();
        if let Some(arr) = val["data"]["mydiss"]["list"].as_array() {
            for item in arr {
                let id = item["dissid"]
                    .as_u64()
                    .map(|v| v.to_string())
                    .or_else(|| item["dissid"].as_str().map(|s| s.to_string()))
                    .unwrap_or_default();
                let name = item["title"].as_str().unwrap_or("").trim().to_string();
                if id.is_empty() || name.is_empty() {
                    continue;
                }
                out.push(OnlinePlaylistItem {
                    source: TrackSource::QqMusic,
                    id,
                    name,
                    creator: "我的歌单".to_string(),
                    cover_url: item["picurl"].as_str().filter(|u| !u.is_empty()).map(|s| s.to_string()),
                    play_count: None,
                    track_count: None,
                });
            }
        }
        Ok(out)
    }

    pub async fn album_tracks(&self, album_mid: &str) -> Result<Vec<Track>> {
        let payload = json!({
            "comm": { "ct": 24, "cv": 10000 },
            "albumSonglist": {
                "method": "GetAlbumSongList",
                "param": {
                    "albumMid": album_mid,
                    "albumID": 0,
                    "begin": 0,
                    "num": 100,
                    "order": 2
                },
                "module": "music.musichallAlbum.AlbumSongList"
            }
        });
        let val = self.musicu_post(payload).await?;
        let mut out = Vec::new();
        if let Some(arr) = val["albumSonglist"]["data"]["songList"].as_array() {
            for item in arr {
                let song_info = if item["songInfo"].is_object() {
                    &item["songInfo"]
                } else {
                    item
                };
                if let Some(t) = parse_qq_track(song_info) {
                    out.push(t);
                }
            }
        }
        Ok(out)
    }

    pub async fn playlist_tracks(&self, playlist_id: &str) -> Result<Vec<Track>> {
        let url = format!(
            "https://c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?type=1&json=1&utf8=1&onlysong=0&disstid={playlist_id}&format=json"
        );
        let mut req = self
            .http
            .get(&url)
            .header("Referer", "https://y.qq.com/");
        let cookie = self.cookie.read().clone();
        if !cookie.is_empty() {
            req = req.header("Cookie", cookie);
        }
        let resp = req
            .send()
            .await
            .map_err(|e| anyhow!("获取QQ音乐歌单详情失败: {e}"))?;
        let val: Value = resp
            .json()
            .await
            .map_err(|e| anyhow!("解析QQ音乐歌单失败: {e}"))?;
        let mut out = Vec::new();
        if let Some(arr) = val["cdlist"]
            .as_array()
            .and_then(|a| a.first())
            .and_then(|cd| cd["songlist"].as_array())
        {
            for item in arr {
                if let Some(t) = parse_qq_track_legacy(item) {
                    out.push(t);
                }
            }
        }
        Ok(out)
    }

    pub async fn resolve_song_url(&self, song_mid: &str, quality: &str) -> Result<(String, String)> {
        let uin = self.extract_uin();
        let guid = "1429839143";

        // Try preferred quality prefixes in descending order
        let prefixes: &[(&str, &str)] = match quality {
            "lossless" | "hires" | "sq" => &[("F000", "flac"), ("M800", "mp3"), ("M500", "mp3"), ("C400", "m4a")],
            "standard" => &[("M500", "mp3"), ("C400", "m4a")],
            _ => &[("M800", "mp3"), ("M500", "mp3"), ("C400", "m4a")],
        };

        for &(prefix, ext) in prefixes {
            let filename = format!("{prefix}{song_mid}{song_mid}.{ext}");
            let payload = json!({
                "comm": {
                    "uin": uin,
                    "format": "json",
                    "ct": 24,
                    "cv": 0
                },
                "req_0": {
                    "module": "vkey.GetVkeyServer",
                    "method": "CgiGetVkey",
                    "param": {
                        "guid": guid,
                        "songmid": [song_mid],
                        "songtype": [0],
                        "uin": uin,
                        "loginflag": 1,
                        "platform": "20",
                        "filename": [filename]
                    }
                }
            });

            if let Ok(val) = self.musicu_post(payload).await {
                let data = &val["req_0"]["data"];
                let purl = data["midurlinfo"]
                    .as_array()
                    .and_then(|a| a.first())
                    .and_then(|x| x["purl"].as_str())
                    .unwrap_or("");
                if !purl.is_empty() {
                    let sip = data["sip"]
                        .as_array()
                        .and_then(|a| a.first())
                        .and_then(|s| s.as_str())
                        .filter(|s| !s.is_empty())
                        .unwrap_or("https://ws.stream.qqmusic.qq.com/");
                    let base = sip.replacen("http://", "https://", 1);
                    return Ok((format!("{base}{purl}"), ext.to_string()));
                }
            }
        }

        // Also try default filename-less vkey query
        let payload = json!({
            "comm": { "uin": uin, "format": "json", "ct": 24, "cv": 0 },
            "req_0": {
                "module": "vkey.GetVkeyServer",
                "method": "CgiGetVkey",
                "param": {
                    "guid": guid,
                    "songmid": [song_mid],
                    "songtype": [0],
                    "uin": uin,
                    "loginflag": 1,
                    "platform": "20"
                }
            }
        });
        if let Ok(val) = self.musicu_post(payload).await {
            let data = &val["req_0"]["data"];
            let purl = data["midurlinfo"]
                .as_array()
                .and_then(|a| a.first())
                .and_then(|x| x["purl"].as_str())
                .unwrap_or("");
            if !purl.is_empty() {
                let sip = data["sip"]
                    .as_array()
                    .and_then(|a| a.first())
                    .and_then(|s| s.as_str())
                    .filter(|s| !s.is_empty())
                    .unwrap_or("https://ws.stream.qqmusic.qq.com/");
                let ext = if purl.contains(".flac") {
                    "flac"
                } else if purl.contains(".mp3") {
                    "mp3"
                } else {
                    "m4a"
                };
                return Ok((format!("{}{}", sip.replacen("http://", "https://", 1), purl), ext.to_string()));
            }
        }

        Err(anyhow!("未能获取 QQ 音乐播放链接（可能是 VIP 曲目，请在设置中配置 QQ 音乐 Cookie）"))
    }

    pub async fn fetch_lyrics(
        &self,
        song_mid: &str,
        title: Option<&str>,
        artist: Option<&str>,
    ) -> Result<Vec<LyricLine>> {
        let url = format!(
            "https://c.y.qq.com/lyric/fcgi-bin/fcg_query_lyric_new.fcg?songmid={song_mid}&format=json&nobase64=0"
        );
        let resp = self
            .http
            .get(&url)
            .header("Referer", "https://y.qq.com/")
            .send()
            .await
            .map_err(|e| anyhow!("获取QQ音乐歌词失败: {e}"))?;
        let val: Value = resp.json().await.map_err(|e| anyhow!("解析QQ音乐歌词失败: {e}"))?;

        let b64 = base64::engine::general_purpose::STANDARD;
        let lrc = val["lyric"]
            .as_str()
            .and_then(|s| b64.decode(s).ok())
            .and_then(|b| String::from_utf8(b).ok())
            .unwrap_or_default();
        let trans = val["trans"]
            .as_str()
            .and_then(|s| b64.decode(s).ok())
            .and_then(|b| String::from_utf8(b).ok());

        Ok(parse_lyrics_full(&lrc, trans.as_deref(), None, title, artist))
    }
}

fn qq_album_cover_url(album_mid: &str) -> String {
    format!("https://y.gtimg.cn/music/photo_new/T002R500x500M000{album_mid}.jpg")
}

fn parse_qq_track(item: &Value) -> Option<Track> {
    let mid = item["mid"].as_str()?.trim().to_string();
    if mid.is_empty() {
        return None;
    }
    let title = item["name"]
        .as_str()
        .or_else(|| item["title"].as_str())?
        .trim()
        .to_string();
    let artist = item["singer"]
        .as_array()
        .map(|arr| {
            arr.iter()
                .filter_map(|s| s["name"].as_str())
                .collect::<Vec<_>>()
                .join(" / ")
        })
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "Unknown".to_string());
    let album = item["album"]["name"]
        .as_str()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let album_mid = item["album"]["mid"]
        .as_str()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let artwork_url = album_mid.as_deref().map(qq_album_cover_url);
    let duration_ms = item["interval"].as_u64().unwrap_or(0) * 1000;

    let file_obj = &item["file"];
    let quality_tier = if file_obj["size_hires"].as_u64().unwrap_or(0) > 0 {
        "hires"
    } else if file_obj["size_flac"].as_u64().unwrap_or(0) > 0 {
        "sq"
    } else {
        "hq"
    }
    .to_string();

    Some(Track {
        id: format!("qqmusic:{mid}"),
        source: TrackSource::QqMusic,
        title,
        artist,
        album,
        track_no: item["index_album"].as_u64().map(|v| v as u32),
        disc_no: item["index_cd"].as_u64().map(|v| v as u32),
        year: None,
        duration_ms,
        bitrate: Some(320_000),
        sample_rate: Some(44_100),
        bits_per_sample: None,
        codec: Some("QQ Music".to_string()),
        quality_tier,
        cover_path: None,
        artwork_url,
        online_id: Some(mid),
        album_id: album_mid,
    })
}

fn parse_qq_track_legacy(item: &Value) -> Option<Track> {
    let mid = item["songmid"].as_str()?.trim().to_string();
    if mid.is_empty() {
        return None;
    }
    let title = item["songname"].as_str()?.trim().to_string();
    let artist = item["singer"]
        .as_array()
        .map(|arr| {
            arr.iter()
                .filter_map(|s| s["name"].as_str())
                .collect::<Vec<_>>()
                .join(" / ")
        })
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "Unknown".to_string());
    let album = item["albumname"]
        .as_str()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let album_mid = item["albummid"]
        .as_str()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let artwork_url = album_mid.as_deref().map(qq_album_cover_url);
    let duration_ms = item["interval"].as_u64().unwrap_or(0) * 1000;

    Some(Track {
        id: format!("qqmusic:{mid}"),
        source: TrackSource::QqMusic,
        title,
        artist,
        album,
        track_no: None,
        disc_no: None,
        year: None,
        duration_ms,
        bitrate: Some(320_000),
        sample_rate: Some(44_100),
        bits_per_sample: None,
        codec: Some("QQ Music".to_string()),
        quality_tier: "hq".to_string(),
        cover_path: None,
        artwork_url,
        online_id: Some(mid),
        album_id: album_mid,
    })
}

fn parse_qq_album(item: &Value) -> Option<OnlineAlbumItem> {
    let mid = item["albumMID"]
        .as_str()
        .or_else(|| item["albumMid"].as_str())?
        .trim()
        .to_string();
    if mid.is_empty() {
        return None;
    }
    let name = item["albumName"].as_str()?.trim().to_string();
    let artist = item["singerName"]
        .as_str()
        .unwrap_or("Unknown")
        .to_string();
    let cover_url = item["albumPic"]
        .as_str()
        .filter(|u| !u.is_empty())
        .map(|s| s.to_string())
        .or_else(|| Some(qq_album_cover_url(&mid)));
    let year = item["publicTime"]
        .as_str()
        .and_then(|s| s.get(0..4))
        .and_then(|y| y.parse().ok());
    Some(OnlineAlbumItem {
        source: TrackSource::QqMusic,
        id: mid,
        name,
        artist,
        cover_url,
        year,
        track_count: item["song_count"].as_u64().map(|v| v as u32),
    })
}

fn parse_qq_playlist(item: &Value) -> Option<OnlinePlaylistItem> {
    let id = item["dissid"]
        .as_str()
        .map(|s| s.to_string())
        .or_else(|| item["dissid"].as_u64().map(|v| v.to_string()))?;
    let name = item["dissname"].as_str()?.trim().to_string();
    let creator = item["creator"]["name"]
        .as_str()
        .unwrap_or("QQ音乐歌单")
        .to_string();
    let cover_url = item["imgurl"]
        .as_str()
        .filter(|u| !u.is_empty())
        .map(|s| s.to_string());
    Some(OnlinePlaylistItem {
        source: TrackSource::QqMusic,
        id,
        name,
        creator,
        cover_url,
        play_count: item["listennum"].as_u64(),
        track_count: item["song_count"].as_u64().map(|v| v as u32),
    })
}
