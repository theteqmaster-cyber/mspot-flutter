package com.mphatic.mspot_flutter

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.media.AudioManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Bundle
import android.os.IBinder
import android.view.KeyEvent
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.net.NetworkInterface

class MainActivity : FlutterActivity(), MSpotAudioService.ServiceCallback {

    private val channelName = "com.mphatic.mspot/audio"
    private var methodChannel: MethodChannel? = null
    private var audioService: MSpotAudioService? = null
    private var serviceBound = false
    private data class PendingPlay(
        val trackId: String,
        val source: String,
        val title: String,
        val artist: String,
        val art: String?
    )
    private var pendingPlay: PendingPlay? = null

    private var multicastLock: WifiManager.MulticastLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private var wifiNetworkCallback: ConnectivityManager.NetworkCallback? = null

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, service: IBinder?) {
            val binder = service as? MSpotAudioService.LocalBinder
            audioService = binder?.getService()
            audioService?.setCallback(this@MainActivity)
            serviceBound = true
            val queued = pendingPlay
            if (queued != null) {
                pendingPlay = null
                audioService?.playSource(
                    queued.trackId,
                    queued.source,
                    queued.title,
                    queued.artist,
                    queued.art
                )
            }
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            audioService?.setCallback(null)
            audioService = null
            serviceBound = false
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        volumeControlStream = AudioManager.STREAM_MUSIC

        // Acquire Wi-Fi Multicast Lock and High-Perf Lock to prevent Android from filtering LAN UDP packets
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            multicastLock = wifi?.createMulticastLock("mspot_multicast_lock")?.apply {
                setReferenceCounted(false)
                acquire()
            }
            val lockMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY
            } else {
                @Suppress("DEPRECATION")
                WifiManager.WIFI_MODE_FULL_HIGH_PERF
            }
            wifiLock = wifi?.createWifiLock(lockMode, "mspot_activity_wifi_lock")?.apply {
                setReferenceCounted(false)
                acquire()
            }
        } catch (_: Exception) {}

        // Ensure process binds to Wi-Fi so local requests don't get routed to cellular data on Samsung One UI
        ensureLocalWifiRouting()

        requestNotificationPermissionIfNeeded()
        bindAudioService()
    }

    override fun onResume() {
        super.onResume()
        ensureLocalWifiRouting()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent?): Boolean {
        when (keyCode) {
            KeyEvent.KEYCODE_HEADSETHOOK,
            KeyEvent.KEYCODE_MEDIA_PLAY_PAUSE,
            KeyEvent.KEYCODE_MEDIA_PLAY,
            KeyEvent.KEYCODE_MEDIA_PAUSE,
            KeyEvent.KEYCODE_MEDIA_NEXT,
            KeyEvent.KEYCODE_MEDIA_PREVIOUS,
            KeyEvent.KEYCODE_MEDIA_STOP,
            KeyEvent.KEYCODE_MEDIA_FAST_FORWARD,
            KeyEvent.KEYCODE_MEDIA_REWIND -> {
                if (audioService?.handleMediaKeyEvent(event) == true) {
                    return true
                }
            }
        }
        return super.onKeyDown(keyCode, event)
    }

    private fun ensureLocalWifiRouting(): Boolean {
        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return false

            var candidateWifi: Network? = null
            @Suppress("DEPRECATION")
            for (net in cm.allNetworks) {
                val caps = cm.getNetworkCapabilities(net) ?: continue
                if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                ) {
                    candidateWifi = net
                    break
                }
            }

            if (candidateWifi != null) {
                val activeNet = cm.activeNetwork
                val activeCaps = if (activeNet != null) cm.getNetworkCapabilities(activeNet) else null
                val activeIsWifi = activeCaps?.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) == true
                if (!activeIsWifi) {
                    cm.bindProcessToNetwork(candidateWifi)
                }
                registerWifiCleanupCallback(cm)
                return true
            } else {
                cm.bindProcessToNetwork(null)
            }
        } catch (_: Exception) {}
        return false
    }

    private fun registerWifiCleanupCallback(cm: ConnectivityManager) {
        if (wifiNetworkCallback != null) return
        try {
            val req = NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .build()
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    ensureLocalWifiRouting()
                }

                override fun onLost(network: Network) {
                    try {
                        cm.bindProcessToNetwork(null)
                    } catch (_: Exception) {}
                }
            }
            wifiNetworkCallback = cb
            cm.registerNetworkCallback(req, cb)
        } catch (_: Exception) {}
    }

    private fun requestNotificationPermissionIfNeeded() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            if (ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED
            ) {
                ActivityCompat.requestPermissions(
                    this,
                    arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                    100
                )
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == 100 &&
            grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        ) {
            audioService?.refreshNotificationIfActive()
        }
    }

    private fun bindAudioService() {
        val intent = Intent(this, MSpotAudioService::class.java)
        bindService(intent, connection, Context.BIND_AUTO_CREATE)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "play" -> {
                    val trackId = call.argument<String>("trackId") ?: ""
                    val source = call.argument<String>("source") ?: ""
                    val title = call.argument<String>("title") ?: "MSpot"
                    val artist = call.argument<String>("artist") ?: "Local Music"
                    val art = call.argument<String>("art")
                    if (source.startsWith("http://10.") ||
                        source.startsWith("http://192.168.") ||
                        source.startsWith("http://172.")
                    ) {
                        ensureLocalWifiRouting()
                    }
                    val svcIntent = Intent(this, MSpotAudioService::class.java)
                    try {
                        ContextCompat.startForegroundService(this, svcIntent)
                    } catch (_: Exception) {
                        try { startService(svcIntent) } catch (_: Exception) {}
                    }
                    val svc = audioService
                    if (!serviceBound || svc == null) {
                        pendingPlay = PendingPlay(trackId, source, title, artist, art)
                        bindAudioService()
                    } else {
                        pendingPlay = null
                        svc.playSource(trackId, source, title, artist, art)
                    }
                    result.success(true)
                }
                "toggle" -> {
                    audioService?.togglePlayPause()
                    result.success(true)
                }
                "pause" -> {
                    audioService?.pausePlayback()
                    result.success(true)
                }
                "resume" -> {
                    audioService?.resumePlayback()
                    result.success(true)
                }
                "seek" -> {
                    val posMs = (call.argument<Number>("positionMs")?.toLong()) ?: 0L
                    audioService?.seekTo(posMs)
                    result.success(true)
                }
                "stop" -> {
                    audioService?.stopPlayback()
                    result.success(true)
                }
                "getState" -> {
                    val map = mapOf(
                        "isPlaying" to (audioService?.isPlayingNow() ?: false),
                        "positionMs" to (audioService?.getPositionMs() ?: 0L),
                        "durationMs" to (audioService?.getDurationMs() ?: 0L)
                    )
                    result.success(map)
                }
                "getLocalLanIps" -> {
                    ensureLocalWifiRouting()
                    result.success(getLocalIpv4Addresses())
                }
                "bindToLocalWifi" -> {
                    result.success(ensureLocalWifiRouting())
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun getLocalIpv4Addresses(): List<String> {
        val ips = linkedSetOf<String>()

        // 1. ConnectivityManager link properties
        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            if (cm != null) {
                @Suppress("DEPRECATION")
                for (net in cm.allNetworks) {
                    val caps = cm.getNetworkCapabilities(net) ?: continue
                    if (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                        caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)
                    ) {
                        val props = cm.getLinkProperties(net) ?: continue
                        for (linkAddr in props.linkAddresses) {
                            val addr = linkAddr.address
                            if (addr is Inet4Address && !addr.isLoopbackAddress) {
                                val host = addr.hostAddress
                                if (!host.isNullOrEmpty() && (host.startsWith("192.168.") || host.startsWith("10.") || host.startsWith("172."))) {
                                    ips.add(host)
                                }
                            }
                        }
                    }
                }
            }
        } catch (_: Exception) {}

        // 2. WifiManager connectionInfo fallback
        try {
            val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            @Suppress("DEPRECATION")
            val ipInt = wifi?.connectionInfo?.ipAddress ?: 0
            if (ipInt != 0) {
                val ipStr = String.format(
                    java.util.Locale.US,
                    "%d.%d.%d.%d",
                    ipInt and 0xff,
                    ipInt shr 8 and 0xff,
                    ipInt shr 16 and 0xff,
                    ipInt shr 24 and 0xff
                )
                if (ipStr != "0.0.0.0" && (ipStr.startsWith("192.168.") || ipStr.startsWith("10.") || ipStr.startsWith("172."))) {
                    ips.add(ipStr)
                }
            }
        } catch (_: Exception) {}

        // 3. NetworkInterface fallback
        try {
            val interfaces = NetworkInterface.getNetworkInterfaces() ?: return ips.toList()
            for (intf in interfaces) {
                if (!intf.isUp || intf.isLoopback) continue
                val name = intf.name.lowercase()
                if (name.startsWith("rmnet") || name.startsWith("ccmni") || name.startsWith("tun") || name.startsWith("ppp") || name.startsWith("dummy")) {
                    continue
                }
                for (addr in intf.inetAddresses) {
                    if (addr is Inet4Address && !addr.isLoopbackAddress) {
                        val ip = addr.hostAddress ?: continue
                        if (ip.startsWith("192.168.") || ip.startsWith("10.") || ip.startsWith("172.")) {
                            ips.add(ip)
                        }
                    }
                }
            }
        } catch (_: Exception) {}

        return ips.toList()
    }

    override fun onStateChanged(isPlaying: Boolean, positionMs: Long, durationMs: Long, trackId: String) {
        runOnUiThread {
            methodChannel?.invokeMethod(
                "onStateChanged",
                mapOf(
                    "isPlaying" to isPlaying,
                    "positionMs" to positionMs,
                    "durationMs" to durationMs,
                    "trackId" to trackId
                )
            )
        }
    }

    override fun onTrackCompleted(trackId: String) {
        runOnUiThread {
            methodChannel?.invokeMethod("onTrackCompleted", mapOf("trackId" to trackId))
        }
    }

    override fun onRemoteCommand(command: String) {
        runOnUiThread {
            methodChannel?.invokeMethod("onRemoteCommand", mapOf("command" to command))
        }
    }

    override fun onError(message: String) {
        runOnUiThread {
            methodChannel?.invokeMethod("onError", mapOf("message" to message))
        }
    }

    override fun onDestroy() {
        if (serviceBound) {
            try {
                audioService?.setCallback(null)
                unbindService(connection)
            } catch (_: Exception) {}
            serviceBound = false
        }
        try {
            val cm = applicationContext.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            wifiNetworkCallback?.let { cm?.unregisterNetworkCallback(it) }
            wifiNetworkCallback = null
        } catch (_: Exception) {}
        try {
            multicastLock?.let { if (it.isHeld) it.release() }
            wifiLock?.let { if (it.isHeld) it.release() }
        } catch (_: Exception) {}
        super.onDestroy()
    }
}
