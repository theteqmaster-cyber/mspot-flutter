package com.mphatic.mspot_flutter

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.ServiceInfo
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadata
import android.media.MediaPlayer
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.net.Uri
import android.net.wifi.WifiManager
import android.os.Binder
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import android.util.LruCache
import android.view.KeyEvent
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.Executors

class MSpotAudioService : Service() {

    companion object {
        const val CHANNEL_ID = "mspot_media_playback_v2"
        const val NOTIFICATION_ID = 7701
        const val ACTION_PREV = "com.mphatic.mspot_flutter.ACTION_PREV"
        const val ACTION_TOGGLE = "com.mphatic.mspot_flutter.ACTION_TOGGLE"
        const val ACTION_NEXT = "com.mphatic.mspot_flutter.ACTION_NEXT"
        const val ACTION_STOP = "com.mphatic.mspot_flutter.ACTION_STOP"
    }

    interface ServiceCallback {
        fun onStateChanged(isPlaying: Boolean, positionMs: Long, durationMs: Long, trackId: String)
        fun onTrackCompleted(trackId: String)
        fun onRemoteCommand(command: String)
        fun onError(message: String)
    }

    inner class LocalBinder : Binder() {
        fun getService(): MSpotAudioService = this@MSpotAudioService
    }

    private val binder = LocalBinder()
    private var mediaPlayer: MediaPlayer? = null
    private var mediaSession: MediaSession? = null
    private var audioManager: AudioManager? = null
    private var focusRequest: AudioFocusRequest? = null
    private var wifiLock: WifiManager.WifiLock? = null

    private var currentTrackId: String = ""
    private var currentTitle: String = "MSpot"
    private var currentArtist: String = "Local Music"
    private var currentArtBitmap: Bitmap? = null
    private var isPrepared: Boolean = false
    private var hasActiveSession: Boolean = false
    private var resumeOnFocusGain: Boolean = false
    private var callback: ServiceCallback? = null

    private val mainHandler = Handler(Looper.getMainLooper())
    private val artExecutor = Executors.newSingleThreadExecutor()
    private val artCache = object : LruCache<String, Bitmap>(24) {}

    // Multi-click detector for wired inline headset button (1x Play/Pause, 2x Next, 3x Prev)
    private var headsetHookClickCount = 0
    private val headsetHookRunnable = Runnable {
        val clicks = headsetHookClickCount
        headsetHookClickCount = 0
        when {
            clicks == 1 -> triggerToggleOrResume()
            clicks == 2 -> callback?.onRemoteCommand("next")
            clicks >= 3 -> callback?.onRemoteCommand("prev")
        }
    }

    private val becomingNoisyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                resumeOnFocusGain = false
                pausePlayback()
            }
        }
    }

    private val progressRunnable = object : Runnable {
        override fun run() {
            val mp = mediaPlayer
            if (mp != null && isPrepared) {
                try {
                    if (mp.isPlaying) {
                        val pos = mp.currentPosition.toLong()
                        val dur = mp.duration.toLong().coerceAtLeast(0L)
                        callback?.onStateChanged(true, pos, dur, currentTrackId)
                    }
                } catch (_: Exception) {}
            }
            mainHandler.postDelayed(this, 800L)
        }
    }

    private val actionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            when (intent?.action) {
                ACTION_PREV -> callback?.onRemoteCommand("prev")
                ACTION_TOGGLE -> togglePlayPause()
                ACTION_NEXT -> callback?.onRemoteCommand("next")
                ACTION_STOP -> stopPlayback()
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        audioManager = getSystemService(Context.AUDIO_SERVICE) as AudioManager
        createNotificationChannel()
        initMediaSession()
        initWifiLock()

        val filter = IntentFilter().apply {
            addAction(ACTION_PREV)
            addAction(ACTION_TOGGLE)
            addAction(ACTION_NEXT)
            addAction(ACTION_STOP)
        }
        val noisyFilter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(actionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            registerReceiver(becomingNoisyReceiver, noisyFilter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(actionReceiver, filter)
            registerReceiver(becomingNoisyReceiver, noisyFilter)
        }
        mainHandler.post(progressRunnable)
    }

    override fun onBind(intent: Intent?): IBinder = binder

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            Intent.ACTION_MEDIA_BUTTON -> handleMediaButtonIntent(intent)
            ACTION_PREV -> callback?.onRemoteCommand("prev")
            ACTION_TOGGLE -> triggerToggleOrResume()
            ACTION_NEXT -> callback?.onRemoteCommand("next")
            ACTION_STOP -> stopPlayback()
        }
        return START_STICKY
    }

    fun setCallback(cb: ServiceCallback?) {
        callback = cb
    }

    fun refreshNotificationIfActive() {
        if (!hasActiveSession) return
        val playing = isPlayingNow()
        promoteToForeground(playing)
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        if (!isPlayingNow()) {
            stopPlayback()
            stopSelf()
        }
        super.onTaskRemoved(rootIntent)
    }

    private fun initWifiLock() {
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            @Suppress("DEPRECATION")
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wm.createWifiLock(mode, "MSpot:WifiAudioLock").apply {
                setReferenceCounted(false)
            }
        } catch (_: Exception) {}
    }

    private fun triggerToggleOrResume() {
        if (isPrepared && mediaPlayer != null) {
            togglePlayPause()
        } else {
            callback?.onRemoteCommand("toggle")
        }
    }

    private fun handleMediaButtonIntent(intent: Intent?): Boolean {
        if (intent == null) return false
        val keyEvent: KeyEvent? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_KEY_EVENT, KeyEvent::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_KEY_EVENT)
        }
        return handleMediaKeyEvent(keyEvent)
    }

    fun handleMediaKeyEvent(keyEvent: KeyEvent?): Boolean {
        if (keyEvent == null) return false
        if (keyEvent.action != KeyEvent.ACTION_DOWN || keyEvent.repeatCount > 0) {
            return true
        }

        when (keyEvent.keyCode) {
            KeyEvent.KEYCODE_HEADSETHOOK -> {
                headsetHookClickCount += 1
                mainHandler.removeCallbacks(headsetHookRunnable)
                if (headsetHookClickCount >= 3) {
                    headsetHookRunnable.run()
                } else {
                    mainHandler.postDelayed(headsetHookRunnable, 360L)
                }
                return true
            }
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE -> {
                triggerToggleOrResume()
                return true
            }
            KeyEvent.KEYCODE_MEDIA_PLAY -> {
                if (isPrepared && mediaPlayer != null) {
                    resumePlayback()
                } else {
                    callback?.onRemoteCommand("toggle")
                }
                return true
            }
            KeyEvent.KEYCODE_MEDIA_PAUSE -> {
                pausePlayback()
                return true
            }
            KeyEvent.KEYCODE_MEDIA_NEXT -> {
                callback?.onRemoteCommand("next")
                return true
            }
            KeyEvent.KEYCODE_MEDIA_PREVIOUS -> {
                callback?.onRemoteCommand("prev")
                return true
            }
            KeyEvent.KEYCODE_MEDIA_STOP -> {
                stopPlayback()
                return true
            }
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD -> {
                val dur = getDurationMs()
                val target = (getPositionMs() + 10_000L).let { if (dur > 0) it.coerceAtMost(dur) else it }
                seekTo(target)
                return true
            }
            KeyEvent.KEYCODE_MEDIA_REWIND -> {
                seekTo((getPositionMs() - 10_000L).coerceAtLeast(0L))
                return true
            }
        }
        return false
    }

    private fun initMediaSession() {
        val mediaButtonIntent = Intent(Intent.ACTION_MEDIA_BUTTON).apply {
            setClass(this@MSpotAudioService, MSpotAudioService::class.java)
        }
        val mbrFlags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
        } else {
            PendingIntent.FLAG_UPDATE_CURRENT
        }
        val mediaButtonPendingIntent = PendingIntent.getService(
            this, 77, mediaButtonIntent, mbrFlags
        )

        mediaSession = MediaSession(this, "MSpotNativeSession").apply {
            @Suppress("DEPRECATION")
            setFlags(
                MediaSession.FLAG_HANDLES_MEDIA_BUTTONS or
                    MediaSession.FLAG_HANDLES_TRANSPORT_CONTROLS
            )
            setMediaButtonReceiver(mediaButtonPendingIntent)
            setCallback(object : MediaSession.Callback() {
                override fun onMediaButtonEvent(mediaButtonIntent: Intent): Boolean {
                    if (handleMediaButtonIntent(mediaButtonIntent)) {
                        return true
                    }
                    return super.onMediaButtonEvent(mediaButtonIntent)
                }

                override fun onPlay() {
                    if (isPrepared && mediaPlayer != null) {
                        resumePlayback()
                    } else {
                        callback?.onRemoteCommand("toggle")
                    }
                }

                override fun onPause() {
                    resumeOnFocusGain = false
                    pausePlayback()
                }

                override fun onSkipToNext() {
                    callback?.onRemoteCommand("next")
                }

                override fun onSkipToPrevious() {
                    callback?.onRemoteCommand("prev")
                }

                override fun onFastForward() {
                    val dur = getDurationMs()
                    val target = (getPositionMs() + 10_000L).let { if (dur > 0) it.coerceAtMost(dur) else it }
                    seekTo(target)
                }

                override fun onRewind() {
                    seekTo((getPositionMs() - 10_000L).coerceAtLeast(0L))
                }

                override fun onSeekTo(pos: Long) {
                    seekTo(pos)
                }

                override fun onStop() {
                    resumeOnFocusGain = false
                    stopPlayback()
                }
            })
            isActive = true
        }
    }

    private fun requestAudioFocus(): Boolean {
        val am = audioManager ?: return true
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            if (focusRequest == null) {
                val attrs = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
                focusRequest = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                    .setAudioAttributes(attrs)
                    .setAcceptsDelayedFocusGain(true)
                    .setOnAudioFocusChangeListener { focusChange ->
                        when (focusChange) {
                            AudioManager.AUDIOFOCUS_LOSS -> {
                                resumeOnFocusGain = false
                                pausePlayback()
                            }
                            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> {
                                resumeOnFocusGain = isPlayingNow()
                                pausePlayback()
                            }
                            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> {
                                try { mediaPlayer?.setVolume(0.25f, 0.25f) } catch (_: Exception) {}
                            }
                            AudioManager.AUDIOFOCUS_GAIN -> {
                                try { mediaPlayer?.setVolume(1.0f, 1.0f) } catch (_: Exception) {}
                                if (resumeOnFocusGain) {
                                    resumeOnFocusGain = false
                                    resumePlayback()
                                }
                            }
                        }
                    }
                    .build()
            }
            val res = am.requestAudioFocus(focusRequest!!)
            return res == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
        return true
    }

    fun playSource(
        trackId: String,
        sourcePathOrUrl: String,
        title: String,
        artist: String,
        artPathOrUrl: String?
    ) {
        currentTrackId = trackId
        currentTitle = title.ifBlank { "Unknown Track" }
        currentArtist = artist.ifBlank { "Local Music" }
        // Immediately drop previous song's bitmap (or swap in cached bitmap in 0ms) so
        // lockscreen & notification never flash stale cover art on track switch!
        currentArtBitmap = if (!artPathOrUrl.isNullOrBlank()) artCache.get(artPathOrUrl) else null
        isPrepared = false
        hasActiveSession = true
        resumeOnFocusGain = false
        mediaSession?.isActive = true

        requestAudioFocus()
        try {
            if (wifiLock?.isHeld == false) {
                wifiLock?.acquire()
            }
        } catch (_: Exception) {}

        try {
            mediaPlayer?.reset()
            if (mediaPlayer == null) {
                mediaPlayer = MediaPlayer()
            }
            val mp = mediaPlayer!!
            mp.setWakeMode(applicationContext, PowerManager.PARTIAL_WAKE_LOCK)
            mp.setAudioAttributes(
                AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_MEDIA)
                    .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC)
                    .build()
            )

            mp.setOnPreparedListener { player ->
                isPrepared = true
                player.start()
                val dur = player.duration.toLong().coerceAtLeast(0L)
                updateMediaMetadata(dur)
                updatePlaybackState(true, 0L)
                promoteToForeground(true)
                callback?.onStateChanged(true, 0L, dur, currentTrackId)
            }

            mp.setOnCompletionListener { player ->
                if (isPrepared) {
                    val dur = try { player.duration.toLong().coerceAtLeast(0L) } catch (_: Exception) { 0L }
                    updatePlaybackState(false, dur)
                    callback?.onStateChanged(false, dur, dur, currentTrackId)
                    callback?.onTrackCompleted(currentTrackId)
                }
            }

            mp.setOnErrorListener { _, what, extra ->
                isPrepared = false
                callback?.onError("Audio error ($what:$extra)")
                true
            }

            if (sourcePathOrUrl.startsWith("http://") || sourcePathOrUrl.startsWith("https://")) {
                mp.setDataSource(applicationContext, Uri.parse(sourcePathOrUrl))
            } else {
                mp.setDataSource(sourcePathOrUrl)
            }
            mp.prepareAsync()

            updateMediaMetadata(0L)
            updatePlaybackState(true, 0L)
            promoteToForeground(true)
            loadArtworkAsync(artPathOrUrl)
        } catch (e: Exception) {
            callback?.onError(e.message ?: "Failed to play source")
        }
    }

    private fun loadArtworkAsync(artPathOrUrl: String?) {
        if (artPathOrUrl.isNullOrBlank()) {
            currentArtBitmap = null
            return
        }
        val cached = artCache.get(artPathOrUrl)
        if (cached != null) {
            currentArtBitmap = cached
            return
        }
        val expectedTrackId = currentTrackId
        artExecutor.execute {
            var bmp: Bitmap? = null
            try {
                if (artPathOrUrl.startsWith("http://") || artPathOrUrl.startsWith("https://")) {
                    val conn = (URL(artPathOrUrl).openConnection() as HttpURLConnection).apply {
                        connectTimeout = 2500
                        readTimeout = 2500
                        doInput = true
                    }
                    conn.connect()
                    if (conn.responseCode == 200) {
                        conn.inputStream.use { stream ->
                            bmp = BitmapFactory.decodeStream(stream)
                        }
                    }
                    conn.disconnect()
                } else {
                    val f = File(artPathOrUrl)
                    if (f.exists()) {
                        bmp = BitmapFactory.decodeFile(f.absolutePath)
                    }
                }
            } catch (_: Exception) {}

            if (bmp != null) {
                artCache.put(artPathOrUrl, bmp!!)
            }

            mainHandler.post {
                if (expectedTrackId == currentTrackId && bmp != null) {
                    currentArtBitmap = bmp
                    val dur = try {
                        if (isPrepared) mediaPlayer?.duration?.toLong()?.coerceAtLeast(0L) ?: 0L else 0L
                    } catch (_: Exception) { 0L }
                    updateMediaMetadata(dur)
                    val playing = try { isPrepared && (mediaPlayer?.isPlaying == true) } catch (_: Exception) { false }
                    promoteToForeground(playing)
                }
            }
        }
    }

    fun togglePlayPause() {
        val mp = mediaPlayer ?: return
        if (!isPrepared) return
        if (mp.isPlaying) {
            pausePlayback()
        } else {
            resumePlayback()
        }
    }

    fun pausePlayback() {
        val mp = mediaPlayer ?: return
        if (!isPrepared) return
        try {
            if (mp.isPlaying) {
                mp.pause()
            }
            val pos = mp.currentPosition.toLong()
            val dur = mp.duration.toLong().coerceAtLeast(0L)
            updatePlaybackState(false, pos)
            promoteToForeground(false)
            callback?.onStateChanged(false, pos, dur, currentTrackId)
        } catch (_: Exception) {}
    }

    fun resumePlayback() {
        val mp = mediaPlayer ?: return
        if (!isPrepared) return
        try {
            requestAudioFocus()
            mp.start()
            val pos = mp.currentPosition.toLong()
            val dur = mp.duration.toLong().coerceAtLeast(0L)
            updatePlaybackState(true, pos)
            promoteToForeground(true)
            callback?.onStateChanged(true, pos, dur, currentTrackId)
        } catch (_: Exception) {}
    }

    fun seekTo(positionMs: Long) {
        val mp = mediaPlayer ?: return
        if (!isPrepared) return
        try {
            val target = positionMs.coerceAtLeast(0L).toInt()
            mp.seekTo(target)
            val playing = mp.isPlaying
            val dur = mp.duration.toLong().coerceAtLeast(0L)
            updatePlaybackState(playing, target.toLong())
            callback?.onStateChanged(playing, target.toLong(), dur, currentTrackId)
        } catch (_: Exception) {}
    }

    fun stopPlayback() {
        try {
            isPrepared = false
            hasActiveSession = false
            mediaPlayer?.stop()
            mediaPlayer?.reset()
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
            }
            updatePlaybackState(false, 0L)
            mediaSession?.isActive = false
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            nm.cancel(NOTIFICATION_ID)
            callback?.onStateChanged(false, 0L, 0L, currentTrackId)
        } catch (_: Exception) {}
    }

    fun getPositionMs(): Long {
        val mp = mediaPlayer ?: return 0L
        if (!isPrepared) return 0L
        return try { mp.currentPosition.toLong() } catch (_: Exception) { 0L }
    }

    fun getDurationMs(): Long {
        val mp = mediaPlayer ?: return 0L
        if (!isPrepared) return 0L
        return try { mp.duration.toLong().coerceAtLeast(0L) } catch (_: Exception) { 0L }
    }

    fun isPlayingNow(): Boolean {
        val mp = mediaPlayer ?: return false
        if (!isPrepared) return false
        return try { mp.isPlaying } catch (_: Exception) { false }
    }

    private fun updateMediaMetadata(durationMs: Long) {
        val session = mediaSession ?: return
        val builder = MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_TITLE, currentTitle)
            .putString(MediaMetadata.METADATA_KEY_ARTIST, currentArtist)
            .putString(MediaMetadata.METADATA_KEY_ALBUM, "MSpot Library")
            .putLong(MediaMetadata.METADATA_KEY_DURATION, durationMs)
        if (currentArtBitmap != null) {
            builder.putBitmap(MediaMetadata.METADATA_KEY_ALBUM_ART, currentArtBitmap)
            builder.putBitmap(MediaMetadata.METADATA_KEY_DISPLAY_ICON, currentArtBitmap)
        }
        session.setMetadata(builder.build())
    }

    private fun updatePlaybackState(isPlaying: Boolean, positionMs: Long) {
        val session = mediaSession ?: return
        val actions = PlaybackState.ACTION_PLAY or
                PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_PLAY_PAUSE or
                PlaybackState.ACTION_SKIP_TO_NEXT or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS or
                PlaybackState.ACTION_FAST_FORWARD or
                PlaybackState.ACTION_REWIND or
                PlaybackState.ACTION_SEEK_TO or
                PlaybackState.ACTION_STOP

        val stateCode = if (isPlaying) PlaybackState.STATE_PLAYING else PlaybackState.STATE_PAUSED
        val speed = if (isPlaying) 1.0f else 0.0f

        val pbState = PlaybackState.Builder()
            .setActions(actions)
            .setState(stateCode, positionMs, speed, SystemClock.elapsedRealtime())
            .build()
        session.setPlaybackState(pbState)
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            // Silent yet IMPORTANCE_DEFAULT so Samsung One UI / Android 14-16 surfaces
            // the full Media Player card prominently on lockscreen & Quick Settings (never buried in Silent).
            val channel = NotificationChannel(
                CHANNEL_ID,
                "MSpot Now Playing",
                NotificationManager.IMPORTANCE_DEFAULT
            ).apply {
                description = "MSpot music playback controls"
                setSound(null, null)
                enableVibration(false)
                enableLights(false)
                setShowBadge(false)
                lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            }
            nm.createNotificationChannel(channel)
        }
    }

    private fun promoteToForeground(isPlaying: Boolean) {
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPending = PendingIntent.getActivity(
            this, 0, launchIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val prevPending = PendingIntent.getBroadcast(
            this, 1, Intent(ACTION_PREV).setPackage(packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val togglePending = PendingIntent.getBroadcast(
            this, 2, Intent(ACTION_TOGGLE).setPackage(packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val nextPending = PendingIntent.getBroadcast(
            this, 3, Intent(ACTION_NEXT).setPackage(packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )
        val stopPending = PendingIntent.getBroadcast(
            this, 4, Intent(ACTION_STOP).setPackage(packageName),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val playPauseIcon = if (isPlaying) android.R.drawable.ic_media_pause else android.R.drawable.ic_media_play
        val playPauseLabel = if (isPlaying) "Pause" else "Play"

        val style = Notification.MediaStyle()
            .setMediaSession(mediaSession?.sessionToken)
            .setShowActionsInCompactView(0, 1, 2)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        builder
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle(currentTitle)
            .setContentText(currentArtist)
            .setSubText("MSpot")
            .setContentIntent(contentPending)
            .setDeleteIntent(stopPending)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOnlyAlertOnce(true)
            .setOngoing(isPlaying)
            .setShowWhen(false)
            .setStyle(style)
            .addAction(Notification.Action.Builder(android.R.drawable.ic_media_previous, "Previous", prevPending).build())
            .addAction(Notification.Action.Builder(playPauseIcon, playPauseLabel, togglePending).build())
            .addAction(Notification.Action.Builder(android.R.drawable.ic_media_next, "Next", nextPending).build())

        if (currentArtBitmap != null) {
            builder.setLargeIcon(currentArtBitmap)
        }

        val notification = builder.build()
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        if (isPlaying) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIFICATION_ID,
                        notification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                    )
                } else {
                    startForeground(NOTIFICATION_ID, notification)
                }
            } catch (_: Exception) {
                nm.notify(NOTIFICATION_ID, notification)
            }
        } else {
            // Detach foreground when paused so the prominent media card remains resumable
            // yet cleanly swipe-dismissible when the user finishes listening.
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                    stopForeground(STOP_FOREGROUND_DETACH)
                } else {
                    @Suppress("DEPRECATION")
                    stopForeground(false)
                }
            } catch (_: Exception) {}
            nm.notify(NOTIFICATION_ID, notification)
        }
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(progressRunnable)
        mainHandler.removeCallbacks(headsetHookRunnable)
        try { unregisterReceiver(actionReceiver) } catch (_: Exception) {}
        try { unregisterReceiver(becomingNoisyReceiver) } catch (_: Exception) {}
        try {
            if (wifiLock?.isHeld == true) wifiLock?.release()
        } catch (_: Exception) {}
        try {
            mediaPlayer?.release()
            mediaPlayer = null
        } catch (_: Exception) {}
        try {
            mediaSession?.isActive = false
            mediaSession?.release()
        } catch (_: Exception) {}
        super.onDestroy()
    }
}

