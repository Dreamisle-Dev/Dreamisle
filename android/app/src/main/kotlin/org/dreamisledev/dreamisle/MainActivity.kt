package org.dreamisledev.dreamisle

import android.Manifest
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.DocumentsContract
import android.provider.MediaStore
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "org.dreamisledev.dreamisle/native_host"
        private const val REQ_AUDIO_PERMISSION = 4107
    }

    private var pendingPermissionResult: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        RustEngineBridge.initWithContext(applicationContext)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "syncNowPlaying" -> {
                        val title = call.argument<String>("title") ?: "Dreamisle"
                        val artist = call.argument<String>("artist") ?: ""
                        val album = call.argument<String>("album")
                        val durationMs = (call.argument<Number>("durationMs") ?: 0).toLong()
                        val positionMs = (call.argument<Number>("positionMs") ?: 0).toLong()
                        val isPlaying = call.argument<Boolean>("isPlaying") ?: false
                        val coverPath = call.argument<String>("coverPath")
                        DreamislePlaybackService.syncNowPlaying(
                            applicationContext,
                            title,
                            artist,
                            album,
                            durationMs,
                            positionMs,
                            isPlaying,
                            coverPath,
                        )
                        result.success(null)
                    }
                    "requestAudioPermission" -> {
                        handleRequestAudioPermission(result)
                    }
                    "discoverAudioFolders" -> {
                        result.success(discoverAudioFolders())
                    }
                    "resolveDirectoryUri" -> {
                        val raw = call.argument<String>("uri")
                        result.success(resolveDirectoryPath(raw))
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun requiredAudioPermission(): String? {
        return when {
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU ->
                Manifest.permission.READ_MEDIA_AUDIO
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.M ->
                Manifest.permission.READ_EXTERNAL_STORAGE
            else -> null
        }
    }

    private fun hasAudioPermission(): Boolean {
        val perm = requiredAudioPermission() ?: return true
        return checkSelfPermission(perm) == PackageManager.PERMISSION_GRANTED
    }

    private fun handleRequestAudioPermission(result: MethodChannel.Result) {
        if (hasAudioPermission()) {
            result.success(true)
            return
        }
        val perm = requiredAudioPermission()
        if (perm == null) {
            result.success(true)
            return
        }
        pendingPermissionResult?.success(false)
        pendingPermissionResult = result
        requestPermissions(arrayOf(perm), REQ_AUDIO_PERMISSION)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_AUDIO_PERMISSION) {
            val granted = grantResults.isNotEmpty() &&
                grantResults[0] == PackageManager.PERMISSION_GRANTED
            val cb = pendingPermissionResult
            pendingPermissionResult = null
            cb?.success(granted || hasAudioPermission())
        }
    }

    private fun discoverAudioFolders(): List<String> {
        val primaryRoot = Environment.getExternalStorageDirectory().absolutePath
        val primaryNormalized = primaryRoot.trimEnd('/')
        val candidates = LinkedHashSet<String>()

        if (hasAudioPermission()) {
            val projection = arrayOf(MediaStore.Audio.Media.DATA)
            try {
                contentResolver.query(
                    MediaStore.Audio.Media.EXTERNAL_CONTENT_URI,
                    projection,
                    null,
                    null,
                    null,
                )?.use { cursor ->
                    val dataCol = cursor.getColumnIndex(MediaStore.Audio.Media.DATA)
                    if (dataCol >= 0) {
                        while (cursor.moveToNext()) {
                            val filePath = cursor.getString(dataCol) ?: continue
                            val parent = File(filePath).parentFile ?: continue
                            val parentPath = parent.absolutePath.trimEnd('/')
                            if (parentPath.isNotEmpty() &&
                                parentPath != primaryNormalized &&
                                !parentPath.startsWith("/storage/emulated/0/Android/") &&
                                parent.exists() &&
                                parent.isDirectory &&
                                parent.canRead()
                            ) {
                                candidates.add(parentPath)
                            }
                        }
                    }
                }
            } catch (_: Throwable) {
                // Fall back to standard Music directory check below.
            }
        }

        val stdMusic = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_MUSIC)
        if (stdMusic != null &&
            stdMusic.exists() &&
            stdMusic.isDirectory &&
            stdMusic.canRead() &&
            (candidates.isEmpty() || stdMusic.listFiles()?.isNotEmpty() == true)
        ) {
            candidates.add(stdMusic.absolutePath.trimEnd('/'))
        }

        // Collapse child folders when a more general readable parent folder (e.g. /Music) exists.
        val sorted = candidates.sortedBy { it.length }
        val collapsed = ArrayList<String>()
        for (dir in sorted) {
            val covered = collapsed.any { parent ->
                dir == parent || dir.startsWith("$parent/")
            }
            if (!covered) {
                collapsed.add(dir)
            }
        }
        return collapsed
    }

    private fun resolveDirectoryPath(raw: String?): String? {
        if (raw.isNullOrBlank()) return null
        val direct = File(raw)
        if (direct.exists() && direct.isDirectory) {
            return direct.absolutePath
        }
        return try {
            val uri = Uri.parse(raw)
            if (uri.scheme == "file") {
                return uri.path
            }
            var docId: String? = null
            if (DocumentsContract.isTreeUri(uri)) {
                docId = DocumentsContract.getTreeDocumentId(uri)
            } else if (DocumentsContract.isDocumentUri(this, uri)) {
                docId = DocumentsContract.getDocumentId(uri)
            } else if (uri.path?.startsWith("/tree/") == true) {
                docId = uri.path!!.removePrefix("/tree/")
            }
            if (docId == null) return null

            val split = docId.split(":", limit = 2)
            val volume = split[0]
            val rel = if (split.size > 1) split[1].trimStart('/') else ""
            val root = if (volume.equals("primary", ignoreCase = true)) {
                Environment.getExternalStorageDirectory().absolutePath
            } else {
                "/storage/$volume"
            }
            val resolved = if (rel.isEmpty()) root else "$root/$rel"
            val f = File(resolved)
            if (f.exists() && f.isDirectory) f.absolutePath else resolved
        } catch (_: Throwable) {
            null
        }
    }
}
