package app.openm.openm

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

private const val alias = "app.openm.server-logins"

private fun encryptionKey(): SecretKey {
    val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    (store.getKey(alias, null) as? SecretKey)?.let { return it }
    val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
    generator.init(
        KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build(),
    )
    return generator.generateKey()
}

// A serial queue protects key creation and atomic updates. Only ciphertext
// goes to noBackupFilesDir; bind it to the exact server via authenticated data.
fun registerServerLogins(messenger: BinaryMessenger, directory: File) {
    MethodChannel(
        messenger, "app.openm/server-logins", StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    ).setMethodCallHandler { call, result ->
        try {
            val key = requireNotNull(call.argument<String>("key"))
            require(key.matches(Regex("[0-9a-f]{64}")))
            val file = AtomicFile(File(directory, "server-$key"))
            when (call.method) {
                "read" -> {
                    if (!file.baseFile.exists()) return@setMethodCallHandler result.success(null)
                    val data = file.readFully()
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.DECRYPT_MODE, encryptionKey(), GCMParameterSpec(128, data, 0, 12))
                    cipher.updateAAD(key.toByteArray())
                    result.success(String(cipher.doFinal(data, 12, data.size - 12), Charsets.UTF_8))
                }
                "write" -> {
                    val value = requireNotNull(call.argument<String>("value"))
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.ENCRYPT_MODE, encryptionKey())
                    cipher.updateAAD(key.toByteArray())
                    val bytes = cipher.iv + cipher.doFinal(value.toByteArray())
                    val out = file.startWrite()
                    try {
                        out.write(bytes)
                        file.finishWrite(out)
                    } catch (e: Exception) {
                        file.failWrite(out)
                        throw e
                    }
                    result.success(null)
                }
                "delete" -> {
                    file.delete()
                    check(!file.baseFile.exists())
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        } catch (_: Exception) {
            result.error("KEYSTORE", null, null)
        }
    }
}
