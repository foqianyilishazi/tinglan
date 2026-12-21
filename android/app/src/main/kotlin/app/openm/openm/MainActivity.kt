package app.openm.openm

import android.content.Intent
import android.media.audiofx.AudioEffect
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var cast: CastBridge? = null
    private var effects: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        registerServerLogins(messenger, noBackupFilesDir)
        cast = CastBridge(this, messenger)
        effects = MethodChannel(messenger, "app.openm/effects").apply {
            setMethodCallHandler { call, result ->
                if (call.method != "available" && call.method != "open") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                result.success(runCatching {
                    val panel = Intent(AudioEffect.ACTION_DISPLAY_AUDIO_EFFECT_CONTROL_PANEL)
                    if (isFinishing || isDestroyed || panel.resolveActivity(packageManager) == null) {
                        return@runCatching false
                    }
                    if (call.method == "open") {
                        val id = call.arguments as? Int ?: return@runCatching false
                        if (id <= 0) return@runCatching false
                        panel.putExtra(AudioEffect.EXTRA_AUDIO_SESSION, id)
                        panel.putExtra(AudioEffect.EXTRA_PACKAGE_NAME, packageName)
                        panel.putExtra(AudioEffect.EXTRA_CONTENT_TYPE, AudioEffect.CONTENT_TYPE_MUSIC)
                        startActivity(panel)
                    }
                    true
                }.getOrDefault(false))
            }
        }
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        effects?.setMethodCallHandler(null)
        effects = null
        cast?.dispose()
        cast = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
