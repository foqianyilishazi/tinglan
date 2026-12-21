package app.openm.openm

import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.widget.ArrayAdapter
import androidx.annotation.Keep
import androidx.mediarouter.media.MediaRouter
import com.google.android.gms.cast.*
import com.google.android.gms.cast.framework.*
import com.google.android.gms.cast.framework.media.RemoteMediaClient
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.net.Inet4Address
import java.net.InetAddress
import java.net.NetworkInterface
import java.net.URI
import java.util.concurrent.ForkJoinPool

private const val APP_ID = CastMediaControlIntent.DEFAULT_MEDIA_RECEIVER_APPLICATION_ID

@Keep
class OpenCastOptions : OptionsProvider {
    override fun getCastOptions(context: Context) = CastOptions.Builder()
        .setReceiverApplicationId(APP_ID)
        .setResumeSavedSession(false)
        .setEnableReconnectionService(false)
        .setSessionTransferEnabled(false)
        .build()

    override fun getAdditionalSessionProviders(context: Context): List<SessionProvider>? = null
}

internal class CastBridge(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "openm/cast")
    private var active: Attempt? = null

    init {
        channel.setMethodCallHandler { call, result ->
            val current = active
            when {
                call.method == "connect" -> {
                    if (current != null) result.error("busy", null, null)
                    else {
                        val attempt = Attempt(call.argument<String>("id")!!, result)
                        active = attempt
                        attempt.start()
                    }
                }
                current == null || current.id != call.argument<String>("id") ->
                    result.error("disconnected", null, null)
                call.method == "play" -> current.play(call, result)
                call.method == "stop" -> result.success(current.close("stopped"))
                else -> result.notImplemented()
            }
        }
    }

    fun dispose() {
        active?.close("disconnected")
        channel.setMethodCallHandler(null)
    }

    private inner class Attempt(val id: String, result: MethodChannel.Result) :
        SessionManagerListener<CastSession> {
        private var connecting: MethodChannel.Result? = result
        private var loading: MethodChannel.Result? = null
        private var manager: SessionManager? = null
        private var dialog: AlertDialog? = null
        private var removeDiscovery: (() -> Unit)? = null
        private var selected: String? = null
        private var session: CastSession? = null
        private var receiver: Inet4Address? = null
        private var client: RemoteMediaClient? = null
        private var content: String? = null
        private val timer = Handler(Looper.getMainLooper())
        private val timeout = Runnable { close("timeout") }

        fun start() {
            timer.postDelayed(timeout, 60000)
            try {
                CastContext.getSharedInstance(activity.applicationContext, ForkJoinPool.commonPool())
                    .addOnCompleteListener { task ->
                        if (active === this) {
                            try { choose(task.result) } catch (_: Exception) { close("unavailable") }
                        }
                    }
            } catch (_: Exception) { close("unavailable") }
        }

        private fun choose(context: CastContext) {
            val sessions = context.sessionManager
            check(sessions.currentCastSession == null)
            manager = sessions
            sessions.addSessionManagerListener(this, CastSession::class.java)
            val router = MediaRouter.getInstance(activity)
            val selector = requireNotNull(context.mergedSelector)
            class Choice(val route: MediaRouter.RouteInfo) {
                override fun toString() = route.name
            }
            val adapter = ArrayAdapter<Choice>(activity, android.R.layout.simple_list_item_1)
            val routes = object : MediaRouter.Callback() {
                fun refresh() {
                    adapter.clear()
                    adapter.addAll(router.routes.filter {
                        it.isEnabled && !it.isDefault && it.matchesSelector(selector) &&
                            CastDevice.getFromBundle(it.extras) != null
                    }.map { Choice(it) })
                }
                override fun onRouteAdded(r: MediaRouter, route: MediaRouter.RouteInfo) = refresh()
                override fun onRouteRemoved(r: MediaRouter, route: MediaRouter.RouteInfo) = refresh()
                override fun onRouteChanged(r: MediaRouter, route: MediaRouter.RouteInfo) = refresh()
            }
            dialog = AlertDialog.Builder(activity).setTitle("选择 Google Cast 设备")
                .setAdapter(adapter) { _, index ->
                    try {
                        val route = requireNotNull(adapter.getItem(index)).route
                        selected = requireNotNull(CastDevice.getFromBundle(route.extras)).deviceId
                        stopDiscovery()
                        route.select()
                    } catch (_: Exception) { close("unavailable") }
                }.setNegativeButton(android.R.string.cancel) { _, _ -> close("cancelled") }
                .setOnCancelListener { close("cancelled") }.show()
            removeDiscovery = { router.removeCallback(routes) }
            router.addCallback(selector, routes, MediaRouter.CALLBACK_FLAG_PERFORM_ACTIVE_SCAN)
            routes.refresh()
        }

        private fun stopDiscovery() {
            removeDiscovery?.invoke()
            removeDiscovery = null
            dialog?.dismiss()
            dialog = null
        }

        override fun onSessionStarted(s: CastSession, sessionId: String) {
            if (active !== this) return
            try {
                val device = requireNotNull(s.castDevice)
                check(selected == device.deviceId && s.applicationMetadata?.applicationId == APP_ID)
                session = s
                val ip = device.inetAddress as Inet4Address
                check(ip.isSiteLocalAddress)
                receiver = ip
                timer.removeCallbacks(timeout)
                connecting?.success(ip.hostAddress)
                connecting = null
            } catch (_: Exception) { close("unverified_receiver") }
        }

        private val status = object : RemoteMediaClient.Callback() {
            override fun onStatusUpdated() {
                val state = client?.mediaStatus ?: return
                if (loading == null && (state.mediaInfo?.contentId != content ||
                        state.playerState == MediaStatus.PLAYER_STATE_IDLE)) close("ended")
            }
        }

        fun play(call: MethodCall, result: MethodChannel.Result) {
            if (connecting != null || content != null) return result.error("busy", null, null)
            loading = result
            try {
                val s = requireNotNull(session)
                check(s.isConnected && manager?.currentCastSession === s && s.castDevice?.inetAddress == receiver)
                val url = call.argument<String>("uri")!!
                val uri = URI(url)
                require(url.matches(Regex("http://[0-9.]+:[0-9]{1,5}/[A-Za-z0-9_-]{32}")))
                val local = InetAddress.getByName(requireNotNull(uri.host)) as Inet4Address
                require(local.isSiteLocalAddress && NetworkInterface.getByInetAddress(local) != null)
                val mime = call.argument<String>("mime")!!
                require(mime.matches(Regex("audio/(mpeg|aac|flac|wav|ogg|mp4)")))
                val media = MediaInfo.Builder(url).setContentType(mime)
                    .setStreamType(MediaInfo.STREAM_TYPE_BUFFERED).build()
                val request = MediaLoadRequestData.Builder().setMediaInfo(media).setAutoplay(true)
                    .setCurrentTime(call.argument<Number>("position")!!.toLong().coerceAtLeast(0)).build()
                val remote = requireNotNull(s.remoteMediaClient)
                client = remote
                content = url
                remote.registerCallback(status)
                timer.postDelayed(timeout, 30000)
                remote.load(request).setResultCallback { response ->
                    if (active === this) {
                        if (!response.status.isSuccess) close("load_failed")
                        else {
                            timer.removeCallbacks(timeout)
                            loading = null
                            result.success(null)
                            status.onStatusUpdated()
                        }
                    }
                }
            } catch (_: Exception) { close("load_failed") }
        }

        fun close(reason: String): Long? {
            if (active !== this) return null
            active = null
            timer.removeCallbacks(timeout)
            stopDiscovery()
            val sessions = manager
            sessions?.removeSessionManagerListener(this, CastSession::class.java)
            val position = runCatching {
                client?.unregisterCallback(status)
                client?.takeIf { it.mediaInfo?.contentId == content }?.approximateStreamPosition
            }.getOrNull()
            runCatching {
                if (selected != null && sessions?.currentCastSession?.castDevice?.deviceId == selected) {
                    sessions?.endCurrentSession(content != null && (position != null || loading != null))
                }
            }
            connecting?.error(reason, null, null)
            loading?.error(reason, null, null)
            if (connecting == null) channel.invokeMethod("disconnected", mapOf("id" to id, "position" to position))
            return position
        }

        override fun onSessionStarting(s: CastSession) = Unit
        override fun onSessionEnding(s: CastSession) = Unit
        override fun onSessionStartFailed(s: CastSession, error: Int) { close("connection_failed") }
        override fun onSessionEnded(s: CastSession, error: Int) { close("disconnected") }
        override fun onSessionSuspended(s: CastSession, reason: Int) { close("disconnected") }
        override fun onSessionResuming(s: CastSession, id: String) { close("disconnected") }
        override fun onSessionResumed(s: CastSession, suspended: Boolean) { close("disconnected") }
        override fun onSessionResumeFailed(s: CastSession, error: Int) { close("disconnected") }
    }
}
