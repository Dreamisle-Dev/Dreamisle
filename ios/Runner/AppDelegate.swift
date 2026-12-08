import AVFoundation
import Flutter
import MediaPlayer
import UIKit

/// Native iOS background audio session + MPRemoteCommandCenter + MPNowPlayingInfoCenter host.
/// Owns AVAudioSession lifecycle and routes lock-screen / Control Center / headphone controls
/// directly to the Rust audio engine singleton, independent of Flutter view attach/detach state.
final class DreamisleAudioHost {
  static let shared = DreamisleAudioHost()

  private var configured = false

  private init() {}

  func configure() {
    guard !configured else { return }
    configured = true

    if let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
      try? FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
      appSupport.path.withCString { ptr in
        dreamisle_engine_ensure_started(ptr)
      }
    }

    configureAudioSession()
    configureRemoteCommands()
    observeAudioInterruptions()
  }

  private func configureAudioSession() {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playback, mode: .default, options: [])
      try session.setActive(true)
    } catch {
      NSLog("DreamisleAudioHost: AVAudioSession error: \(error)")
    }
  }

  private func configureRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()

    center.playCommand.isEnabled = true
    center.playCommand.addTarget { _ in
      dreamisle_engine_play()
      return .success
    }

    center.pauseCommand.isEnabled = true
    center.pauseCommand.addTarget { _ in
      dreamisle_engine_pause()
      return .success
    }

    center.togglePlayPauseCommand.isEnabled = true
    center.togglePlayPauseCommand.addTarget { _ in
      dreamisle_engine_toggle_play()
      return .success
    }

    center.nextTrackCommand.isEnabled = true
    center.nextTrackCommand.addTarget { _ in
      dreamisle_engine_next()
      return .success
    }

    center.previousTrackCommand.isEnabled = true
    center.previousTrackCommand.addTarget { _ in
      dreamisle_engine_previous()
      return .success
    }

    center.changePlaybackPositionCommand.isEnabled = true
    center.changePlaybackPositionCommand.addTarget { event in
      guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      let ms = UInt64(max(0, posEvent.positionTime * 1000.0))
      dreamisle_engine_seek_ms(ms)
      return .success
    }
  }

  private func observeAudioInterruptions() {
    let nc = NotificationCenter.default
    nc.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { notification in
      guard let info = notification.userInfo,
            let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
            let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
      if type == .began {
        dreamisle_engine_pause()
      } else if type == .ended {
        if let optVal = info[AVAudioSessionInterruptionOptionKey] as? UInt,
           AVAudioSession.InterruptionOptions(rawValue: optVal).contains(.shouldResume) {
          try? AVAudioSession.sharedInstance().setActive(true)
          dreamisle_engine_play()
        }
      }
    }

    nc.addObserver(
      forName: AVAudioSession.routeChangeNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { notification in
      guard let info = notification.userInfo,
            let reasonVal = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
            let reason = AVAudioSession.RouteChangeReason(rawValue: reasonVal) else { return }
      if reason == .oldDeviceUnavailable {
        dreamisle_engine_pause()
      }
    }
  }

  func syncNowPlaying(
    title: String,
    artist: String,
    album: String?,
    durationMs: Int64,
    positionMs: Int64,
    isPlaying: Bool,
    coverPath: String?
  ) {
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: title,
      MPMediaItemPropertyArtist: artist,
      MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000.0,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000.0,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0,
    ]
    if let album = album, !album.isEmpty {
      info[MPMediaItemPropertyAlbumTitle] = album
    }
    if let path = coverPath, !path.isEmpty, let image = UIImage(contentsOfFile: path) {
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
  }
}

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private static let nativeHostChannel = "org.dreamisledev.dreamisle/native_host"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    DreamisleAudioHost.shared.configure()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    DreamisleAudioHost.shared.configure()

    let channel = FlutterMethodChannel(
      name: AppDelegate.nativeHostChannel,
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "syncNowPlaying":
        guard let args = call.arguments as? [String: Any] else {
          result(nil)
          return
        }
        DreamisleAudioHost.shared.syncNowPlaying(
          title: (args["title"] as? String) ?? "Dreamisle",
          artist: (args["artist"] as? String) ?? "",
          album: args["album"] as? String,
          durationMs: (args["durationMs"] as? NSNumber)?.int64Value ?? 0,
          positionMs: (args["positionMs"] as? NSNumber)?.int64Value ?? 0,
          isPlaying: (args["isPlaying"] as? Bool) ?? false,
          coverPath: args["coverPath"] as? String
        )
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
