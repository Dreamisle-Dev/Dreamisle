use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};

use lofty::file::{AudioFile, TaggedFileExt};
use lofty::probe::Probe;
use lofty::tag::Accessor;
use pinyin::ToPinyin;
use walkdir::WalkDir;

use crate::models::{AlbumGroup, FolderNode, LetterIndexItem, SortMode, Track, TrackSource};

pub const AUDIO_EXTENSIONS: &[&str] = &[
    "mp3", "flac", "wav", "wave", "ogg", "oga", "opus", "m4a", "m4b", "aac", "weba", "mka", "aiff",
    "aif", "ape", "wv",
];

pub const UNKNOWN_ALBUM_KEY: &str = "__unknown__";

pub fn is_audio_file(path: &Path) -> bool {
    path.extension()
        .and_then(|e| e.to_str())
        .map(|e| AUDIO_EXTENSIONS.contains(&e.to_ascii_lowercase().as_str()))
        .unwrap_or(false)
}

pub fn normalize_path_key(path: &str) -> String {
    if cfg!(windows) {
        path.replace('/', "\\").to_lowercase()
    } else {
        path.to_string()
    }
}

pub fn classify_tier(
    path: &str,
    codec: Option<&str>,
    sample_rate: Option<u32>,
    bits_per_sample: Option<u32>,
    bitrate: Option<u32>,
) -> String {
    let ext = Path::new(path)
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();
    let lossless_ext = matches!(
        ext.as_str(),
        "flac" | "wav" | "wave" | "ape" | "wv" | "aiff" | "aif" | "dsf" | "dff" | "alac"
    );
    let codec_low = codec.unwrap_or("").to_ascii_lowercase();
    let lossless_codec = codec_low.contains("flac")
        || codec_low.contains("alac")
        || codec_low.contains("pcm")
        || codec_low.contains("ape")
        || codec_low.contains("wavpack")
        || codec_low.contains("aiff")
        || codec_low.contains("wav");

    if lossless_ext || lossless_codec {
        if sample_rate.unwrap_or(0) > 44100 || bits_per_sample.unwrap_or(0) > 16 {
            return "hires".to_string();
        }
        return "sq".to_string();
    }
    if bitrate.unwrap_or(0) >= 192_000 {
        return "hq".to_string();
    }
    "other".to_string()
}

pub fn parse_audio_file(path: &Path) -> Track {
    let path_str = path.to_string_lossy().to_string();
    let fallback_title = path
        .file_stem()
        .and_then(|s| s.to_str())
        .unwrap_or("Unknown")
        .to_string();

    let Ok(tagged_file) = Probe::open(path).and_then(|p| p.read()) else {
        let tier = classify_tier(&path_str, None, None, None, None);
        return Track {
            id: path_str,
            source: TrackSource::Local,
            title: fallback_title,
            artist: "Unknown".to_string(),
            album: None,
            track_no: None,
            disc_no: None,
            year: None,
            duration_ms: 0,
            bitrate: None,
            sample_rate: None,
            bits_per_sample: None,
            codec: None,
            quality_tier: tier,
            cover_path: None,
            artwork_url: None,
            online_id: None,
            album_id: None,
        };
    };

    let props = tagged_file.properties();
    let tag = tagged_file
        .primary_tag()
        .or_else(|| tagged_file.first_tag());

    let title = tag
        .and_then(|t| t.title())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or(fallback_title);

    let artist = tag
        .and_then(|t| t.artist())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "Unknown".to_string());

    let album = tag
        .and_then(|t| t.album())
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty());

    let track_no = tag.and_then(|t| t.track());
    let disc_no = tag.and_then(|t| t.disk());
    let year = tag.and_then(|t| t.year()).map(|y| y as i32);

    let duration_ms = props.duration().as_millis() as u64;
    let bitrate = props.audio_bitrate().map(|kbps| kbps * 1000);
    let sample_rate = props.sample_rate();
    let bits_per_sample = props.bit_depth().map(|b| b as u32);
    let codec = Some(format!("{:?}", tagged_file.file_type()));

    let quality_tier = classify_tier(
        &path_str,
        codec.as_deref(),
        sample_rate,
        bits_per_sample,
        bitrate,
    );

    Track {
        id: path_str,
        source: TrackSource::Local,
        title,
        artist,
        album,
        track_no,
        disc_no,
        year,
        duration_ms,
        bitrate,
        sample_rate,
        bits_per_sample,
        codec,
        quality_tier,
        cover_path: None,
        artwork_url: None,
        online_id: None,
        album_id: None,
    }
}

/// Collect all audio file paths across configured roots (deduplicated).
pub fn collect_disk_paths(folders: &[String]) -> Vec<PathBuf> {
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for folder in folders {
        let root = Path::new(folder);
        if !root.exists() {
            continue;
        }
        for entry in WalkDir::new(root)
            .follow_links(false)
            .into_iter()
            .filter_map(|e| e.ok())
        {
            if !entry.file_type().is_file() {
                continue;
            }
            let p = entry.path();
            if !is_audio_file(p) {
                continue;
            }
            let key = normalize_path_key(&p.to_string_lossy());
            if seen.insert(key) {
                out.push(p.to_path_buf());
            }
        }
    }
    out
}

/// Incremental library sync: keeps existing parsed tracks unchanged, only parses new files.
pub fn sync_library(cached: &[Track], folders: &[String]) -> (Vec<Track>, u32, u32) {
    let disk_paths = collect_disk_paths(folders);
    let mut disk_map: HashMap<String, PathBuf> = HashMap::with_capacity(disk_paths.len());
    for p in &disk_paths {
        disk_map.insert(normalize_path_key(&p.to_string_lossy()), p.clone());
    }

    let mut kept = Vec::with_capacity(disk_paths.len());
    let mut existing_keys = HashSet::with_capacity(cached.len());
    let mut removed_count = 0_u32;

    for track in cached {
        if track.source != TrackSource::Local {
            continue;
        }
        let key = normalize_path_key(&track.id);
        if disk_map.contains_key(&key) {
            existing_keys.insert(key);
            kept.push(track.clone());
        } else {
            removed_count += 1;
        }
    }

    let mut added_count = 0_u32;
    for p in disk_paths {
        let key = normalize_path_key(&p.to_string_lossy());
        if !existing_keys.contains(&key) {
            kept.push(parse_audio_file(&p));
            added_count += 1;
        }
    }

    (kept, added_count, removed_count)
}

/// Extract A-Z or '#' initial letter supporting Chinese pinyin.
pub fn initial_letter_of(text: &str) -> String {
    let trimmed = text.trim();
    let Some(first) = trimmed.chars().next() else {
        return "#".to_string();
    };
    if first.is_ascii_alphabetic() {
        return first.to_ascii_uppercase().to_string();
    }
    if let Some(py) = first.to_pinyin() {
        if let Some(c) = py.plain().chars().next() {
            if c.is_ascii_alphabetic() {
                return c.to_ascii_uppercase().to_string();
            }
        }
    }
    "#".to_string()
}

pub fn sort_key_pinyin(text: &str) -> String {
    let mut out = String::with_capacity(text.len() * 2);
    for ch in text.trim().chars() {
        if ch.is_ascii() {
            out.push(ch.to_ascii_lowercase());
        } else if let Some(py) = ch.to_pinyin() {
            out.push_str(py.plain());
        } else {
            out.push(ch);
        }
    }
    out
}

pub fn compare_by_initial(a: &str, b: &str) -> std::cmp::Ordering {
    let la = initial_letter_of(a);
    let lb = initial_letter_of(b);
    let a_hash = la == "#";
    let b_hash = lb == "#";
    if a_hash != b_hash {
        return if a_hash {
            std::cmp::Ordering::Greater
        } else {
            std::cmp::Ordering::Less
        };
    }
    la.cmp(&lb)
        .then_with(|| sort_key_pinyin(a).cmp(&sort_key_pinyin(b)))
        .then_with(|| a.cmp(b))
}

pub fn build_letter_index(tracks: &[Track], sort_mode: SortMode) -> Vec<LetterIndexItem> {
    if !matches!(sort_mode, SortMode::Title | SortMode::Artist) {
        return Vec::new();
    }
    let mut seen = HashSet::new();
    let mut out = Vec::new();
    for (idx, t) in tracks.iter().enumerate() {
        let field = match sort_mode {
            SortMode::Artist => t.artist.as_str(),
            _ => t.title.as_str(),
        };
        let letter = initial_letter_of(field);
        if seen.insert(letter.clone()) {
            out.push(LetterIndexItem {
                letter,
                index: idx as u32,
            });
        }
    }
    out
}

pub fn album_key_of(track: &Track) -> String {
    match track.album.as_deref().map(str::trim) {
        Some(s) if !s.is_empty() => s.to_lowercase(),
        _ => UNKNOWN_ALBUM_KEY.to_string(),
    }
}

pub fn compare_album_tracks(a: &Track, b: &Track) -> std::cmp::Ordering {
    let disc_a = a.disc_no.filter(|&d| d > 0).unwrap_or(1);
    let disc_b = b.disc_no.filter(|&d| d > 0).unwrap_or(1);
    disc_a
        .cmp(&disc_b)
        .then_with(|| match (a.track_no.filter(|&n| n > 0), b.track_no.filter(|&n| n > 0)) {
            (Some(ta), Some(tb)) => ta.cmp(&tb),
            (Some(_), None) => std::cmp::Ordering::Less,
            (None, Some(_)) => std::cmp::Ordering::Greater,
            (None, None) => std::cmp::Ordering::Equal,
        })
        .then_with(|| a.title.to_lowercase().cmp(&b.title.to_lowercase()))
}

fn resolve_album_artist(tracks: &[Track]) -> (String, bool) {
    let mut exact = HashSet::new();
    let mut known = Vec::new();
    for t in tracks {
        let a = t.artist.trim();
        if a.is_empty() || a.eq_ignore_ascii_case("unknown") {
            continue;
        }
        exact.insert(a.to_string());
        known.push(a.to_string());
    }
    if exact.is_empty() {
        return (String::new(), false);
    }
    if exact.len() == 1 {
        return (exact.into_iter().next().unwrap_or_default(), false);
    }

    let mut counts: HashMap<String, usize> = HashMap::new();
    for a in &known {
        let primary = a
            .split(|c| c == '/' || c == '、')
            .next()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(a.as_str())
            .to_string();
        *counts.entry(primary).or_insert(0) += 1;
    }

    let mut top = (String::new(), 0_usize);
    for (name, c) in counts {
        if c > top.1 {
            top = (name, c);
        }
    }
    let threshold = ((known.len() as f64) * 0.55).ceil() as usize;
    if top.1 >= threshold {
        (top.0, false)
    } else {
        (String::new(), true)
    }
}

/// Group local library tracks into sorted AlbumGroups (matching `src/shared/albums.js`).
pub fn group_tracks_by_album(tracks: &[Track]) -> Vec<AlbumGroup> {
    let mut buckets: HashMap<String, (String, bool, Vec<Track>)> = HashMap::new();
    for t in tracks {
        let key = album_key_of(t);
        let is_unknown = key == UNKNOWN_ALBUM_KEY;
        let name = if is_unknown {
            String::new()
        } else {
            t.album.as_deref().unwrap_or("").trim().to_string()
        };
        buckets
            .entry(key)
            .or_insert_with(|| (name, is_unknown, Vec::new()))
            .2
            .push(t.clone());
    }

    let mut albums = Vec::with_capacity(buckets.len());
    for (key, (name, is_unknown, mut songs)) in buckets {
        songs.sort_by(compare_album_tracks);
        let (artist, is_various_artists) = resolve_album_artist(&songs);
        let year = songs
            .iter()
            .filter_map(|s| s.year)
            .find(|&y| y > 1900 && y < 2200);
        let cover_path = songs.iter().find_map(|s| s.cover_path.clone());
        let artwork_url = songs.iter().find_map(|s| s.artwork_url.clone());

        albums.push(AlbumGroup {
            key,
            name,
            is_unknown,
            artist,
            is_various_artists,
            year,
            cover_path,
            artwork_url,
            source: TrackSource::Local,
            online_id: None,
            tracks: songs,
        });
    }

    albums.sort_by(|a, b| {
        if a.is_unknown != b.is_unknown {
            return if a.is_unknown {
                std::cmp::Ordering::Greater
            } else {
                std::cmp::Ordering::Less
            };
        }
        compare_by_initial(&a.name, &b.name)
    });

    albums
}

fn normalize_folder_slash(p: &str) -> String {
    let s = p.replace('\\', "/");
    if s.is_empty() {
        return String::new();
    }
    if s.chars().all(|c| c == '/') {
        return "/".to_string();
    }
    let bytes = s.as_bytes();
    if bytes.len() >= 3 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' && bytes[2] == b'/' {
        let trimmed = s.trim_end_matches('/');
        if trimmed.len() == 2 {
            return format!("{trimmed}/");
        }
        return trimmed.to_string();
    }
    s.trim_end_matches('/').to_string()
}

fn folder_compare_key(norm: &str) -> String {
    if cfg!(windows) {
        norm.to_lowercase()
    } else {
        norm.to_string()
    }
}

fn folder_of_file(file_path: &str) -> String {
    let norm = file_path.replace('\\', "/");
    match norm.rfind('/') {
        Some(0) => "/".to_string(),
        Some(i) => normalize_folder_slash(&norm[..i]),
        None => String::new(),
    }
}

fn folder_name_of(norm: &str) -> String {
    let trimmed = norm.trim_end_matches('/');
    match trimmed.rfind('/') {
        Some(i) => trimmed[i + 1..].to_string(),
        None => trimmed.to_string(),
    }
}

fn is_same_or_subfolder(dir: &str, candidate: &str) -> bool {
    let d = folder_compare_key(dir);
    let c = folder_compare_key(candidate);
    if c == "/" {
        return d.starts_with('/');
    }
    if c.ends_with(":/") {
        return d.starts_with(&c);
    }
    d == c || d.starts_with(&format!("{c}/"))
}

struct BuildNode {
    path: String,
    name: String,
    direct_count: u32,
    children: BTreeMap<String, BuildNode>,
}

impl BuildNode {
    fn finalize(self) -> FolderNode {
        let mut children: Vec<FolderNode> = self
            .children
            .into_values()
            .map(BuildNode::finalize)
            .collect();
        children.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
        let child_total: u32 = children.iter().map(|c| c.total_count).sum();
        FolderNode {
            path: self.path,
            name: self.name,
            direct_count: self.direct_count,
            total_count: self.direct_count + child_total,
            children,
        }
    }
}

/// Build folder tree rooted at configured music folders (matching `src/shared/folder.js`).
pub fn build_folder_tree(tracks: &[Track], roots: &[String]) -> Vec<FolderNode> {
    let mut norm_roots: Vec<String> = Vec::new();
    let mut seen_roots = HashSet::new();
    for r in roots {
        let nr = normalize_folder_slash(r);
        if nr.is_empty() {
            continue;
        }
        if seen_roots.insert(folder_compare_key(&nr)) {
            norm_roots.push(nr);
        }
    }

    if norm_roots.is_empty() {
        let mut by_dir: HashMap<String, (String, u32)> = HashMap::new();
        for t in tracks {
            if t.source != TrackSource::Local {
                continue;
            }
            let dir = folder_of_file(&t.id);
            if dir.is_empty() {
                continue;
            }
            let k = folder_compare_key(&dir);
            by_dir.entry(k).or_insert_with(|| (dir, 0)).1 += 1;
        }
        let mut nodes: Vec<FolderNode> = by_dir
            .into_values()
            .map(|(path, count)| FolderNode {
                name: folder_name_of(&path),
                path,
                direct_count: count,
                total_count: count,
                children: Vec::new(),
            })
            .collect();
        nodes.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
        return nodes;
    }

    let mut root_nodes: HashMap<String, BuildNode> = HashMap::new();
    for r in &norm_roots {
        root_nodes.insert(
            folder_compare_key(r),
            BuildNode {
                path: r.clone(),
                name: folder_name_of(r),
                direct_count: 0,
                children: BTreeMap::new(),
            },
        );
    }

    for t in tracks {
        if t.source != TrackSource::Local {
            continue;
        }
        let dir = folder_of_file(&t.id);
        if dir.is_empty() {
            continue;
        }

        // Longest matching root
        let best_root = norm_roots
            .iter()
            .filter(|r| is_same_or_subfolder(&dir, r))
            .max_by_key(|r| r.len());
        let Some(root) = best_root else {
            continue;
        };

        let Some(mut cur) = root_nodes.get_mut(&folder_compare_key(root)) else {
            continue;
        };

        if folder_compare_key(&dir) != folder_compare_key(root) {
            let rel = dir[root.len()..].trim_start_matches('/');
            let mut cur_path = root.clone();
            for seg in rel.split('/').filter(|s| !s.is_empty()) {
                if cur_path.ends_with('/') {
                    cur_path.push_str(seg);
                } else {
                    cur_path.push('/');
                    cur_path.push_str(seg);
                }
                let child_key = folder_compare_key(&cur_path);
                cur = cur.children.entry(child_key).or_insert_with(|| BuildNode {
                    path: cur_path.clone(),
                    name: seg.to_string(),
                    direct_count: 0,
                    children: BTreeMap::new(),
                });
            }
        }
        cur.direct_count += 1;
    }

    let mut out: Vec<FolderNode> = root_nodes
        .into_values()
        .map(BuildNode::finalize)
        .filter(|n| n.total_count > 0)
        .collect();
    out.sort_by(|a, b| a.name.to_lowercase().cmp(&b.name.to_lowercase()));
    out
}

pub fn folder_subtree_tracks(tracks: &[Track], folder_path: &str) -> Vec<Track> {
    let target = normalize_folder_slash(folder_path);
    if target.is_empty() {
        return Vec::new();
    }
    tracks
        .iter()
        .filter(|t| {
            t.source == TrackSource::Local && {
                let dir = folder_of_file(&t.id);
                !dir.is_empty() && is_same_or_subfolder(&dir, &target)
            }
        })
        .cloned()
        .collect()
}
