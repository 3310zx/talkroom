package com.example.llm_chat_app

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.content.FileProvider
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream

class MainActivity : FlutterActivity() {
    private var shareChannel: MethodChannel? = null
    private var pendingSharePayload: Map<String, Any>? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Android 15/16 Edge-to-Edge：内容延伸到透明状态栏与导航栏下方。
        WindowCompat.setDecorFitsSystemWindows(window, false)
        extractShareIntent(intent)?.let { pendingSharePayload = it }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val payload = extractShareIntent(intent) ?: return
        val ch = shareChannel
        if (ch != null) {
            ch.invokeMethod("onShareReceived", payload)
        } else {
            pendingSharePayload = payload
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "talkroom/apk_install"
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "canRequestInstall" -> result.success(canRequestInstall())
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrBlank()) {
                        result.error("INVALID_PATH", "APK 路径为空", null)
                    } else {
                        installApk(path, result)
                    }
                }
                else -> result.notImplemented()
            }
        }

        val shareCh = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "talkroom/share_intent"
        )
        shareChannel = shareCh
        shareCh.setMethodCallHandler { call, result ->
            when (call.method) {
                "consumeInitialShare" -> {
                    val payload = pendingSharePayload
                    pendingSharePayload = null
                    result.success(payload)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** 解析 ACTION_SEND（文本 / 图片 / PDF），将 content:// 流拷贝到 cacheDir 供 Dart 安全读取。 */
    private fun extractShareIntent(intent: Intent?): Map<String, Any>? {
        if (intent == null || intent.action != Intent.ACTION_SEND) return null
        val type = intent.type ?: ""
        if (type.startsWith("text/")) {
            val text = intent.getStringExtra(Intent.EXTRA_TEXT)
            if (!text.isNullOrBlank()) {
                return mapOf("kind" to "text", "text" to text)
            }
        }
        val uri: Uri? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(Intent.EXTRA_STREAM)
        }
        if (uri != null) {
            val copied = copyUriToCache(uri, type)
            if (copied != null) {
                return mapOf("kind" to "file", "path" to copied.absolutePath)
            }
        }
        return null
    }

    private fun copyUriToCache(uri: Uri, mimeType: String): File? {
        return try {
            val displayName = queryDisplayName(uri) ?: run {
                val ext = when {
                    mimeType.contains("png") -> "png"
                    mimeType.contains("webp") -> "webp"
                    mimeType.contains("gif") -> "gif"
                    mimeType.contains("pdf") -> "pdf"
                    mimeType.startsWith("image/") -> "jpg"
                    else -> "bin"
                }
                "shared.${ext}"
            }
            val safeName = displayName.replace(Regex("[\\\\/:*?\"<>|]"), "_")
            val target = File(cacheDir, "shared_${System.currentTimeMillis()}_$safeName")
            contentResolver.openInputStream(uri)?.use { input ->
                FileOutputStream(target).use { output ->
                    input.copyTo(output)
                }
            } ?: return null
            if (target.length() > 0L) target else null
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)
                ?.use { cursor ->
                    if (cursor.moveToFirst()) {
                        val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                        if (idx >= 0) cursor.getString(idx) else null
                    } else null
                }
        } catch (_: Exception) {
            null
        }
    }

    /** Android 8+（API 26）起安装未知来源应用需用户授权。 */
    private fun canRequestInstall(): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            packageManager.canRequestPackageInstalls()

    private fun installApk(path: String, result: MethodChannel.Result) {
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !packageManager.canRequestPackageInstalls()
            ) {
                val intent = Intent(
                    Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                    Uri.parse("package:$packageName")
                )
                startActivity(intent)
                result.success("NEED_PERMISSION")
                return
            }
            val file = File(path)
            if (!file.exists()) {
                result.error("FILE_NOT_FOUND", "APK 文件不存在：$path", null)
                return
            }
            val uri: Uri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                file
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(intent)
            result.success("OK")
        } catch (e: Exception) {
            result.error("INSTALL_FAILED", e.message ?: "安装失败", null)
        }
    }
}
