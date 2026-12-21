package app.openm.openm

import android.app.Activity
import android.app.PendingIntent
import android.appwidget.AppWidgetManager
import android.appwidget.AppWidgetProvider
import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.widget.RemoteViews
import android.widget.Toast
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.MethodChannel

private const val PREFIX = "app.openm.openm.quick."
private val commands = mapOf(
    "recent" to R.id.quick_recent,
    "favorites" to R.id.quick_favorites,
    "offline" to R.id.quick_offline,
    "pause" to R.id.quick_pause,
)

class PlaybackWidget : AppWidgetProvider() {
    override fun onUpdate(context: Context, manager: AppWidgetManager, ids: IntArray) {
        val views = RemoteViews(context.packageName, R.layout.playback_widget)
        for ((command, view) in commands) {
            val intent = Intent(context, QuickPlayback::class.java).setAction(PREFIX + command)
            views.setOnClickPendingIntent(view, PendingIntent.getActivity(
                context, view, intent, PendingIntent.FLAG_IMMUTABLE
            ))
        }
        manager.updateAppWidget(ids, views)
    }
}

// No data, extras, credentials or deferred commands. In particular, never create
// an engine here: app startup could reconnect a previously selected server.
class QuickPlayback : Activity() {
    override fun onCreate(state: Bundle?) {
        super.onCreate(state)
        if (state == null && intent.data == null) {
            commands.keys.firstOrNull { PREFIX + it == intent.action }?.let { dispatch(it) }
        }
        finish()
    }

    private fun dispatch(command: String) {
        val context = applicationContext
        fun unavailable() = Toast.makeText(context, R.string.quick_unavailable, Toast.LENGTH_SHORT).show()
        val engine = FlutterEngineCache.getInstance().get(AudioServicePlugin.getFlutterEngineId())
            ?: return unavailable()
        val channel = MethodChannel(engine.dartExecutor.binaryMessenger, "app.openm.openm/quick")
        channel.invokeMethod(command, null, object : MethodChannel.Result {
            override fun success(result: Any?) { if (result != true) unavailable() }
            override fun error(code: String, message: String?, details: Any?) = unavailable()
            override fun notImplemented() = unavailable()
        })
    }
}
