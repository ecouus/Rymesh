package dev.rymesh.rymesh_app

import android.content.ComponentName
import android.content.Intent
import android.os.Build
import android.content.pm.PackageManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.io.FileOutputStream
import java.nio.file.Files
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import dev.rymesh.mobile.Mobile

class MainActivity : FlutterActivity() {
    private val channelName = "dev.rymesh.app/console"
    private lateinit var channel: MethodChannel
    private var consoleOrigin: String? = null
    private var speech: ChatSpeech? = null
    private var voiceInput: VoiceInput? = null

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        if (intent.data?.scheme == "rymesh-notification") channel.invokeMethod("notificationOpened", null)
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        speech = ChatSpeech(this, engine.dartExecutor.binaryMessenger)
        voiceInput = VoiceInput(this, engine.dartExecutor.binaryMessenger)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, channelName)
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "background" -> result.success(moveTaskToBack(true))
                "takeNotification" -> {
                    val uri = intent.data
                    if (uri?.scheme == "rymesh-notification") intent.data = null
                    result.success(uri?.takeIf { it.scheme == "rymesh-notification" && it.authority == "chat" }
                        ?.pathSegments?.takeIf { it.size == 2 })
                }
                "watchApprovals" -> {
                    val origin = call.argument<String>("origin") ?: consoleOrigin
                    val cookie = call.argument<String>("cookie")
                    if (origin != null && cookie != null) watchApprovals(origin, cookie)
                    result.success(null)
                }
                "stopApprovals" -> {
                    stopService(Intent(this, ApprovalService::class.java))
                    result.success(null)
                }
                "startConsole" -> startConsole(result)
                "getAppIcon" -> result.success(if (iconEnabled("IconBlack")) "black" else "white")
                "setAppIcon" -> {
                    val name = call.argument<String>("name")
                    if (name == "white" || name == "black") {
                        setAppIcon(name)
                        result.success(name)
                    } else result.error("bad_icon", "unknown icon", null)
                }
                "installApk" -> installApk(call.argument<String>("path"), result)
                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        if (voiceInput?.onRequestPermissionsResult(requestCode, grantResults) == true) return
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (voiceInput?.onActivityResult(requestCode, resultCode, data) == true) return
        super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onStop() {
        speech?.stop()
        voiceInput?.cancel()
        super.onStop()
    }

    override fun cleanUpFlutterEngine(engine: FlutterEngine) {
        speech?.close()
        speech = null
        voiceInput?.close()
        voiceInput = null
        super.cleanUpFlutterEngine(engine)
    }

    private fun watchApprovals(origin: String, cookie: String) {
        startForegroundService(Intent(this, ApprovalService::class.java)
            .putExtra("origin", origin).putExtra("cookie", cookie))
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED &&
            !getPreferences(MODE_PRIVATE).getBoolean("askedNotifications", false)) {
            getPreferences(MODE_PRIVATE).edit().putBoolean("askedNotifications", true).apply()
            requestPermissions(arrayOf(android.Manifest.permission.POST_NOTIFICATIONS), 1)
        }
    }

    private fun startConsole(result: MethodChannel.Result) {
        Thread {
                try {
                    android.util.Log.i("RymeshFlutter", "Preparing console assets")
                    removeOldNodeBinaries()
                    android.util.Log.i("RymeshFlutter", "Starting embedded console")
                    val url = Mobile.start(filesDir.absolutePath, vaultKey())
                    android.util.Log.i("RymeshFlutter", "Embedded console started")
                    runOnUiThread {
                        val uri = java.net.URI(url)
                        consoleOrigin = uri.scheme + "://" + uri.authority
                        result.success(url)
                    }
                }
                catch (error: Exception) { runOnUiThread { result.error("console_start", error.message, null) } }
        }.start()
    }

    // Older versions carried the Linux node programs and unpacked them here;
    // nodes now download releases from GitHub, so free the space.
    private fun removeOldNodeBinaries() {
        File(filesDir, "data/dist").deleteRecursively()
    }

    private fun alias(name: String) = ComponentName(this, "dev.rymesh.rymesh_app.$name")

    private fun iconEnabled(name: String): Boolean {
        val state = packageManager.getComponentEnabledSetting(alias(name))
        return state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED
    }

    // Enable the new launcher alias before disabling the old one, so the app
    // never has zero launcher entries. DONT_KILL_APP keeps this process alive.
    private fun setAppIcon(name: String) {
        val on = if (name == "black") "IconBlack" else "IconWhite"
        val off = if (name == "black") "IconWhite" else "IconBlack"
        packageManager.setComponentEnabledSetting(alias(on),
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED, PackageManager.DONT_KILL_APP)
        packageManager.setComponentEnabledSetting(alias(off),
            PackageManager.COMPONENT_ENABLED_STATE_DISABLED, PackageManager.DONT_KILL_APP)
    }

    private fun installApk(path: String?, result: MethodChannel.Result) {
        val file = path?.let { File(it) }
        val updates = File(filesDir, "data/update").canonicalFile
        if (file == null || !file.canonicalFile.startsWith(updates) || !file.isFile) {
            result.error("bad_path", "not a downloaded update", null)
            return
        }
        if (Build.VERSION.SDK_INT >= 26 && !packageManager.canRequestPackageInstalls()) {
            // The user must allow installs from Rymesh once; come back and tap again.
            startActivity(Intent(android.provider.Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                android.net.Uri.parse("package:$packageName")))
            result.success("needs_permission")
            return
        }
        val uri = androidx.core.content.FileProvider.getUriForFile(this, "$packageName.updates", file)
        startActivity(Intent(Intent.ACTION_VIEW)
            .setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK))
        result.success("started")
    }

    private fun vaultKey(): ByteArray? {
        val keyFile = File(filesDir, "vault.key.enc")
        // Keep using the Go vault key if the old installation used its fallback.
        if (!keyFile.exists() && File(filesDir, "data/vault.key").exists()) return null
        return try {
            val alias = "rymesh-vault"
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            if (!store.containsAlias(alias)) {
                KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").apply {
                    init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).setKeySize(256).build())
                }.generateKey()
            }
            val wrappingKey = store.getKey(alias, null) as SecretKey
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            if (keyFile.exists()) {
                val sealed = Files.readAllBytes(keyFile.toPath())
                cipher.init(Cipher.DECRYPT_MODE, wrappingKey, GCMParameterSpec(128, sealed, 0, 12))
                cipher.doFinal(sealed, 12, sealed.size - 12)
            } else {
                val key = ByteArray(32).also(SecureRandom()::nextBytes)
                cipher.init(Cipher.ENCRYPT_MODE, wrappingKey)
                val iv = cipher.iv
                val sealed = iv + cipher.doFinal(key)
                val temp = File(filesDir, "vault.key.enc.tmp")
                Files.write(temp.toPath(), sealed)
                check(temp.renameTo(keyFile))
                key
            }
        } catch (_: Exception) { null }
    }
}
