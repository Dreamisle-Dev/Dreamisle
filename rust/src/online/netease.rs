use std::time::Duration;

use aes::Aes128;
use anyhow::{anyhow, Result};
use cipher::block_padding::Pkcs7;
use cipher::{BlockEncryptMut, KeyInit};
use md5::{Digest, Md5};
use parking_lot::RwLock;
use serde_json::{json, Value};

use crate::lyrics::parse_lyrics_full;
use crate::models::{
    LyricLine, OnlineAlbumItem, OnlineExploreResult, OnlinePlaylistItem, OnlineSearchResult,
    QrLoginInit, QrLoginPollResult, Track, TrackSource,
};

const EAPI_KEY: &[u8; 16] = b"e82ckenh8dichen8";
const USER_AGENT: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36";

type Aes128EcbEnc = ecb::Encryptor<Aes128>;

fn eapi_encrypt(api_path: &str, payload: &Value) -> String {
    let text = serde_json::to_string(payload).unwrap_or_else(|_| "{}".to_string());
    let msg = format!("nobody{api_path}use{text}md5forencrypt");
    let mut md5 = Md5::new();
    md5.update(msg.as_bytes());
    let digest = hex::encode(md5.finalize());
    let plain = format!("{api_path}-36cd479b6b5-{text}-36cd479b6b5-{digest}");
    let plain_bytes = plain.as_bytes();
    let mut buf = vec![0u8; plain_bytes.len() + 16];
    buf[..plain_bytes.len()].copy_from_slice(plain_bytes);
    let encrypted = Aes128EcbEnc::new(EAPI_KEY.into())
        .encrypt_padded_mut::<Pkcs7>(&mut buf, plain_bytes.len())
        .unwrap_or(&[]);
    hex::encode_upper(encrypted)
}

pub struct NeteaseClient {
    http: reqwest::Client,
    cookie: RwLock<String>,
    uid: RwLock<Option<u64>>,
    nickname: RwLock<Option<String>>,
}

impl NeteaseClient {
    pub fn new(initial_cookie: Option<String>) -> Self {
        let http = reqwest::Client::builder()
            .user_agent(USER_AGENT)
            .timeout(Duration::from_secs(15))
            .build()
            .unwrap_or_else(|_| reqwest::Client::new());
        Self {
            http,
            cookie: RwLock::new(initial_cookie.unwrap_or_default()),
            uid: RwLock::new(None),
            nickname: RwLock::new(None),
        }
    }

    pub fn set_cookie(&self, raw_cookie: String) {
        *self.cookie.write() = raw_cookie.trim().to_string();
        *self.uid.write() = None;
        *self.nickname.write() = None;
    }

    pub fn get_cookie(&self) -> String {
        self.cookie.read().clone()
    }

    pub fn is_logged_in(&self) -> bool {
        let c = self.cookie.read();
        c.contains("MUSIC_U=")
    }

    pub fn cached_nickname(&self) -> Option<String> {
        self.nickname.read().clone()
    }

    fn build_cookie_header(&self) -> String {
        let base = "os=pc; appver=3.0.18.203152; channel=netease";
        let user = self.cookie.read().clone();
        if user.trim().is_empty() {
            base.to_string()
        } else {
            format!("{base}; {user}")
        }
    }

    async fn eapi_post(&self, api_path: &str, mut payload: Value) -> Result<(Value, Vec<String>)> {
        let header_obj = json!({
            "os": "pc",
            "appver": "3.0.18.203152",
            "channel": "netease",
            "osver": "Microsoft-Windows-10-Professional-build-22631-64bit",
            "requestId": format!("20000000_{}", rand::random::<u32>() % 9000 + 1000)
        });
        if let Some(map) = payload.as_object_mut() {
            map.insert("header".to_string(), Value::String(header_obj.to_string()));
            map.insert("e_r".to_string(), Value::Bool(false));
        }

        let params = eapi_encrypt(api_path, &payload);
        let eapi_path = api_path.replacen("/api/", "/eapi/", 1);
        let url = format!("https://interface3.music.163.com{eapi_path}");

        let resp = self
            .http
            .post(&url)
            .header("Referer", "https://music.163.com/")
            .header("Origin", "https://music.163.com")
            .header("Cookie", self.build_cookie_header())
            .header("Content-Type", "application/x-www-form-urlencoded")
            .body(format!("params={params}"))
            .send()
            .await
            .map_err(|e| anyhow!("网易云请求失败: {e}"))?;

        let set_cookies: Vec<String> = resp
            .headers()
            .get_all(reqwest::header::SET_COOKIE)
            .iter()
            .filter_map(|v| v.to_str().ok().map(|s| s.to_string()))
            .collect();

        let text = resp
            .text()
            .await
            .map_err(|e| anyhow!("读取网易云响应失败: {e}"))?;
        let json_val: Value =
            serde_json::from_str(&text).map_err(|e| anyhow!("网易云 JSON 解析失败: {e}"))?;
        Ok((json_val, set_cookies))
    }

    pub async fn fetch_account_info(&self) -> Result<(Option<u64>, Option<String>)> {
        if !self.is_logged_in() {
            return Ok((None, None));
        }
        let (val, _) = self.eapi_post("/api/nuser/account/get", json!({})).await?;
        let uid = val["profile"]["userId"]
            .as_u64()
            .or_else(|| val["account"]["id"].as_u64());
        let nick = val["profile"]["nickname"].as_str().map(|s| s.to_string());
        *self.uid.write() = uid;
        *self.nickname.write() = nick.clone();
        Ok((uid, nick))
    }

    pub async fn qr_init(&self) -> Result<QrLoginInit> {
        let (val, _) = self
            .eapi_post("/api/login/qrcode/unikey", json!({ "type": 1 }))
            .await?;
        let unikey = val["unikey"]
            .as_str()
            .ok_or_else(|| anyhow!("获取网易云二维码 key 失败"))?
            .to_string();
        let qr_url = format!("https://music.163.com/login?codekey={unikey}");
        Ok(QrLoginInit { unikey, qr_url })
    }

    pub async fn qr_poll(&self, unikey: &str) -> Result<(QrLoginPollResult, Option<String>)> {
        let (val, set_cookies) = self
            .eapi_post(
                "/api/login/qrcode/client/login",
                json!({ "type": 1, "key": unikey }),
            )
            .await?;
        let code = val["code"].as_i64().unwrap_or(0);
        let message = val["message"].as_str().unwrap_or("").to_string();

        match code {
            800 => Ok((
                QrLoginPollResult {
                    status: "expired".into(),
                    message: if message.is_empty() { "二维码已过期".into() } else { message },
                    nickname: None,
                },
                None,
            )),
            801 => Ok((
                QrLoginPollResult {
                    status: "waiting".into(),
                    message: "等待扫码".into(),
                    nickname: None,
                },
                None,
            )),
            802 => Ok((
                QrLoginPollResult {
                    status: "scanned".into(),
                    message: "已扫码，请在手机端确认登录".into(),
                    nickname: val["nickname"].as_str().map(|s| s.to_string()),
                },
                None,
            )),
            803 => {
                let mut pairs = Vec::new();
                for sc in set_cookies {
                    if let Some(first) = sc.split(';').next() {
                        if first.contains('=') {
                            pairs.push(first.trim().to_string());
                        }
                    }
                }
                let cookie_str = pairs.join("; ");
                if !cookie_str.is_empty() {
                    self.set_cookie(cookie_str.clone());
                }
                let (_, nick) = self.fetch_account_info().await.unwrap_or((None, None));
                Ok((
                    QrLoginPollResult {
                        status: "confirmed".into(),
                        message: "登录成功".into(),
                        nickname: nick,
                    },
                    Some(cookie_str),
                ))
            }
            _ => Ok((
                QrLoginPollResult {
                    status: "error".into(),
                    message: if message.is_empty() {
                        format!("登录状态码: {code}")
                    } else {
                        message
                    },
                    nickname: None,
                },
                None,
            )),
        }
    }

    pub async fn search(
        &self,
        query: &str,
        kind: &str,
        page: u32,
        page_size: u32,
    ) -> Result<OnlineSearchResult> {
        let search_type = match kind {
            "albums" => 10,
            "playlists" => 1000,
            _ => 1,
        };
        let limit = page_size.clamp(1, 50);
        let offset = page.saturating_sub(1) * limit;
        let (val, _) = self
            .eapi_post(
                "/api/cloudsearch/pc",
                json!({
                    "s": query,
                    "type": search_type,
                    "limit": limit,
                    "offset": offset,
                    "total": true,
                }),
            )
            .await?;

        let result = &val["result"];
        let mut out = OnlineSearchResult::default();
        match kind {
            "albums" => {
                if let Some(arr) = result["albums"].as_array() {
                    for item in arr {
                        if let Some(a) = parse_netease_album(item) {
                            out.albums.push(a);
                        }
                    }
                    let total = result["albumCount"].as_u64().unwrap_or(0);
                    out.has_more = (offset as u64 + out.albums.len() as u64) < total;
                }
            }
            "playlists" => {
                if let Some(arr) = result["playlists"].as_array() {
                    for item in arr {
                        if let Some(p) = parse_netease_playlist(item) {
                            out.playlists.push(p);
                        }
                    }
                    let total = result["playlistCount"].as_u64().unwrap_or(0);
                    out.has_more = (offset as u64 + out.playlists.len() as u64) < total;
                }
            }
            _ => {
                if let Some(arr) = result["songs"].as_array() {
                    for item in arr {
                        if let Some(t) = parse_netease_track(item) {
                            out.tracks.push(t);
                        }
                    }
                    let total = result["songCount"].as_u64().unwrap_or(0);
                    out.has_more = (offset as u64 + out.tracks.len() as u64) < total;
                }
            }
        }
        Ok(out)
    }

    pub async fn explore(&self) -> Result<OnlineExploreResult> {
        let mut out = OnlineExploreResult::default();

        if let Ok((val, _)) = self
            .eapi_post(
                "/api/personalized/playlist",
                json!({ "limit": 18, "total": true, "n": 1000 }),
            )
            .await
        {
            if let Some(arr) = val["result"].as_array() {
                for item in arr {
                    let id = item["id"].as_u64().map(|v| v.to_string()).unwrap_or_default();
                    let name = item["name"].as_str().unwrap_or("").to_string();
                    if id.is_empty() || name.is_empty() {
                        continue;
                    }
                    out.playlists.push(OnlinePlaylistItem {
                        source: TrackSource::Netease,
                        id,
                        name,
                        creator: item["copywriter"].as_str().unwrap_or("网易云推荐").to_string(),
                        cover_url: item["picUrl"]
                            .as_str()
                            .map(|u| format!("{u}?param=400y400")),
                        play_count: item["playCount"].as_u64(),
                        track_count: item["trackCount"].as_u64().map(|v| v as u32),
                    });
                }
            }
        }

        if let Ok((val, _)) = self
            .eapi_post(
                "/api/album/new",
                json!({ "area": "ALL", "limit": 18, "offset": 0, "total": true }),
            )
            .await
        {
            if let Some(arr) = val["albums"].as_array() {
                for item in arr {
                    if let Some(a) = parse_netease_album(item) {
                        out.albums.push(a);
                    }
                }
            }
        }

        Ok(out)
    }

    pub async fn user_playlists(&self) -> Result<Vec<OnlinePlaylistItem>> {
        let cached_uid = *self.uid.read();
        let uid = match cached_uid {
            Some(u) => u,
            None => {
                let (u, _) = self.fetch_account_info().await?;
                u.ok_or_else(|| anyhow!("请先登录网易云音乐账号"))?
            }
        };
        let (val, _) = self
            .eapi_post(
                "/api/user/playlist",
                json!({ "uid": uid, "limit": 100, "offset": 0, "includeVideo": false }),
            )
            .await?;
        let mut out = Vec::new();
        if let Some(arr) = val["playlist"].as_array() {
            for item in arr {
                if let Some(p) = parse_netease_playlist(item) {
                    out.push(p);
                }
            }
        }
        Ok(out)
    }

    pub async fn album_tracks(&self, album_id: &str) -> Result<Vec<Track>> {
        let path = format!("/api/v1/album/{album_id}");
        let (val, _) = self.eapi_post(&path, json!({})).await?;
        let album_cover = val["album"]["picUrl"]
            .as_str()
            .map(|u| format!("{u}?param=500y500"));
        let album_name = val["album"]["name"].as_str().map(|s| s.to_string());
        let mut out = Vec::new();
        if let Some(arr) = val["songs"].as_array() {
            for item in arr {
                if let Some(mut t) = parse_netease_track(item) {
                    if t.artwork_url.is_none() {
                        t.artwork_url = album_cover.clone();
                    }
                    if t.album.is_none() {
                        t.album = album_name.clone();
                    }
                    out.push(t);
                }
            }
        }
        Ok(out)
    }

    pub async fn playlist_tracks(&self, playlist_id: &str) -> Result<Vec<Track>> {
        let (val, _) = self
            .eapi_post(
                "/api/v6/playlist/detail",
                json!({ "id": playlist_id, "n": 200, "s": 0 }),
            )
            .await?;

        let track_ids: Vec<u64> = val["playlist"]["trackIds"]
            .as_array()
            .map(|arr| {
                arr.iter()
                    .take(200)
                    .filter_map(|x| x["id"].as_u64())
                    .collect()
            })
            .unwrap_or_default();

        if track_ids.is_empty() {
            let mut out = Vec::new();
            if let Some(arr) = val["playlist"]["tracks"].as_array() {
                for item in arr {
                    if let Some(t) = parse_netease_track(item) {
                        out.push(t);
                    }
                }
            }
            return Ok(out);
        }

        let c_param: Vec<Value> = track_ids.iter().map(|id| json!({ "id": id })).collect();
        let (detail_val, _) = self
            .eapi_post(
                "/api/v3/song/detail",
                json!({ "c": serde_json::to_string(&c_param).unwrap_or_default() }),
            )
            .await?;

        let mut out = Vec::new();
        if let Some(arr) = detail_val["songs"].as_array() {
            for item in arr {
                if let Some(t) = parse_netease_track(item) {
                    out.push(t);
                }
            }
        }
        Ok(out)
    }

    pub async fn resolve_song_url(&self, song_id: &str, quality: &str) -> Result<(String, String)> {
        let id_num: u64 = song_id.parse().map_err(|_| anyhow!("无效网易云歌曲 ID"))?;
        let level = match quality {
            "hires" => "hires",
            "lossless" | "sq" => "lossless",
            "standard" => "standard",
            _ => "exhigh",
        };
        let (val, _) = self
            .eapi_post(
                "/api/song/enhance/player/url/v1",
                json!({
                    "ids": format!("[{id_num}]"),
                    "level": level,
                    "encodeType": "flac",
                }),
            )
            .await?;

        if let Some(item) = val["data"].as_array().and_then(|a| a.first()) {
            if let Some(url) = item["url"].as_str().filter(|u| !u.is_empty()) {
                let ext = item["type"]
                    .as_str()
                    .unwrap_or("mp3")
                    .to_ascii_lowercase();
                let https_url = url.replacen("http://", "https://", 1);
                return Ok((https_url, ext));
            }
        }

        // Fallback to standard bitrate endpoint
        let (val2, _) = self
            .eapi_post(
                "/api/song/enhance/player/url",
                json!({
                    "ids": format!("[{id_num}]"),
                    "br": 320000,
                }),
            )
            .await?;
        if let Some(item) = val2["data"].as_array().and_then(|a| a.first()) {
            if let Some(url) = item["url"].as_str().filter(|u| !u.is_empty()) {
                let ext = item["type"].as_str().unwrap_or("mp3").to_ascii_lowercase();
                return Ok((url.replacen("http://", "https://", 1), ext));
            }
        }

        Err(anyhow!("未能获取网易云音频播放地址（可能是 VIP 曲目或受版权限制，请尝试登录账号）"))
    }

    pub async fn fetch_lyrics(
        &self,
        song_id: &str,
        title: Option<&str>,
        artist: Option<&str>,
    ) -> Result<Vec<LyricLine>> {
        let id_num: u64 = song_id.parse().map_err(|_| anyhow!("无效网易云歌曲 ID"))?;
        let (val, _) = self
            .eapi_post(
                "/api/song/lyric/v1",
                json!({
                    "id": id_num,
                    "cp": false,
                    "tv": 0,
                    "lv": 0,
                    "rv": 0,
                    "kv": 0,
                    "yv": 0,
                    "ytv": 0,
                    "yrv": 0,
                }),
            )
            .await?;

        let lrc = val["lrc"]["lyric"].as_str().unwrap_or("");
        let tlyric = val["tlyric"]["lyric"].as_str();
        let yrc = val["yrc"]["lyric"].as_str();
        Ok(parse_lyrics_full(lrc, tlyric, yrc, title, artist))
    }
}

fn parse_netease_track(item: &Value) -> Option<Track> {
    let id = item["id"].as_u64()?;
    let title = item["name"].as_str()?.trim().to_string();
    let artists: Vec<&str> = item["ar"]
        .as_array()
        .or_else(|| item["artists"].as_array())
        .map(|arr| {
            arr.iter()
                .filter_map(|a| a["name"].as_str())
                .collect()
        })
        .unwrap_or_default();
    let artist = if artists.is_empty() {
        "Unknown".to_string()
    } else {
        artists.join(" / ")
    };

    let album_obj = if item["al"].is_object() {
        &item["al"]
    } else {
        &item["album"]
    };
    let album = album_obj["name"]
        .as_str()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());
    let album_id = album_obj["id"].as_u64().map(|v| v.to_string());
    let artwork_url = album_obj["picUrl"]
        .as_str()
        .filter(|u| !u.is_empty())
        .map(|u| format!("{u}?param=500y500"));

    let duration_ms = item["dt"]
        .as_u64()
        .or_else(|| item["duration"].as_u64())
        .unwrap_or(0);

    let quality_tier = if item["hr"].is_object() {
        "hires"
    } else if item["sq"].is_object() {
        "sq"
    } else {
        "hq"
    }
    .to_string();

    Some(Track {
        id: format!("netease:{id}"),
        source: TrackSource::Netease,
        title,
        artist,
        album,
        track_no: item["no"].as_u64().map(|v| v as u32),
        disc_no: item["cd"].as_str().and_then(|s| s.parse().ok()),
        year: None,
        duration_ms,
        bitrate: Some(320_000),
        sample_rate: Some(44_100),
        bits_per_sample: None,
        codec: Some("NetEase".to_string()),
        quality_tier,
        cover_path: None,
        artwork_url,
        online_id: Some(id.to_string()),
        album_id,
    })
}

fn parse_netease_album(item: &Value) -> Option<OnlineAlbumItem> {
    let id = item["id"].as_u64()?.to_string();
    let name = item["name"].as_str()?.trim().to_string();
    let artist = item["artist"]["name"]
        .as_str()
        .or_else(|| {
            item["artists"]
                .as_array()
                .and_then(|a| a.first())
                .and_then(|x| x["name"].as_str())
        })
        .unwrap_or("Unknown")
        .to_string();
    let cover_url = item["picUrl"]
        .as_str()
        .filter(|u| !u.is_empty())
        .map(|u| format!("{u}?param=400y400"));
    let year = item["publishTime"].as_i64().and_then(|ms| {
        if ms > 0 {
            // Approx year from unix ms
            Some(1970 + (ms / (365 * 24 * 3600 * 1000)) as i32)
        } else {
            None
        }
    });
    Some(OnlineAlbumItem {
        source: TrackSource::Netease,
        id,
        name,
        artist,
        cover_url,
        year,
        track_count: item["size"].as_u64().map(|v| v as u32),
    })
}

fn parse_netease_playlist(item: &Value) -> Option<OnlinePlaylistItem> {
    let id = item["id"].as_u64()?.to_string();
    let name = item["name"].as_str()?.trim().to_string();
    let creator = item["creator"]["nickname"]
        .as_str()
        .unwrap_or("网易云歌单")
        .to_string();
    let cover_url = item["coverImgUrl"]
        .as_str()
        .or_else(|| item["picUrl"].as_str())
        .filter(|u| !u.is_empty())
        .map(|u| format!("{u}?param=400y400"));
    Some(OnlinePlaylistItem {
        source: TrackSource::Netease,
        id,
        name,
        creator,
        cover_url,
        play_count: item["playCount"].as_u64(),
        track_count: item["trackCount"].as_u64().map(|v| v as u32),
    })
}
