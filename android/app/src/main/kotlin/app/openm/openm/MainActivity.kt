package app.openm.openm

import android.content.Intent
import android.media.audiofx.AudioEffect
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var cast: CastBridge? = null
    private var backup: Pair<java.io.File, MethodChannel.Result>? = null
    private var exporter: MethodChannel? = null

    @Deprecated("Activity result bridge for the system document picker")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != 47219) {
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val (file, reply) = backup ?: return
        backup = null
        val uri = data?.data
        if (resultCode != RESULT_OK || uri == null) {
            reply.success(false)
            return
        }
        Thread {
            try {
                require(uri.scheme == "content")
                requireNotNull(contentResolver.openOutputStream(uri, "wt")).use { out ->
                    file.inputStream().use { it.copyTo(out) }
                }
                reply.success(true)
            } catch (_: Exception) {
                reply.error("export", "无法保存备份", null)
            }
        }.start()
    }
    private var effects: MethodChannel? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        registerServerLogins(messenger, noBackupFilesDir)
        exporter = MethodChannel(messenger, "app.openm/backup").apply {
            setMethodCallHandler { call, reply ->
                if (call.method != "save") return@setMethodCallHandler reply.notImplemented()
                try {
                    check(backup == null)
                    val file = java.io.File(call.arguments as String).canonicalFile
                    require(file.parentFile?.parentFile == cacheDir.canonicalFile && file.extension == "tinglan")
                    val picker = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                        addCategory(Intent.CATEGORY_OPENABLE)
                        type = "application/octet-stream"
                        putExtra(Intent.EXTRA_TITLE, file.name)
                    }
                    startActivityForResult(picker, 47219)
                    backup = file to reply
                } catch (_: Exception) {
                    reply.error("picker", "无法打开文件选择器", null)
                }
            }
        }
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
        exporter?.setMethodCallHandler(null)
        exporter = null
        backup?.second?.success(false)
        backup = null
        effects?.setMethodCallHandler(null)
        effects = null
        cast?.dispose()
        cast = null
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
