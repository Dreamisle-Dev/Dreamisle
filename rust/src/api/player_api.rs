use std::path::PathBuf;

use anyhow::{anyhow, Result};

use crate::audio::eq::eq_presets;
use crate::frb_generated::StreamSink;
use crate::models::{
    ActiveQueueInfo, AlbumGroup, AppSettings, EqPresetInfo, EqState, FolderNode, LetterIndexItem,
    LibrarySyncResult, OnlineExploreResult, OnlinePlaylistItem, OnlineSearchResult, PlayMode,
    PlaybackClockEvent, PlaybackSnapshot, PlayerEvent, Playlist, QrLoginInit, QrLoginPollResult,
    SortMode, SpectrumFrame, StatsSnapshot, Track, TrackSource,
};
use crate::native_bridge::{ensure_global_player, get_global_player};
use crate::state::actor::{ActorCmd, PlayerHandle};

fn handle() -> Result<&'static PlayerHandle> {
    get_global_player().ok_or_else(|| anyhow!("播放器尚未初始化，请先调用 init_player"))
}

/// Idempotently attach to (or initialize) the process-wide Rust PlayerActor singleton.
/// Safe to call repeatedly across Flutter engine attach/detach cycles without interrupting playback.
pub async fn init_player(data_dir: Option<String>) -> Result<PlaybackSnapshot> {
    let dir = data_dir
        .filter(|s| !s.trim().is_empty())
        .map(PathBuf::from);
    let h = ensure_global_player(dir);
    h.call(ActorCmd::GetSnapshot).await
}

/// Event-driven authoritative state snapshot stream powered by a lossless `watch` channel.
/// Structurally impossible to lag-drop the latest state or miss updates between initial read & subscribe.
pub async fn subscribe_state(sink: StreamSink<PlaybackSnapshot>) -> Result<()> {
    let h = handle()?;
    let mut rx = h.subscribe_state();
    // Emit authoritative current snapshot atomically (watch guarantees no race window!)
    let initial = {
        let borrowed = rx.borrow_and_update();
        if borrowed.state_seq > 0 {
            Some(borrowed.clone())
        } else {
            None
        }
    };
    let initial = match initial {
        Some(s) => s,
        None => h.call(ActorCmd::GetSnapshot).await?,
    };
    if sink.add(initial).is_err() {
        return Ok(());
    }
    while rx.changed().await.is_ok() {
        let snap = rx.borrow_and_update().clone();
        if sink.add(snap).is_err() {
            break;
        }
    }
    Ok(())
}

/// Low-frequency authoritative clock anchor stream powered by a lossless `watch` channel
/// (~2 Hz while playing + immediate on play/pause/seek/load), including output pipeline latency.
pub async fn subscribe_clock(sink: StreamSink<PlaybackClockEvent>) -> Result<()> {
    let h = handle()?;
    let mut rx = h.subscribe_clock();
    let initial = {
        let borrowed = rx.borrow_and_update();
        if borrowed.seq > 0 {
            Some(*borrowed)
        } else {
            None
        }
    };
    let initial = match initial {
        Some(ev) => ev,
        None => h.call(ActorCmd::GetClock).await?,
    };
    if sink.add(initial).is_err() {
        return Ok(());
    }
    while rx.changed().await.is_ok() {
        let ev = *rx.borrow_and_update();
        if sink.add(ev).is_err() {
            break;
        }
    }
    Ok(())
}

/// Dedicated high-frequency (~30 Hz) lightweight 48-bar FFT spectrum stream.
pub async fn subscribe_spectrum(sink: StreamSink<SpectrumFrame>) -> Result<()> {
    let h = handle()?;
    let mut rx = h.subscribe_spectrum();
    loop {
        match rx.recv().await {
            Ok(frame) => {
                if sink.add(frame).is_err() {
                    break;
                }
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
        }
    }
    Ok(())
}

/// Discrete domain events stream (library/queue/playlist/stats/settings/error notifications).
pub async fn subscribe_events(sink: StreamSink<PlayerEvent>) -> Result<()> {
    let h = handle()?;
    let mut rx = h.subscribe_events();
    loop {
        match rx.recv().await {
            Ok(ev) => {
                if sink.add(ev).is_err() {
                    break;
                }
            }
            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => continue,
            Err(tokio::sync::broadcast::error::RecvError::Closed) => break,
        }
    }
    Ok(())
}

// ── Queries ──────────────────────────────────────────────────────────────────

pub async fn get_snapshot() -> Result<PlaybackSnapshot> {
    handle()?.call(ActorCmd::GetSnapshot).await
}

pub async fn get_clock() -> Result<PlaybackClockEvent> {
    handle()?.call(ActorCmd::GetClock).await
}

pub async fn get_queue() -> Result<Vec<Track>> {
    handle()?.call(ActorCmd::GetQueue).await
}

pub async fn get_queue_letter_index() -> Result<Vec<LetterIndexItem>> {
    handle()?.call(ActorCmd::GetQueueLetterIndex).await
}

pub async fn get_library_tracks() -> Result<Vec<Track>> {
    handle()?.call(ActorCmd::GetLibraryTracks).await
}

pub async fn get_albums() -> Result<Vec<AlbumGroup>> {
    handle()?.call(ActorCmd::GetAlbums).await
}

pub async fn get_folder_tree() -> Result<Vec<FolderNode>> {
    handle()?.call(ActorCmd::GetFolderTree).await
}

pub async fn get_playlists() -> Result<Vec<Playlist>> {
    handle()?.call(ActorCmd::GetPlaylists).await
}

pub async fn get_stats() -> Result<StatsSnapshot> {
    handle()?.call(ActorCmd::GetStats).await
}

pub async fn get_settings() -> Result<AppSettings> {
    handle()?.call(ActorCmd::GetSettings).await
}

#[flutter_rust_bridge::frb(sync)]
pub fn get_eq_presets() -> Vec<EqPresetInfo> {
    eq_presets()
}

// ── Playback Controls ────────────────────────────────────────────────────────

pub async fn toggle_play() -> Result<()> {
    handle()?.call(ActorCmd::TogglePlay).await
}

pub async fn play_audio() -> Result<()> {
    handle()?.call(ActorCmd::Play).await
}

pub async fn pause_audio() -> Result<()> {
    handle()?.call(ActorCmd::Pause).await
}

pub async fn next_track() -> Result<()> {
    handle()?.call(ActorCmd::Next).await
}

pub async fn previous_track() -> Result<()> {
    handle()?.call(ActorCmd::Previous).await
}

pub async fn seek_to(position_ms: u64) -> Result<()> {
    handle()?.call(|reply| ActorCmd::Seek(position_ms, reply)).await
}

pub async fn set_volume(volume: f32) -> Result<()> {
    handle()?.call(|reply| ActorCmd::SetVolume(volume, reply)).await
}

pub async fn toggle_mute() -> Result<()> {
    handle()?.call(ActorCmd::ToggleMute).await
}

pub async fn cycle_play_mode() -> Result<PlayMode> {
    handle()?.call(ActorCmd::CyclePlayMode).await
}

pub async fn set_play_mode(mode: PlayMode) -> Result<()> {
    handle()?.call(|reply| ActorCmd::SetPlayMode(mode, reply)).await
}

pub async fn play_queue_index(index: u32) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::PlayIndex(index as usize, reply))
        .await
}

// ── Queue Management ─────────────────────────────────────────────────────────

pub async fn set_queue_and_play(
    tracks: Vec<Track>,
    start_index: u32,
    active_queue: ActiveQueueInfo,
    sort_mode: Option<SortMode>,
) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::SetQueueAndPlay {
            tracks,
            start_index: start_index as usize,
            active_queue,
            sort_mode,
            reply,
        })
        .await
}

pub async fn play_single_track(track: Track) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::PlaySingleTrack(track, reply))
        .await
}

pub async fn play_next_in_queue(track: Track) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::PlayNextInQueue(track, reply))
        .await
}

pub async fn add_to_queue(track: Track) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::AddToQueue(track, reply))
        .await
}

pub async fn remove_from_queue(index: u32) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::RemoveFromQueue(index as usize, reply))
        .await
}

pub async fn reorder_queue(old_index: u32, new_index: u32) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::ReorderQueue(old_index as usize, new_index as usize, reply))
        .await
}

pub async fn clear_queue() -> Result<()> {
    handle()?.call(ActorCmd::ClearQueue).await
}

pub async fn set_queue_sort_mode(mode: SortMode) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::SetQueueSortMode(mode, reply))
        .await
}

pub async fn play_folder_subtree(folder_path: String, folder_name: String) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::PlayFolderSubtree(folder_path, folder_name, reply))
        .await
}

// ── Local Library ────────────────────────────────────────────────────────────

pub async fn add_music_folder(folder_path: String) -> Result<LibrarySyncResult> {
    handle()?
        .call(|reply| ActorCmd::AddMusicFolder(folder_path, reply))
        .await?
}

pub async fn remove_music_folder(folder_path: String) -> Result<LibrarySyncResult> {
    handle()?
        .call(|reply| ActorCmd::RemoveMusicFolder(folder_path, reply))
        .await?
}

pub async fn sync_library_folders() -> Result<LibrarySyncResult> {
    handle()?.call(ActorCmd::SyncLibrary).await?
}

pub async fn get_cover_thumb(track: Track, max_size: u32) -> Result<Option<String>> {
    handle()?
        .call(|reply| ActorCmd::GetCoverThumb {
            track,
            max_size,
            reply,
        })
        .await
}

// ── Custom Playlists ─────────────────────────────────────────────────────────

pub async fn create_playlist(name: String) -> Result<Playlist> {
    handle()?
        .call(|reply| ActorCmd::CreatePlaylist(name, reply))
        .await
}

pub async fn rename_playlist(playlist_id: String, name: String) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::RenamePlaylist(playlist_id, name, reply))
        .await?
}

pub async fn delete_playlist(playlist_id: String) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::DeletePlaylist(playlist_id, reply))
        .await?
}

pub async fn add_track_to_playlist(playlist_id: String, track: Track) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::AddTrackToPlaylist(playlist_id, track, reply))
        .await?
}

pub async fn remove_track_from_playlist(playlist_id: String, track_id: String) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::RemoveTrackFromPlaylist(playlist_id, track_id, reply))
        .await?
}

pub async fn play_playlist(playlist_id: String, start_index: Option<u32>) -> Result<()> {
    handle()?
        .call(|reply| ActorCmd::PlayPlaylist(playlist_id, start_index.map(|i| i as usize), reply))
        .await?
}

// ── Equalizer ────────────────────────────────────────────────────────────────

pub async fn set_equalizer(enabled: bool, gains: Vec<f64>) -> Result<EqState> {
    handle()?
        .call(|reply| ActorCmd::SetEq(enabled, gains, reply))
        .await
}

pub async fn apply_equalizer_preset(preset_id: String) -> Result<EqState> {
    handle()?
        .call(|reply| ActorCmd::ApplyEqPreset(preset_id, reply))
        .await
}

pub async fn reset_equalizer() -> Result<EqState> {
    handle()?.call(ActorCmd::ResetEq).await
}

// ── Settings & Online Accounts ───────────────────────────────────────────────

#[allow(clippy::too_many_arguments)]
pub async fn update_settings(
    theme_mode: Option<String>,
    language: Option<String>,
    show_lyrics_translation: Option<bool>,
    performance_mode: Option<bool>,
    auto_hide_bar: Option<bool>,
    hide_vinyl_hole: Option<bool>,
    online_quality: Option<String>,
) -> Result<AppSettings> {
    handle()?
        .call(|reply| ActorCmd::UpdateSettings {
            theme_mode,
            language,
            show_lyrics_translation,
            performance_mode,
            auto_hide_bar,
            hide_vinyl_hole,
            online_quality,
            reply,
        })
        .await
}

pub async fn set_netease_cookie(cookie: String) -> Result<AppSettings> {
    handle()?
        .call(|reply| ActorCmd::SetNeteaseCookie(cookie, reply))
        .await?
}

pub async fn set_qq_cookie(cookie: String) -> Result<AppSettings> {
    handle()?
        .call(|reply| ActorCmd::SetQqCookie(cookie, reply))
        .await?
}

pub async fn netease_qr_init() -> Result<QrLoginInit> {
    handle()?.call(ActorCmd::NeteaseQrInit).await?
}

pub async fn netease_qr_poll(unikey: String) -> Result<QrLoginPollResult> {
    handle()?
        .call(|reply| ActorCmd::NeteaseQrPoll(unikey, reply))
        .await?
}

// ── Online Music (NetEase & QQ Music) ────────────────────────────────────────

pub async fn online_search(
    source: TrackSource,
    query: String,
    kind: String,
    page: u32,
    page_size: u32,
) -> Result<OnlineSearchResult> {
    handle()?
        .call(|reply| ActorCmd::OnlineSearch {
            source,
            query,
            kind,
            page,
            page_size,
            reply,
        })
        .await?
}

pub async fn online_explore(source: TrackSource) -> Result<OnlineExploreResult> {
    handle()?
        .call(|reply| ActorCmd::OnlineExplore { source, reply })
        .await?
}

pub async fn online_user_playlists(source: TrackSource) -> Result<Vec<OnlinePlaylistItem>> {
    handle()?
        .call(|reply| ActorCmd::OnlineUserPlaylists { source, reply })
        .await?
}

pub async fn online_album_tracks(source: TrackSource, album_id: String) -> Result<Vec<Track>> {
    handle()?
        .call(|reply| ActorCmd::OnlineAlbumTracks {
            source,
            album_id,
            reply,
        })
        .await?
}

pub async fn online_playlist_tracks(
    source: TrackSource,
    playlist_id: String,
) -> Result<Vec<Track>> {
    handle()?
        .call(|reply| ActorCmd::OnlinePlaylistTracks {
            source,
            playlist_id,
            reply,
        })
        .await?
}
