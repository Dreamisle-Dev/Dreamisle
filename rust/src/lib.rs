pub mod api;
pub mod audio;
mod frb_generated;
pub mod library;
pub mod lyrics;
pub mod models;
pub mod native_bridge;
pub mod online;
pub mod state;

#[cfg(test)]
mod tests {
    use crate::audio::eq::{compute_preamp_db, eq_presets, match_preset_id, normalize_gains};
    use crate::lyrics::{credits::is_credit_line, parse_lyrics_full};
    use crate::state::shuffle::ShuffleBag;

    #[test]
    fn eq_presets_and_preamp_work() {
        let presets = eq_presets();
        assert_eq!(presets.len(), 12);
        let rock = normalize_gains(&presets.iter().find(|p| p.id == "rock").unwrap().gains);
        assert_eq!(match_preset_id(&rock), "rock");
        let preamp = compute_preamp_db(&rock);
        assert!(preamp < 0.0 && preamp >= -12.0);
        assert_eq!(compute_preamp_db(&[0.0; 10]), 0.0);
    }

    #[test]
    fn lyrics_parser_handles_words_bilingual_and_credits() {
        let lrc = "\
[00:00.00]作词：张三
[00:01.00]作曲：李四
[00:05.00]<00:05.00>来探我<00:06.20>梳妆的<00:07.50>模样
[00:05.00]Come see how I dress up
[00:10.00]Believer (信徒)";
        let lines = parse_lyrics_full(lrc, None, None, Some("天外来物"), Some("薛之谦"));
        assert!(is_credit_line("作词：张三"));
        assert_eq!(lines.len(), 2);
        assert_eq!(lines[0].text, "来探我梳妆的模样");
        assert_eq!(lines[0].translation.as_deref(), Some("Come see how I dress up"));
        assert_eq!(lines[0].words.len(), 3);
        assert_eq!(lines[1].text, "Believer");
        assert_eq!(lines[1].translation.as_deref(), Some("信徒"));
    }

    #[test]
    fn shuffle_bag_visits_all_without_repeats() {
        let mut bag = ShuffleBag::default();
        let mut seen = std::collections::HashSet::new();
        let mut cur = None;
        for _ in 0..10 {
            let next = bag.next_index(10, cur).unwrap();
            assert!(seen.insert(next));
            cur = Some(next);
        }
        assert_eq!(seen.len(), 10);
    }

    #[test]
    fn actor_watch_state_never_drops_latest_under_burst() {
        use crate::models::{ActiveQueueInfo, ActiveQueueKind, PlayMode, SortMode, Track, TrackSource};
        use crate::state::actor::{ActorCmd, PlayerHandle};
        use std::time::{Duration, SystemTime, UNIX_EPOCH};

        let tmp = std::env::temp_dir().join(format!(
            "dreamisle_test_burst_{}",
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let handle = PlayerHandle::start(tmp.clone());
        let rt = tokio::runtime::Runtime::new().unwrap();

        rt.block_on(async {
            let mut state_rx = handle.subscribe_state();
            let tracks: Vec<Track> = (0..5)
                .map(|i| Track {
                    id: format!("fake_track_{i}.mp3"),
                    source: TrackSource::Local,
                    title: format!("Song {i}"),
                    artist: format!("Artist {i}"),
                    album: Some("Test Album".into()),
                    track_no: Some(i + 1),
                    disc_no: Some(1),
                    year: Some(2024),
                    duration_ms: 180_000,
                    bitrate: None,
                    sample_rate: None,
                    bits_per_sample: None,
                    codec: None,
                    quality_tier: "hq".into(),
                    cover_path: None,
                    artwork_url: None,
                    online_id: None,
                    album_id: None,
                })
                .collect();

            handle
                .call(|reply| ActorCmd::SetQueueAndPlay {
                    tracks: tracks.clone(),
                    start_index: 0,
                    active_queue: ActiveQueueInfo {
                        kind: ActiveQueueKind::Custom,
                        id: Some("burst".into()),
                        title: "Burst".into(),
                    },
                    sort_mode: Some(SortMode::Custom),
                    reply,
                })
                .await
                .unwrap();

            let snap_before_reorder = handle.call(ActorCmd::GetSnapshot).await.unwrap();
            let qv_before = snap_before_reorder.queue_version;
            let seq_before = snap_before_reorder.state_seq;

            // Blast 60 rapid mutations (volumes, EQ, reorder, playmode, pause)
            for step in 0..50 {
                let vol = (step as f32) / 50.0;
                handle.call(|r| ActorCmd::SetVolume(vol, r)).await.unwrap();
            }
            handle.call(|r| ActorCmd::ReorderQueue(0, 3, r)).await.unwrap();
            handle
                .call(|r| ActorCmd::SetPlayMode(PlayMode::Shuffle, r))
                .await
                .unwrap();
            handle.call(|r| ActorCmd::SetVolume(0.42, r)).await.unwrap();
            handle.call(ActorCmd::Pause).await.unwrap();

            // Watch receiver MUST see the exact final authoritative state (zero lag-drop!)
            tokio::time::timeout(Duration::from_secs(2), async {
                loop {
                    let s = state_rx.borrow_and_update().clone();
                    if (s.volume - 0.42).abs() < 0.001
                        && s.play_mode == PlayMode::Shuffle
                        && s.queue_version > qv_before
                        && s.state_seq > seq_before
                    {
                        break;
                    }
                    state_rx.changed().await.unwrap();
                }
            })
            .await
            .expect("watch subscriber must converge to latest state without drops");

            let final_snap = handle.call(ActorCmd::GetSnapshot).await.unwrap();
            assert!((final_snap.volume - 0.42).abs() < 0.001);
            assert_eq!(final_snap.play_mode, PlayMode::Shuffle);
            assert!(final_snap.queue_version > qv_before);
            assert_eq!(final_snap.queue_length, 5);
            // Reordering item 0 to index 3 keeps current_index tracking the moved item!
            assert_eq!(final_snap.current_index, 3);
        });

        let _ = std::fs::remove_dir_all(&tmp);
    }

    #[test]
    fn actor_nonblocking_sync_and_pause_during_loading() {
        use crate::models::{ActiveQueueInfo, ActiveQueueKind, PlaybackStatus, SortMode, Track, TrackSource};
        use crate::state::actor::{ActorCmd, PlayerHandle};
        use std::time::{SystemTime, UNIX_EPOCH};

        let tmp = std::env::temp_dir().join(format!(
            "dreamisle_test_sync_{}",
            SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .unwrap()
                .as_nanos()
        ));
        let music_dir = tmp.join("music");
        let _ = std::fs::create_dir_all(&music_dir);
        let handle = PlayerHandle::start(tmp.clone());
        let rt = tokio::runtime::Runtime::new().unwrap();

        rt.block_on(async {
            // Kick off folder sync and verify concurrent control commands stay responsive
            let sync_fut = handle.call(|r| {
                ActorCmd::AddMusicFolder(music_dir.to_string_lossy().to_string(), r)
            });
            let vol_fut = handle.call(|r| ActorCmd::SetVolume(0.65, r));
            let (sync_res, vol_res) = tokio::join!(sync_fut, vol_fut);
            assert!(sync_res.unwrap().is_ok());
            assert!(vol_res.is_ok());

            // Pause immediately during Loading must not be ignored
            let t = Track {
                id: "nonexistent_track.mp3".into(),
                source: TrackSource::Local,
                title: "Missing".into(),
                artist: "Nobody".into(),
                album: None,
                track_no: None,
                disc_no: None,
                year: None,
                duration_ms: 120_000,
                bitrate: None,
                sample_rate: None,
                bits_per_sample: None,
                codec: None,
                quality_tier: "std".into(),
                cover_path: None,
                artwork_url: None,
                online_id: None,
                album_id: None,
            };
            handle
                .call(|r| ActorCmd::SetQueueAndPlay {
                    tracks: vec![t],
                    start_index: 0,
                    active_queue: ActiveQueueInfo {
                        kind: ActiveQueueKind::Custom,
                        id: None,
                        title: "Test".into(),
                    },
                    sort_mode: Some(SortMode::Custom),
                    reply: r,
                })
                .await
                .unwrap();
            handle.call(ActorCmd::Pause).await.unwrap();
            let snap = handle.call(ActorCmd::GetSnapshot).await.unwrap();
            assert_ne!(snap.status, PlaybackStatus::Playing);
            assert_ne!(snap.status, PlaybackStatus::Loading);
        });

        let _ = std::fs::remove_dir_all(&tmp);
    }
}
