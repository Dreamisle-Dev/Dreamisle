package org.dreamisledev.dreamisle

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.BitmapFactory
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import java.io.File

/**
 * Native Android mediaPlayback Foreground Service holding the Rust audio engine lifecycle.
 * Flutter UI can attach and detach at any time without interrupting playback.
 */
class DreamislePlaybackService : Service() {

    companion object {
        private const val CHANNEL_ID = "dreamisle_playback"
        private const val NOTIFICATION_ID = 1001

        const val ACTION_SYNC = "org.dreamisledev.dreamisle.ACTION_SYNC"
        const val ACTION_PLAY_PAUSE = "org.dreamisledev.dreamisle.ACTION_PLAY_PAUSE"
        const val ACTION_NEXT = "org.dreamisledev.dreamisle.ACTION_NEXT"
        const val ACTION_PREV = "org.dreamisledev.dreamisle.ACTION_PREV"

        const val EXTRA_TITLE = "title"
        const val EXTRA_ARTIST = "artist"
        const val EXTRA_ALBUM = "album"
        const val EXTRA_DURATION_MS = "duration_ms"
        const val EXTRA_POSITION_MS = "position_ms"
        const val EXTRA_IS_PLAYING = "is_playing"
        const val EXTRA_COVER_PATH = "cover_path"

        fun syncNowPlaying(
            context: Context,
            title: String,
            artist: String,
            album: String?,
            durationMs: Long,
            positionMs: Long,
            isPlaying: Boolean,
            coverPath: String?,
        ) {
            val intent = Intent(context, DreamislePlaybackService::class.java).apply {
                action = ACTION_SYNC
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_ARTIST, artist)
                putExtra(EXTRA_ALBUM, album ?: "")
                putExtra(EXTRA_DURATION_MS, durationMs)
                putExtra(EXTRA_POSITION_MS, positionMs)
                putExtra(EXTRA_IS_PLAYING, isPlaying)
                putExtra(EXTRA_COVER_PATH, coverPath ?: "")
            }
            try {
                if (isPlaying && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: Throwable) {
            }
        }
    }

    private var mediaSession: MediaSession? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var lastTitle: String = "Dreamisle"
    private var lastArtist: String = ""
    private var lastAlbum: String = ""
    private var lastDurationMs: Long = 0L
    private var lastPositionMs: Long = 0L
    private var lastIsPlaying: Boolean = false
    private var lastCoverPath: String = ""

    override fun onCreate() {
        super.onCreate()
        RustEngineBridge.initWithContext(applicationContext)
        createNotificationChannel()
        initMediaSession()
        val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
        wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "Dreamisle::AudioWakeLock")
    }

    private fun initMediaSession() {
        mediaSession = MediaSession(this, "DreamisleSession").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() {
                    if (RustEngineBridge.ensureLoaded()) RustEngineBridge.nativePlay()
                }

                override fun onPause() {
                    if (RustEngineBridge.ensureLoaded()) RustEngineBridge.nativePause()
                }

                override fun onSkipToNext() {
                    if (RustEngineBridge.ensureLoaded()) RustEngineBridge.nativeNext()
                }

                override fun onSkipToPrevious() {
                    if (RustEngineBridge.ensureLoaded()) RustEngineBridge.nativePrevious()
                }

                override fun onSeekTo(pos: Long) {
                    if (RustEngineBridge.ensureLoaded()) RustEngineBridge.nativeSeekMs(pos)
                }
            })
            isActive = true
        }
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_PLAY_PAUSE -> {
                if (RustEngineBridge.ensureLoaded()) RustEngineBridge.nativeTogglePlay()
            }
            ACTION_NEXT -> {
                if (RustEngineBridge.ensureLoaded()) RustEngineBridge.nativeNext()
            }
            ACTION_PREV -> {
                if (RustEngineBridge.ensureLoaded()) RustEngineBridge.nativePrevious()
            }
            ACTION_SYNC -> {
                lastTitle = intent.getStringExtra(EXTRA_TITLE) ?: "Dreamisle"
                lastArtist = intent.getStringExtra(EXTRA_ARTIST) ?: ""
                lastAlbum = intent.getStringExtra(EXTRA_ALBUM) ?: ""
                lastDurationMs = intent.getLongExtra(EXTRA_DURATION_MS, 0L)
                lastPositionMs = intent.getLongExtra(EXTRA_POSITION_MS, 0L)
                lastIsPlaying = intent.getBooleanExtra(EXTRA_IS_PLAYING, false)
                lastCoverPath = intent.getStringExtra(EXTRA_COVER_PATH) ?: ""
                updateSessionAndNotification()
            }
        }
        return START_STICKY
    }

    private fun updateSessionAndNotification() {
        val session = mediaSession ?: return
        val actions = PlaybackState.ACTION_PLAY or
            PlaybackState.ACTION_PAUSE or
            PlaybackState.ACTION_PLAY_PAUSE or
            PlaybackState.ACTION_SKIP_TO_NEXT or
            PlaybackState.ACTION_SKIP_TO_PREVIOUS or
            PlaybackState.ACTION_SEEK_TO

        val state = PlaybackState.Builder()
            .setActions(actions)
            .setState(
                if (lastIsPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED,
                lastPositionMs,
                if (lastIsPlaying) 1.0f else 0.0f
            )
            .build()
        session.setPlaybackState(state)

        val metaBuilder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, lastTitle)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, lastArtist)
            .putString(MediaMetadata.METADATA_KEY_ALBUM, lastAlbum)
            .putLong(MediaMetadata.METADATA_KEY_DURATION, lastDurationMs)

        val artwork = if (lastCoverPath.isNotEmpty() && File(lastCoverPath).exists()) {
            BitmapFactory.decodeFile(lastCoverPath)
        } else {
            null
        }
        if (artwork != null) {
            metaBuilder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, artwork)
        }
        session.setMetadata(metaBuilder.build())

        val notification = buildNotification(session, artwork)
        if (lastIsPlaying) {
            if (wakeLock?.isHeld == false) {
                wakeLock?.acquire(4 * 60 * 60 * 1000L)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } else {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_DETACH)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(false)
            }
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.notify(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(
        session: MediaSession,
        artwork: android.graphics.Bitmap?,
    ): Notification {
        val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
        val contentPending = PendingIntent.getActivity(
            this,
            0,
            launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val prevPending = serviceActionPending(ACTION_PREV, 1)
        val playPausePending = serviceActionPending(ACTION_PLAY_PAUSE, 2)
        val nextPending = serviceActionPending(ACTION_NEXT, 3)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setContentTitle(lastTitle)
            .setContentText(lastArtist)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(contentPending)
            .setOngoing(lastIsPlaying)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_previous,
                    "Previous",
                    prevPending
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    if (lastIsPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play,
                    if (lastIsPlaying) "Pause" else "Play",
                    playPausePending
                ).build()
            )
            .addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_media_next,
                    "Next",
                    nextPending
                ).build()
            )
            .setStyle(
                Notification.MediaStyle()
                    .setMediaSession(session.sessionToken)
                    .setShowActionsInCompactView(0, 1, 2)
            )

        if (artwork != null) {
            builder.setLargeIcon(artwork)
        }
        return builder.build()
    }

    private fun serviceActionPending(action: String, code: Int): PendingIntent {
        val intent = Intent(this, DreamislePlaybackService::class.java).apply {
            this.action = action
        }
        return PendingIntent.getService(
            this,
            code,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Dreamisle Playback",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                setShowBadge(false)
            }
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.createNotificationChannel(channel)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        if (wakeLock?.isHeld == true) wakeLock?.release()
        mediaSession?.isActive = false
        mediaSession?.release()
        super.onDestroy()
    }
}
