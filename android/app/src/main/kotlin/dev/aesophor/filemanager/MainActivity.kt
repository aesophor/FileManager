package dev.aesophor.filemanager

import android.content.pm.PackageManager
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInstaller
import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.os.StatFs
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import android.provider.DocumentsContract
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import rikka.shizuku.Shizuku
import java.io.BufferedReader
import java.io.File
import java.io.FileOutputStream
import java.io.InputStreamReader
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.IntentFilter
import androidx.core.app.NotificationCompat
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.drawable.BitmapDrawable
import android.app.usage.StorageStatsManager
import android.app.AppOpsManager
import android.os.storage.StorageManager
import android.os.Process

class MainActivity : FlutterFragmentActivity() {
    /** Thrown when a SAF storage can't move documents (cloud apps): Dart then copies and deletes. */
    private class SafMoveUnsupported(message: String) : Exception(message)

    /** A SAF document's display name, or null. */
    private fun safNameOf(u: Uri): String? = try {
        contentResolver.query(u, arrayOf(DocumentsContract.Document.COLUMN_DISPLAY_NAME), null, null, null)
            ?.use { c -> if (c.moveToFirst()) c.getString(0) else null }
    } catch (_: Exception) {
        null
    }

    private val CHANNEL = "dev.aesophor.filemanager/root_shizuku"
    private val SHIZUKU_REQUEST_CODE = 10001
    private val executor = Executors.newCachedThreadPool()
    private var pendingPermissionResult: MethodChannel.Result? = null
    private var safPermissionResult: MethodChannel.Result? = null
    private val SAF_REQUEST_CODE = 10002

    private val ACTION_CANCEL_OPERATION = "dev.aesophor.filemanager.ACTION_CANCEL_OPERATION"
    private var notificationsChannel: MethodChannel? = null

    // Storage volumes (internal, SD cards, USB drives) and mount / unmount events
    private val STORAGE_CHANNEL = "dev.aesophor.filemanager/storage"
    private var storageChannel: MethodChannel? = null
    private var smbBridge: SmbBridge? = null

    private val mediaMountReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            storageChannel?.invokeMethod("storageVolumesChanged", intent?.action)
        }
    }

    // ACTION_MEDIA_* is only sent for user-visible volumes; USB drives mounted under
    // /mnt/media_rw aren't, so also watch every volume's state (API 30+)
    private var storageVolumeCallback: StorageManager.StorageVolumeCallback? = null

    /** Mounted volumes from StorageManager: path, label, primary / removable / USB. */
    private fun listStorageVolumes(): List<Map<String, Any?>> {
        val sm = getSystemService(StorageManager::class.java) ?: return emptyList()
        val out = mutableListOf<Map<String, Any?>>()
        for (vol in sm.storageVolumes) {
            val state = vol.state
            if (state != Environment.MEDIA_MOUNTED && state != Environment.MEDIA_MOUNTED_READ_ONLY) continue
            val path: String? = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                vol.directory?.absolutePath
            } else {
                try { vol.javaClass.getMethod("getPath").invoke(vol) as? String } catch (e: Exception) { null }
            }
            if (path == null) continue
            val description = vol.getDescription(this) ?: ""
            out.add(mapOf(
                "path" to path,
                "description" to description,
                "uuid" to vol.uuid,
                "isPrimary" to vol.isPrimary,
                "isRemovable" to vol.isRemovable,
                // The system labels public volumes "SD card" or "USB drive" (DiskInfo)
                "isUsb" to description.contains("USB", ignoreCase = true),
                "readOnly" to (state == Environment.MEDIA_MOUNTED_READ_ONLY)
            ))
        }
        return out
    }

    private val cancelReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == ACTION_CANCEL_OPERATION) {
                // Which operation: its notification id
                notificationsChannel?.invokeMethod("cancelOperationFromNotification", intent.getIntExtra("id", -1))
            }
        }
    }

    private val onRequestPermissionResultListener = Shizuku.OnRequestPermissionResultListener { requestCode, grantResult ->
        if (requestCode == SHIZUKU_REQUEST_CODE) {
            val granted = grantResult == PackageManager.PERMISSION_GRANTED
            pendingPermissionResult?.success(granted)
            pendingPermissionResult = null
        }
    }

    /// A file sent to File Manager (Open File, Save File), waiting for Dart
    /// to take it: {"mode": "open" | "save" | "self", "uris": [...]}. "self":
    /// a save from File Manager's own Share (stay in the app afterwards).
    /// Handled here rather than by a sharing plugin, which copied every file
    /// into the cache under its own name and never deleted the copies.
    @Volatile private var incoming: Map<String, Any>? = null

    private var incomingChannel: MethodChannel? = null

    /// Records [intent]'s files, if it sends any. True if it does.
    @Suppress("DEPRECATION")
    private fun noteIncoming(intent: Intent?): Boolean {
        if (intent == null) return false
        val action = intent.action
        if (action != Intent.ACTION_VIEW && action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return false
        val name = intent.component?.className ?: ""
        val save = name.endsWith(".SaveAs") || name.endsWith(".Save")
        // content:// URIs as they are, file:// as their path
        // (a file:// URI not encoded by its sender, e.g. "C# 100%.txt", decodes
        // to a path that doesn't exist: then the text as sent)
        fun asString(u: Any?): String? = (u as? Uri)?.let {
            if (it.scheme != "file") return@let it.toString()
            val decoded = it.path
            val raw = it.toString().removePrefix("file://")
            if (decoded != null && File(decoded).exists()) decoded else if (File(raw).exists()) raw else decoded
        }
        val uris = try {
            when (action) {
                Intent.ACTION_SEND -> listOfNotNull(asString(intent.getParcelableExtra<android.os.Parcelable>(Intent.EXTRA_STREAM)))
                Intent.ACTION_SEND_MULTIPLE ->
                    intent.getParcelableArrayListExtra<android.os.Parcelable>(Intent.EXTRA_STREAM)?.mapNotNull { asString(it) } ?: emptyList()
                else -> listOfNotNull(asString(intent.data))
            }
        } catch (e: Exception) {
            emptyList<String>() // a malformed extra: nothing to open or save rather than a crash
        }
        incoming = mapOf(
            "mode" to (if (!save) "open" else if (referrer?.host == packageName) "self" else "save"),
            "uris" to uris,
        )
        return true
    }

    override fun onNewIntent(intent: Intent) {
        // First: getReferrer() reads the current intent (who sent this one)
        setIntent(intent)
        if (noteIncoming(intent)) {
            // Not passed on to the plugins; Dart takes it with takeIncoming
            super.onNewIntent(Intent(Intent.ACTION_MAIN))
            incomingChannel?.invokeMethod("incoming", null)
            return
        }
        super.onNewIntent(intent)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        // A file that was already handled (the activity was recreated after the
        // process was killed in the background, or reopened from Recents):
        // don't open or save it again
        val restored = savedInstanceState != null ||
            (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        if (!restored) noteIncoming(intent)
        super.onCreate(savedInstanceState)
        try {
            Shizuku.addBinderReceivedListenerSticky {
                // Binder ready
            }
            Shizuku.addRequestPermissionResultListener(onRequestPermissionResultListener)
        } catch (e: Exception) {
            e.printStackTrace()
        }

        try {
            // System broadcasts: delivered even to a non-exported receiver
            val mediaFilter = IntentFilter().apply {
                addAction(Intent.ACTION_MEDIA_MOUNTED)
                addAction(Intent.ACTION_MEDIA_UNMOUNTED)
                addAction(Intent.ACTION_MEDIA_REMOVED)
                addAction(Intent.ACTION_MEDIA_BAD_REMOVAL)
                addAction(Intent.ACTION_MEDIA_EJECT)
                addDataScheme("file")
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(mediaMountReceiver, mediaFilter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(mediaMountReceiver, mediaFilter)
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                val cb = object : StorageManager.StorageVolumeCallback() {
                    override fun onStateChanged(volume: android.os.storage.StorageVolume) {
                        storageChannel?.invokeMethod("storageVolumesChanged", volume.state)
                    }
                }
                getSystemService(StorageManager::class.java)?.registerStorageVolumeCallback(mainExecutor, cb)
                storageVolumeCallback = cb
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }

        try {
            val filter = IntentFilter(ACTION_CANCEL_OPERATION)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                registerReceiver(cancelReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
            } else {
                registerReceiver(cancelReceiver, filter)
            }
        } catch (e: Exception) {
            e.printStackTrace()
        }
    }

    override fun onDestroy() {
        if (!isChangingConfigurations) {
            // The Dart side (and the hidden operations running in it) goes with this
            // activity: drop the background service and the operations' progress
            // notifications, which would otherwise stay "running" forever
            try {
                BackgroundWorkService.stop(this)
            } catch (_: Exception) {}
            BackgroundWorkService.clearProgressNotifications(this)
        }
        try {
            Shizuku.removeRequestPermissionResultListener(onRequestPermissionResultListener)
        } catch (e: Exception) {
            e.printStackTrace()
        }
        try {
            unregisterReceiver(cancelReceiver)
        } catch (e: Exception) {
            e.printStackTrace()
        }
        try {
            unregisterReceiver(mediaMountReceiver)
        } catch (e: Exception) {
            e.printStackTrace()
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                storageVolumeCallback?.let {
                    getSystemService(StorageManager::class.java)?.unregisterStorageVolumeCallback(it)
                }
            } catch (e: Exception) {
                e.printStackTrace()
            }
        }
        super.onDestroy()
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == SAF_REQUEST_CODE) {
            val result = safPermissionResult
            safPermissionResult = null
            if (resultCode == RESULT_OK && data != null) {
                val treeUri = data.data
                if (treeUri != null) {
                    try {
                        val takeFlags = Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        contentResolver.takePersistableUriPermission(treeUri, takeFlags)
                        
                        var name = "SAF Drive"
                        val docUri = DocumentsContract.buildDocumentUriUsingTree(treeUri, DocumentsContract.getTreeDocumentId(treeUri))
                        contentResolver.query(docUri, null, null, null, null)?.use { cursor ->
                            val nameIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                            if (nameIndex != -1 && cursor.moveToFirst()) {
                                name = cursor.getString(nameIndex)
                            }
                        }

                        result?.success(mapOf(
                            "uri" to treeUri.toString(),
                            "name" to name
                        ))
                    } catch (e: Exception) {
                        result?.error("PERMISSION_ERROR", e.message, null)
                    }
                } else {
                    result?.success(null)
                }
            } else {
                result?.success(null)
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        smbBridge = SmbBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        RecentsBridge(applicationContext, flutterEngine.dartExecutor.binaryMessenger)
        SecretsBridge(flutterEngine.dartExecutor.binaryMessenger)
        VaultBridge(flutterEngine.dartExecutor.binaryMessenger, this)
        ArchiveBridge(flutterEngine.dartExecutor.binaryMessenger, cacheDir)
        incomingChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.aesophor.filemanager/incoming").also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    // The file sent to File Manager, once (null if none)
                    "takeIncoming" -> {
                        result.success(incoming)
                        incoming = null
                    }
                    else -> result.notImplemented()
                }
            }
        }
        storageChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STORAGE_CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result ->
                when (call.method) {
                    "getStorageVolumes" -> {
                        try {
                            result.success(listStorageVolumes())
                        } catch (e: Exception) {
                            result.error("STORAGE_ERROR", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "checkStatus" -> {
                    executor.execute {
                        val isRootAvailable = checkRootAvailable()
                        var isShizukuAvailable = false
                        var shizukuPermissionGranted = false

                        try {
                            if (!Shizuku.pingBinder()) {
                                try {
                                    rikka.shizuku.ShizukuProvider.requestBinderForNonProviderProcess(this)
                                } catch (e: Throwable) {}
                            }
                            isShizukuAvailable = Shizuku.pingBinder()
                            if (isShizukuAvailable) {
                                shizukuPermissionGranted = Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED
                            }
                        } catch (e: Throwable) {
                            // Shizuku not installed or unavailable
                        }

                        val res = mapOf(
                            "isRootAvailable" to isRootAvailable,
                            "isShizukuAvailable" to isShizukuAvailable,
                            "shizukuPermissionGranted" to shizukuPermissionGranted
                        )
                        runOnUiThread { result.success(res) }
                    }
                }
                "getStorageSpace" -> {
                    val pathArg = call.argument<String>("path")
                    executor.execute {
                        try {
                            val path = pathArg ?: Environment.getExternalStorageDirectory().path
                            val stat = StatFs(path)
                            var totalBytes = stat.blockCountLong * stat.blockSizeLong
                            var availableBytes = stat.availableBlocksLong * stat.blockSizeLong
                            // Internal storage: Android's own figures for the whole device
                            // (e.g. exactly 256 GB with the OS), as in Settings > Storage;
                            // StatFs only sees the data partition
                            if (path.startsWith("/storage/emulated/") && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                                runCatching {
                                    val ssm = getSystemService(Context.STORAGE_STATS_SERVICE) as StorageStatsManager
                                    val t = ssm.getTotalBytes(StorageManager.UUID_DEFAULT)
                                    val f = ssm.getFreeBytes(StorageManager.UUID_DEFAULT)
                                    if (t > 0) {
                                        totalBytes = t
                                        availableBytes = f
                                    }
                                }
                            }
                            val usedBytes = totalBytes - availableBytes

                            val res = mapOf(
                                "totalBytes" to totalBytes,
                                "availableBytes" to availableBytes,
                                "usedBytes" to usedBytes
                            )
                            runOnUiThread { result.success(res) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("STORAGE_ERROR", e.message, null) }
                        }
                    }
                }
                "requestShizukuPermission" -> {
                    try {
                        if (!Shizuku.pingBinder()) {
                            try {
                                rikka.shizuku.ShizukuProvider.requestBinderForNonProviderProcess(this)
                            } catch (e: Throwable) {}
                        }
                        if (Shizuku.pingBinder()) {
                            if (Shizuku.checkSelfPermission() == PackageManager.PERMISSION_GRANTED) {
                                result.success(true)
                            } else {
                                pendingPermissionResult = result
                                Shizuku.requestPermission(SHIZUKU_REQUEST_CODE)
                            }
                        } else {
                            pendingPermissionResult = result
                            Shizuku.requestPermission(SHIZUKU_REQUEST_CODE)
                        }
                    } catch (e: Throwable) {
                        e.printStackTrace()
                        result.success(false)
                    }
                }
                "runCommand" -> {
                    val command = call.argument<String>("command") ?: ""
                    val useRoot = call.argument<Boolean>("useRoot") ?: false

                    executor.execute {
                        try {
                            val output = runShellCommand(command, useRoot)
                            runOnUiThread { result.success(output) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("EXEC_ERROR", e.message, null) }
                        }
                    }
                }
                // Shows over other apps too (after a save, File Manager goes to the back)
                "toast" -> {
                    android.widget.Toast.makeText(applicationContext, call.argument<String>("text") ?: "", android.widget.Toast.LENGTH_SHORT).show()
                    result.success(null)
                }
                "resolveContentUri" -> {
                    val uriString = call.argument<String>("uri") ?: ""
                    executor.execute {
                        try {
                            val uri = Uri.parse(uriString)
                            val contentResolver = applicationContext.contentResolver
                            
                            var fileName = "temp_file"
                            var mimeType = contentResolver.getType(uri) ?: ""
                            
                            contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                                val nameIndex = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                                if (nameIndex != -1 && cursor.moveToFirst()) {
                                    cursor.getString(nameIndex)?.takeIf { it.isNotEmpty() }?.let { fileName = it }
                                }
                            }

                            if (mimeType.isEmpty()) {
                                val ext = MimeTypeMap.getFileExtensionFromUrl(uriString)
                                if (ext != null) {
                                    mimeType = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: ""
                                }
                            }

                            // No name from the provider: "file", with the extension from the type
                            if (fileName == "temp_file") {
                                fileName = MimeTypeMap.getSingleton().getExtensionFromMimeType(mimeType)?.let { "file.$it" } ?: "file"
                            }

                            // In a folder of its own, under its own name (shown as the
                            // file's name in the viewer / editor)
                            val dir = File(applicationContext.cacheDir,
                                "incoming_" + System.currentTimeMillis() + "_" + (1000000..9999999).random())
                            dir.mkdirs()
                            val safeName = File(fileName).name.takeIf { it.isNotEmpty() && it != "." && it != ".." } ?: "file"
                            val tempFile = File(dir, safeName)
                            try {
                                contentResolver.openInputStream(uri)?.use { inputStream ->
                                    FileOutputStream(tempFile).use { outputStream ->
                                        inputStream.copyTo(outputStream)
                                    }
                                } ?: throw java.io.IOException("Could not open $uriString")
                            } catch (e: Exception) {
                                dir.deleteRecursively() // unreadable: don't leave the partial copy
                                throw e
                            }

                            val res = mapOf(
                                "success" to true,
                                "cachePath" to tempFile.absolutePath,
                                "fileName" to fileName,
                                "mimeType" to mimeType
                            )
                            runOnUiThread { result.success(res) }
                        } catch (e: Exception) {
                            e.printStackTrace()
                            runOnUiThread { result.error("RESOLVE_ERROR", e.message, null) }
                        }
                    }
                }
                "writeContentUri" -> {
                    val uriString = call.argument<String>("uri") ?: ""
                    val content = call.argument<String>("content") ?: ""
                    executor.execute {
                        try {
                            val uri = Uri.parse(uriString)
                            val contentResolver = applicationContext.contentResolver
                            
                            contentResolver.openOutputStream(uri, "w")?.use { outputStream ->
                                outputStream.write(content.toByteArray(Charsets.UTF_8))
                            }

                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            e.printStackTrace()
                            runOnUiThread { result.error("WRITE_ERROR", e.message, null) }
                        }
                    }
                }
                "getInstalledApps" -> {
                    val includeSystem = call.argument<Boolean>("includeSystem") ?: false
                    executor.execute {
                        try {
                            val apps = getInstalledApps(includeSystem)
                            runOnUiThread { result.success(apps) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("APP_LIST_ERROR", e.message, null) }
                        }
                    }
                }
                "getAppIcon" -> {
                    val packageName = call.argument<String>("packageName") ?: ""
                    executor.execute {
                        try {
                            val bytes = getAppIcon(packageName)
                            runOnUiThread { result.success(bytes) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("ICON_ERROR", e.message, null) }
                        }
                    }
                }
                "getApkIcon" -> {
                    val apkPath = call.argument<String>("apkPath") ?: ""
                    executor.execute {
                        try {
                            val bytes = getApkIcon(apkPath)
                            runOnUiThread { result.success(bytes) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("ICON_ERROR", e.message, null) }
                        }
                    }
                }
                "imageIntent" -> {
                    // File actions: "attach" (Use as), "edit", "view" (Open with). Used by the viewers and file menus.
                    // Resolve a MediaStore content:// URI so other apps can read the file.
                    val path = call.argument<String>("path") ?: ""
                    val kind = call.argument<String>("action") ?: "view"
                    val mime = call.argument<String>("mime") ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                        File(path).extension.lowercase()
                    ) ?: "*/*"
                    // Cached copy of a network file (app-private): our own FileProvider URI,
                    // writable, so an editor can save in place and the edit is uploaded
                    val cacheCopy = try { File(path).canonicalFile } catch (_: Exception) { File(path) }
                    val remoteCache = File(cacheDir, "remote_cache").canonicalPath + File.separator
                    val launch = launch@{ uri: Uri?, writable: Boolean ->
                        if (uri == null) {
                            result.error("NO_URI", "Could not resolve a content URI for $path", null)
                            return@launch
                        }
                        try {
                            val (action, title) = when (kind) {
                                "attach" -> Intent.ACTION_ATTACH_DATA to "Use as"
                                "edit" -> Intent.ACTION_EDIT to "Edit with"
                                else -> Intent.ACTION_VIEW to "Open with"
                            }
                            val intent = Intent(action).apply {
                                setDataAndType(uri, mime)
                                putExtra("mimeType", mime)
                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                if (kind == "edit" || (writable && kind == "view")) addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
                            }
                            val targetPkg = call.argument<String>("packageName")
                            val targetActivity = call.argument<String>("activityName")
                            if (kind == "view" && targetPkg != null && targetActivity != null) {
                                // App picked in File Manager's own Open with chooser
                                intent.setClassName(targetPkg, targetActivity)
                                startActivity(intent)
                            } else if (kind == "view") {
                                // Plain intent: Android's resolver offers "Just once / Always",
                                // so a default app can be set per file type
                                startActivity(intent)
                            } else {
                                startActivity(Intent.createChooser(intent, title))
                            }
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("INTENT_ERROR", e.message, null)
                        }
                    }
                    // A file of a picked folder on this phone (Termux): its own content
                    // URI, writable, so the app reads and saves it in place (no copy)
                    val safRoot = call.argument<String>("safRootUri")
                    val safDoc = call.argument<String>("safDocUri")
                    if (safRoot != null && safDoc != null) {
                        val uri = try {
                            DocumentsContract.buildDocumentUriUsingTree(
                                Uri.parse(safRoot), DocumentsContract.getDocumentId(Uri.parse(safDoc)))
                        } catch (_: Exception) { null }
                        launch(uri, true)
                    } else if (cacheCopy.path.startsWith(remoteCache)) {
                        val uri = try {
                            androidx.core.content.FileProvider.getUriForFile(this, "$packageName.cachefiles", cacheCopy)
                        } catch (_: Exception) { null }
                        launch(uri, true)
                    } else {
                        android.media.MediaScannerConnection.scanFile(this, arrayOf(path), arrayOf(mime)) { _, uri ->
                            runOnUiThread { launch(uri, false) }
                        }
                    }
                }
                "queryViewers" -> {
                    // Apps (other than File Manager) that can open a file of this type,
                    // for File Manager's own Open with chooser
                    val path = call.argument<String>("path") ?: ""
                    val mime = call.argument<String>("mime") ?: MimeTypeMap.getSingleton().getMimeTypeFromExtension(
                        File(path).extension.lowercase()
                    ) ?: "*/*"
                    val intent = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(Uri.parse("content://dev.aesophor.filemanager/probe"), mime)
                    }
                    // One row per app: some apps register several activities with the
                    // same name (e.g. Calendar x3); keep the first of each package+label.
                    val seen = HashSet<String>()
                    val out = packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
                        .filter { it.activityInfo.packageName != packageName }
                        .filter { seen.add(it.activityInfo.packageName + "|" + it.loadLabel(packageManager)) }
                        .map {
                            mapOf(
                                "packageName" to it.activityInfo.packageName,
                                "activityName" to it.activityInfo.name,
                                "label" to it.loadLabel(packageManager).toString()
                            )
                        }
                        .sortedBy { it["label"]?.lowercase() }
                    result.success(out)
                }
                "hasActivity" -> {
                    val pkg = call.argument<String>("packageName") ?: ""
                    val cls = call.argument<String>("activityName") ?: ""
                    val found = try {
                        packageManager.getActivityInfo(android.content.ComponentName(pkg, cls), 0)
                        true
                    } catch (e: PackageManager.NameNotFoundException) {
                        false
                    }
                    result.success(found)
                }
                "queryUrlViewers" -> {
                    // Apps that open a web link (a Google Docs file's page): Google
                    // Drive / Docs / Sheets / Slides, browsers
                    val url = call.argument<String>("url") ?: ""
                    val intent = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)
                    val seen = HashSet<String>()
                    val out = packageManager.queryIntentActivities(intent, PackageManager.MATCH_ALL)
                        .filter { it.activityInfo.packageName != packageName }
                        .filter { seen.add(it.activityInfo.packageName) }
                        .map {
                            mapOf(
                                "packageName" to it.activityInfo.packageName,
                                "activityName" to it.activityInfo.name,
                                "label" to it.loadLabel(packageManager).toString()
                            )
                        }
                        .sortedBy { it["label"]?.lowercase() }
                    result.success(out)
                }
                "openUrlWith" -> {
                    val url = call.argument<String>("url") ?: ""
                    try {
                        startActivity(
                            Intent(Intent.ACTION_VIEW, Uri.parse(url))
                                .addCategory(Intent.CATEGORY_BROWSABLE)
                                .setClassName(
                                    call.argument<String>("packageName") ?: "",
                                    call.argument<String>("activityName") ?: ""
                                )
                                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        )
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("LAUNCH_ERROR", e.message, null)
                    }
                }
                "launchApp" -> {
                    val packageName = call.argument<String>("packageName") ?: ""
                    executor.execute {
                        try {
                            val pm = packageManager
                            val intent = pm.getLaunchIntentForPackage(packageName)
                            if (intent != null) {
                                startActivity(intent)
                                runOnUiThread { result.success(true) }
                            } else {
                                runOnUiThread { result.error("LAUNCH_ERROR", "Launch intent not found", null) }
                            }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("LAUNCH_ERROR", e.message, null) }
                        }
                    }
                }
                "openAppDetails" -> {
                    val packageName = call.argument<String>("packageName") ?: ""
                    executor.execute {
                        try {
                            val intent = Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("DETAILS_ERROR", e.message, null) }
                        }
                    }
                }
                "uninstallApp" -> {
                    val packageName = call.argument<String>("packageName") ?: ""
                    executor.execute {
                        try {
                            val intent = Intent(Intent.ACTION_DELETE).apply {
                                data = Uri.parse("package:$packageName")
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("UNINSTALL_ERROR", e.message, null) }
                        }
                    }
                }
                "installSplitApks" -> {
                    val apkPaths = call.argument<List<String>>("apkPaths") ?: emptyList()
                    installSplitApks(apkPaths, result)
                }
                "checkUsageStatsPermission" -> {
                    val granted = isUsageStatsPermissionGranted()
                    result.success(granted)
                }
                "requestUsageStatsPermission" -> {
                    try {
                        val intent = Intent(android.provider.Settings.ACTION_USAGE_ACCESS_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("PERMISSION_ERROR", e.message, null)
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.aesophor.filemanager/saf").setMethodCallHandler { call, result ->
            when (call.method) {
                "requestSafDirectory" -> {
                    safPermissionResult = result
                    try {
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                        startActivityForResult(intent, SAF_REQUEST_CODE)
                    } catch (e: Exception) {
                        safPermissionResult = null
                        result.error("ACTIVITY_NOT_FOUND", "No application found to handle folder selection: ${e.message}", null)
                    }
                }
                "listDirectory" -> {
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    val pathUriStr = call.argument<String>("pathUri") ?: ""
                    executor.execute {
                        try {
                            val rootUri = Uri.parse(rootUriStr)
                            val targetDocId = if (pathUriStr.isNotEmpty()) {
                                DocumentsContract.getDocumentId(Uri.parse(pathUriStr))
                            } else {
                                DocumentsContract.getTreeDocumentId(rootUri)
                            }
                            
                            val childrenUri = DocumentsContract.buildChildDocumentsUriUsingTree(rootUri, targetDocId)
                            val resultList = mutableListOf<Map<String, Any>>()
                            
                            contentResolver.query(childrenUri, null, null, null, null)?.use { cursor ->
                                val idIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DOCUMENT_ID)
                                val nameIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_DISPLAY_NAME)
                                val mimeIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_MIME_TYPE)
                                val sizeIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_SIZE)
                                val dateIndex = cursor.getColumnIndex(DocumentsContract.Document.COLUMN_LAST_MODIFIED)
                                
                                while (cursor.moveToNext()) {
                                    val childDocId = if (idIndex != -1) cursor.getString(idIndex) else ""
                                    val childName = (if (nameIndex != -1) cursor.getString(nameIndex) else null) ?: continue
                                    val mimeType = if (mimeIndex != -1) cursor.getString(mimeIndex) else ""
                                    val size = if (sizeIndex != -1) cursor.getLong(sizeIndex) else 0L
                                    val modified = if (dateIndex != -1) cursor.getLong(dateIndex) else 0L
                                    
                                    val childUri = DocumentsContract.buildDocumentUriUsingTree(rootUri, childDocId)
                                    val isDir = mimeType == DocumentsContract.Document.MIME_TYPE_DIR
                                    
                                    resultList.add(mapOf(
                                        "name" to childName,
                                        "path" to childUri.toString(),
                                        "isDirectory" to isDir,
                                        "size" to size,
                                        "modified" to modified
                                    ))
                                }
                            }
                            runOnUiThread { result.success(resultList) }
                        } catch (e: Exception) {
                            e.printStackTrace()
                            runOnUiThread { result.error("LIST_ERROR", e.message, null) }
                        }
                    }
                }
                "createDirectory" -> {
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    val parentUriStr = call.argument<String>("parentUri") ?: ""
                    val name = call.argument<String>("name") ?: "New Folder"
                    executor.execute {
                        try {
                            val rootUri = Uri.parse(rootUriStr)
                            val parentDocId = if (parentUriStr.isNotEmpty()) {
                                DocumentsContract.getDocumentId(Uri.parse(parentUriStr))
                            } else {
                                DocumentsContract.getTreeDocumentId(rootUri)
                            }
                            val parentUri = DocumentsContract.buildDocumentUriUsingTree(rootUri, parentDocId)
                            // Null before Android 10 instead of an exception
                            val newUri = DocumentsContract.createDocument(
                                contentResolver,
                                parentUri,
                                DocumentsContract.Document.MIME_TYPE_DIR,
                                name
                            ) ?: throw IllegalStateException("The storage didn't create the folder")
                            // The storage may change the name (":" -> "_", a taken name -> "name (1)")
                            val made = mapOf("uri" to newUri.toString(), "name" to (safNameOf(newUri) ?: name))
                            runOnUiThread { result.success(made) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("CREATE_ERROR", e.message, null) }
                        }
                    }
                }
                "delete" -> {
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    val uriStr = call.argument<String>("uri") ?: ""
                    executor.execute {
                        try {
                            val rootUri = Uri.parse(rootUriStr)
                            val docId = DocumentsContract.getDocumentId(Uri.parse(uriStr))
                            val docUri = DocumentsContract.buildDocumentUriUsingTree(rootUri, docId)
                            val deleted = DocumentsContract.deleteDocument(contentResolver, docUri)
                            if (deleted) {
                                runOnUiThread { result.success(true) }
                            } else {
                                runOnUiThread { result.error("DELETE_ERROR", "The storage refused to delete it", null) }
                            }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("DELETE_ERROR", e.message, null) }
                        }
                    }
                }
                "overwriteDocument" -> {
                    // Replace in a picked folder: the old file's contents are written
                    // over in place ("wt"), then the finished copy beside it goes. No
                    // delete + rename (many apps' storage, e.g. Termux, can't rename):
                    // a failure leaves the copy with all the new data
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    val srcStr = call.argument<String>("srcUri") ?: ""
                    val destStr = call.argument<String>("destUri") ?: ""
                    executor.execute {
                        try {
                            val root = Uri.parse(rootUriStr)
                            fun doc(s: String) = DocumentsContract.buildDocumentUriUsingTree(root, DocumentsContract.getDocumentId(Uri.parse(s)))
                            val src = doc(srcStr)
                            val dest = doc(destStr)
                            // (Size from the descriptor read, as in downloadFile: a copy cut
                            // short keeps the copy, which then holds the only full data)
                            val afd = contentResolver.openAssetFileDescriptor(src, "r")
                                ?: throw IllegalStateException("Could not read the copy")
                            val expected = if (afd.length >= 0) afd.length else afd.parcelFileDescriptor.statSize
                            val copied = afd.createInputStream().use { input ->
                                (contentResolver.openOutputStream(dest, "wt") ?: throw IllegalStateException("Could not open the file for writing")).use { output ->
                                    input.copyTo(output)
                                }
                            }
                            if (expected > 0 && copied < expected) {
                                throw IllegalStateException("wrote $copied of $expected bytes")
                            }
                            // Replaced. The copy that couldn't be removed only stays
                            // beside it (false), the replace still counts as done
                            val removed = try {
                                DocumentsContract.deleteDocument(contentResolver, src)
                            } catch (_: Exception) { false }
                            runOnUiThread { result.success(removed) }
                        } catch (e: Throwable) {
                            runOnUiThread { result.error("OVERWRITE_ERROR", e.message, null) }
                        }
                    }
                }
                "readBytes" -> {
                    // A file of a picked folder on this phone, read in place (no copy):
                    // the built-in text editor and image viewer
                    // [max]: read at most that many bytes (the start of the file:
                    // telling text from binary); [limit]: refuse a larger file (it'd be
                    // held in memory whole)
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    val uriStr = call.argument<String>("uri") ?: ""
                    val max = call.argument<Int>("max")
                    val limit = (call.argument<Number>("limit") ?: 64L * 1024 * 1024).toLong()
                    executor.execute {
                        try {
                            val docUri = DocumentsContract.buildDocumentUriUsingTree(
                                Uri.parse(rootUriStr), DocumentsContract.getDocumentId(Uri.parse(uriStr)))
                            var size = -1L
                            if (max == null) {
                                size = try {
                                    contentResolver.openFileDescriptor(docUri, "r")?.use { it.statSize } ?: -1L
                                } catch (_: Exception) { -1L }
                                if (size > limit) throw IllegalStateException("The file is too large to open here (${size / (1024 * 1024)} MB)")
                            }
                            val bytes = (contentResolver.openInputStream(docUri) ?: throw IllegalStateException("Could not open the file")).use { input ->
                                if (max != null) {
                                    val buf = ByteArray(max)
                                    var n = 0
                                    while (n < max) {
                                        val r = input.read(buf, n, max - n)
                                        if (r < 0) break
                                        n += r
                                    }
                                    buf.copyOf(n)
                                } else if (size >= 0) {
                                    // Size known: read into one array of that size (a
                                    // growing buffer would hold up to 3x the file)
                                    val buf = ByteArray(size.toInt())
                                    var n = 0
                                    while (n < buf.size) {
                                        val r = input.read(buf, n, buf.size - n)
                                        if (r < 0) break
                                        n += r
                                    }
                                    if (n < buf.size) buf.copyOf(n)
                                    else {
                                        val next = input.read()
                                        if (next < 0) buf
                                        else {
                                            // Longer than its stated size (a log being written, a
                                            // provider that says 0): the rest too, up to the limit
                                            val out = java.io.ByteArrayOutputStream(buf.size + 64 * 1024)
                                            out.write(buf)
                                            out.write(next)
                                            val more = ByteArray(64 * 1024)
                                            while (true) {
                                                val r = input.read(more)
                                                if (r < 0) break
                                                out.write(more, 0, r)
                                                if (out.size() > limit) throw IllegalStateException("The file is too large to open here")
                                            }
                                            out.toByteArray()
                                        }
                                    }
                                } else {
                                    // (Size unknown to the provider: stop past the limit)
                                    val out = java.io.ByteArrayOutputStream()
                                    val buf = ByteArray(64 * 1024)
                                    while (true) {
                                        val r = input.read(buf)
                                        if (r < 0) break
                                        out.write(buf, 0, r)
                                        if (out.size() > limit) throw IllegalStateException("The file is too large to open here")
                                    }
                                    out.toByteArray()
                                }
                            }
                            runOnUiThread { result.success(bytes) }
                        } catch (e: Throwable) {
                            runOnUiThread { result.error("READ_ERROR", e.message, null) }
                        }
                    }
                }
                "writeBytes" -> {
                    // Saves over that file in place ("wt": truncated first)
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    val uriStr = call.argument<String>("uri") ?: ""
                    val bytes = call.argument<ByteArray>("bytes") ?: ByteArray(0)
                    executor.execute {
                        try {
                            val docUri = DocumentsContract.buildDocumentUriUsingTree(
                                Uri.parse(rootUriStr), DocumentsContract.getDocumentId(Uri.parse(uriStr)))
                            contentResolver.openOutputStream(docUri, "wt")?.use { it.write(bytes) }
                                ?: throw IllegalStateException("Could not open the file for writing")
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("WRITE_ERROR", e.message, null) }
                        }
                    }
                }
                "downloadFile" -> {
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    val uriStr = call.argument<String>("uri") ?: ""
                    val localPath = call.argument<String>("localPath") ?: ""
                    executor.execute {
                        try {
                            val rootUri = Uri.parse(rootUriStr)
                            val docId = DocumentsContract.getDocumentId(Uri.parse(uriStr))
                            val docUri = DocumentsContract.buildDocumentUriUsingTree(rootUri, docId)
                            
                            val file = File(localPath)
                            file.parentFile?.mkdirs()
                            
                            // One descriptor: its size (when the storage knows it) taken before
                            // reading, then read from it. No descriptor: an error, never "done"
                            // with nothing written. Fewer bytes than that size: cut short (the
                            // app's storage stopped midway); more (still being written): fine
                            val afd = contentResolver.openAssetFileDescriptor(docUri, "r")
                                ?: throw IllegalStateException("Could not read the file")
                            val expected = if (afd.length >= 0) afd.length else afd.parcelFileDescriptor.statSize
                            val copied = afd.createInputStream().use { inputStream ->
                                FileOutputStream(file).use { outputStream ->
                                    inputStream.copyTo(outputStream)
                                }
                            }
                            if (expected > 0 && copied < expected) {
                                throw IllegalStateException("Copied $copied of $expected bytes")
                            }
                            runOnUiThread { result.success(true) }
                        } catch (e: Exception) {
                            // (Nothing half-written left behind)
                            try { File(localPath).delete() } catch (_: Exception) {}
                            runOnUiThread { result.error("DOWNLOAD_ERROR", e.message, null) }
                        }
                    }
                }
                "providerLabel" -> {
                    // Name of the app behind a picked folder's provider ("Termux"),
                    // for its storage card; null if unknown
                    val authority = call.argument<String>("authority") ?: ""
                    val label = try {
                        packageManager.resolveContentProvider(authority, 0)?.applicationInfo?.loadLabel(packageManager)?.toString()
                    } catch (_: Exception) { null }
                    result.success(label)
                }
                "releasePermission" -> {
                    // Unmounted: give back the persisted access to the picked folder
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    try {
                        contentResolver.releasePersistableUriPermission(
                            Uri.parse(rootUriStr),
                            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION
                        )
                    } catch (_: Exception) {}
                    result.success(true)
                }
                "rename" -> {
                    // Rename and / or move a document inside the picked tree.
                    // Parents are document URIs, "" for the picked folder itself.
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    val uriStr = call.argument<String>("uri") ?: ""
                    val oldParentStr = call.argument<String>("oldParentUri") ?: ""
                    val newParentStr = call.argument<String>("newParentUri") ?: ""
                    val newName = call.argument<String>("newName") ?: ""
                    executor.execute {
                        try {
                            val rootUri = Uri.parse(rootUriStr)
                            fun docUri(s: String) = DocumentsContract.buildDocumentUriUsingTree(
                                rootUri,
                                if (s.isNotEmpty()) DocumentsContract.getDocumentId(Uri.parse(s))
                                else DocumentsContract.getTreeDocumentId(rootUri)
                            )
                            fun renameTo(u: Uri, name: String) = DocumentsContract.renameDocument(contentResolver, u, name)
                                ?: throw IllegalStateException("This storage can't rename files")
                            // A name nothing else uses: a step for moves (the target folder may
                            // have the old name) and case-only renames (storage that ignores case
                            // would otherwise answer with "name (1)")
                            fun tempName() = ".fm-${System.nanoTime()}"

                            var current = docUri(uriStr)
                            val oldName = safNameOf(current)
                            val oldParent = docUri(oldParentStr)
                            val newParent = docUri(newParentStr)
                            var moved = false
                            if (oldParentStr != newParentStr) {
                                if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) {
                                    throw SafMoveUnsupported("Moving needs Android 7 or newer")
                                }
                                val renamedFirst = newName.isNotEmpty() && newName != oldName
                                if (renamedFirst) current = renameTo(current, tempName())
                                try {
                                    current = DocumentsContract.moveDocument(contentResolver, current, oldParent, newParent)
                                        ?: throw SafMoveUnsupported("This storage can't move files")
                                    moved = true
                                } catch (e: Exception) {
                                    // Put the old name back before reporting it
                                    if (renamedFirst && oldName != null) {
                                        try {
                                            renameTo(current, oldName)
                                        } catch (_: Exception) {
                                            // Not a plain "can't move": copy + delete would fail too
                                            throw IllegalStateException(
                                                "${e.message}; the item was left as \"${safNameOf(current)}\""
                                            )
                                        }
                                    }
                                    throw if (e is UnsupportedOperationException) SafMoveUnsupported(e.message ?: "This storage can't move files") else e
                                }
                            } else if (newName.equals(oldName, ignoreCase = true) && newName != oldName) {
                                current = renameTo(current, tempName())
                            }
                            if (newName.isNotEmpty() && newName != safNameOf(current)) {
                                try {
                                    current = renameTo(current, newName)
                                } catch (e: Exception) {
                                    // Undo: back to the old folder and the old name, so nothing is
                                    // left moved, or hidden under the temp name
                                    var undone = false
                                    try {
                                        if (moved) {
                                            // Null (before Android 10) means it didn't move back
                                            current = DocumentsContract.moveDocument(contentResolver, current, newParent, oldParent)
                                                ?: throw IllegalStateException("move back failed")
                                        }
                                        if (oldName != null && safNameOf(current) != oldName) current = renameTo(current, oldName)
                                        undone = true
                                    } catch (_: Exception) {}
                                    throw if (undone) e else IllegalStateException(
                                        "${e.message}; the item was left as \"${safNameOf(current)}\""
                                    )
                                }
                            }
                            val done = mapOf("uri" to current.toString(), "name" to (safNameOf(current) ?: newName))
                            runOnUiThread { result.success(done) }
                        } catch (e: SafMoveUnsupported) {
                            runOnUiThread { result.error("MOVE_UNSUPPORTED", e.message, null) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("RENAME_ERROR", e.message, null) }
                        }
                    }
                }
                "uploadFile" -> {
                    val rootUriStr = call.argument<String>("rootUri") ?: ""
                    val parentUriStr = call.argument<String>("parentUri") ?: ""
                    val localPath = call.argument<String>("localPath") ?: ""
                    val fileName = call.argument<String>("fileName") ?: "file"
                    val existingStr = call.argument<String>("existingUri") ?: ""
                    executor.execute {
                        try {
                            val rootUri = Uri.parse(rootUriStr)
                            fun copyInto(target: Uri, mode: String) {
                                val out = contentResolver.openOutputStream(target, mode)
                                    ?: throw IllegalStateException("The storage didn't open the file for writing")
                                out.use { o -> File(localPath).inputStream().use { it.copyTo(o) } }
                            }
                            if (existingStr.isNotEmpty()) {
                                // Replace an existing file's content in place (truncated first, like
                                // an overwrite on the other protocols); it stays the same document.
                                // Some storage apps refuse "wt": plain "w" then.
                                val target = DocumentsContract.buildDocumentUriUsingTree(
                                    rootUri, DocumentsContract.getDocumentId(Uri.parse(existingStr))
                                )
                                try {
                                    copyInto(target, "wt")
                                } catch (e: Exception) {
                                    // Mode "wt" refused (some storage apps): write through a
                                    // read-write descriptor and cut off what's left of the old
                                    // content, since "w" alone doesn't always truncate
                                    val pfd = contentResolver.openFileDescriptor(target, "rw")
                                    if (pfd != null) {
                                        pfd.use { fd ->
                                            FileOutputStream(fd.fileDescriptor).use { o ->
                                                File(localPath).inputStream().use { it.copyTo(o) }
                                                o.channel.truncate(o.channel.position())
                                            }
                                        }
                                    } else {
                                        copyInto(target, "w")
                                    }
                                }
                                val done = mapOf("uri" to target.toString(), "name" to (safNameOf(target) ?: fileName))
                                runOnUiThread { result.success(done) }
                                return@execute
                            }
                            val parentDocId = if (parentUriStr.isNotEmpty()) {
                                DocumentsContract.getDocumentId(Uri.parse(parentUriStr))
                            } else {
                                DocumentsContract.getTreeDocumentId(rootUri)
                            }
                            val parentUri = DocumentsContract.buildDocumentUriUsingTree(rootUri, parentDocId)

                            val ext = fileName.substringAfterLast(".", "")
                            val mimeType = if (ext.isNotEmpty()) {
                                MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext.lowercase()) ?: "application/octet-stream"
                            } else {
                                "application/octet-stream"
                            }

                            val docUri = DocumentsContract.createDocument(contentResolver, parentUri, mimeType, fileName)
                                ?: throw IllegalStateException("The storage didn't create the file")
                            try {
                                copyInto(docUri, "w")
                            } catch (e: Exception) {
                                // Don't leave a half-written file behind
                                try { DocumentsContract.deleteDocument(contentResolver, docUri) } catch (_: Exception) {}
                                throw e
                            }
                            val done = mapOf("uri" to docUri.toString(), "name" to (safNameOf(docUri) ?: fileName))
                            runOnUiThread { result.success(done) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("UPLOAD_ERROR", e.message, null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.aesophor.filemanager/gesture_exclusion").setMethodCallHandler { call, result ->
            if (call.method == "setSystemGestureExclusionRects") {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    val rectsArg = call.argument<List<Map<String, Int>>>("rects")
                    val exclusionRects = mutableListOf<android.graphics.Rect>()
                    if (rectsArg != null) {
                        for (r in rectsArg) {
                            val left = r["left"] ?: 0
                            val top = r["top"] ?: 0
                            val right = r["right"] ?: 0
                            val bottom = r["bottom"] ?: 0
                            exclusionRects.add(android.graphics.Rect(left, top, right, bottom))
                        }
                    }
                    runOnUiThread {
                        try {
                            window.decorView.systemGestureExclusionRects = exclusionRects
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("ERROR", e.message, null)
                        }
                    }
                } else {
                    result.success(false)
                }
            } else {
                result.notImplemented()
            }
        }

        // A new Dart side: nothing runs yet. Progress notifications still up are
        // from a process that was killed mid-operation (onDestroy never ran); the
        // service, from an activity recreated without its onDestroy clean-up
        try {
            BackgroundWorkService.stop(this)
        } catch (_: Exception) {}
        BackgroundWorkService.clearProgressNotifications(this)
        notificationsChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "dev.aesophor.filemanager/notifications")
        notificationsChannel?.setMethodCallHandler { call, result ->
            val notificationManager = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            val channelId = BackgroundWorkService.CHANNEL_ID
            BackgroundWorkService.ensureChannel(this@MainActivity)

            when (call.method) {
                // Exit with operations still running: keep the activity (and the
                // Dart side running them) alive in the background
                "moveTaskToBack" -> {
                    moveTaskToBack(true)
                    result.success(null)
                }
                "showProgressNotification" -> {
                    val id = call.argument<Int>("id") ?: 100
                    val title = call.argument<String>("title") ?: "Processing..."
                    val message = call.argument<String>("message") ?: ""
                    val progress = call.argument<Int>("progress") ?: 0
                    val max = call.argument<Int>("max") ?: 100
                    val indeterminate = call.argument<Boolean>("indeterminate") ?: false

                    var iconId = applicationContext.resources.getIdentifier("ic_launcher", "mipmap", packageName)
                    if (iconId == 0) {
                        iconId = android.R.drawable.ic_dialog_info
                    }

                    val cancelIntent = Intent(ACTION_CANCEL_OPERATION).apply {
                        setPackage(packageName)
                        putExtra("id", id)
                    }
                    val cancelPendingIntent = PendingIntent.getBroadcast(
                        this@MainActivity,
                        id,
                        cancelIntent,
                        PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
                    )

                    val openIntent = Intent(this@MainActivity, MainActivity::class.java).apply {
                        flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
                    }
                    val openPendingIntent = PendingIntent.getActivity(
                        this@MainActivity,
                        0,
                        openIntent,
                        PendingIntent.FLAG_UPDATE_CURRENT or if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0
                    )

                    val builder = NotificationCompat.Builder(this@MainActivity, channelId)
                        .setContentTitle(title)
                        .setContentText(message)
                        .setSmallIcon(iconId)
                        .setOngoing(progress < max)
                        .setAutoCancel(progress >= max)
                        .setContentIntent(openPendingIntent)

                    if (progress < max) {
                        // Under the background-work notification. Not the result: Android
                        // cancels a group's children with its summary, i.e. as soon as the
                        // service stops (the result / failure would vanish right away)
                        builder.setGroup(BackgroundWorkService.GROUP)
                        builder.addAction(android.R.drawable.ic_menu_view, "Open", openPendingIntent)
                        builder.addAction(android.R.drawable.ic_menu_close_clear_cancel, "Cancel", cancelPendingIntent)
                    }

                    if (indeterminate) {
                        builder.setProgress(0, 0, true)
                    } else {
                        builder.setProgress(max, progress, false)
                    }

                    notificationManager.notify(id, builder.build())
                    result.success(true)
                }
                "backgroundWork" -> {
                    // Hidden operations running: keep the process alive (0 = none left)
                    val count = call.argument<Int>("count") ?: 0
                    if (count > 0) BackgroundWorkService.start(this@MainActivity, count)
                    else BackgroundWorkService.stop(this@MainActivity)
                    result.success(true)
                }
                "cancelNotification" -> {
                    val id = call.argument<Int>("id") ?: 100
                    notificationManager.cancel(id)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun installSplitApks(apkPaths: List<String>, result: MethodChannel.Result) {
        executor.execute {
            try {
                val pm = packageManager
                val packageInstaller = pm.packageInstaller
                val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
                
                val sessionId = packageInstaller.createSession(params)
                val session = packageInstaller.openSession(sessionId)
                
                for (path in apkPaths) {
                    val file = File(path)
                    if (!file.exists()) continue
                    val name = file.name
                    val size = file.length()
                    
                    val out = session.openWrite(name, 0, size)
                    file.inputStream().use { input ->
                        input.copyTo(out)
                    }
                    session.fsync(out)
                    out.close()
                }
                
                // Create a status intent
                val intent = Intent("dev.aesophor.filemanager.INSTALL_STATUS")
                val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val pendingIntent = PendingIntent.getBroadcast(this, sessionId, intent, flags)
                
                session.commit(pendingIntent.intentSender)
                session.close()
                
                runOnUiThread { result.success(true) }
            } catch (e: Exception) {
                e.printStackTrace()
                runOnUiThread { result.error("INSTALL_ERROR", e.message, null) }
            }
        }
    }

    private fun getInstalledApps(includeSystem: Boolean): List<Map<String, Any>> {
        val pm = packageManager
        val apps = pm.getInstalledApplications(PackageManager.GET_META_DATA)
        val resultList = mutableListOf<Map<String, Any>>()
        
        val hasUsageStats = isUsageStatsPermissionGranted()
        var storageStatsManager: StorageStatsManager? = null
        var storageUuid: java.util.UUID? = null
        var user: android.os.UserHandle? = null

        if (hasUsageStats && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                storageStatsManager = getSystemService(Context.STORAGE_STATS_SERVICE) as? StorageStatsManager
                storageUuid = StorageManager.UUID_DEFAULT
                user = Process.myUserHandle()
            } catch (e: Exception) {}
        }

        for (appInfo in apps) {
            val isSystem = (appInfo.flags and ApplicationInfo.FLAG_SYSTEM) != 0
            if (!includeSystem && isSystem) {
                continue
            }
            
            val packageName = appInfo.packageName
            val apkFile = File(appInfo.sourceDir)
            val apkSize = if (apkFile.exists()) apkFile.length() else 0L
            
            var totalSize = apkSize
            if (storageStatsManager != null && storageUuid != null && user != null && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                try {
                    val stats = storageStatsManager.queryStatsForPackage(storageUuid, packageName, user)
                    // dataBytes already includes cacheBytes
                    totalSize = stats.appBytes + stats.dataBytes
                } catch (e: Exception) {}
            }
            
            val appName = appInfo.loadLabel(pm).toString()
            
            var versionName = ""
            var installTime = 0L
            try {
                val pkgInfo = pm.getPackageInfo(packageName, 0)
                versionName = pkgInfo.versionName ?: ""
                installTime = pkgInfo.firstInstallTime
            } catch (e: Exception) {}

            val splitDirs = appInfo.splitSourceDirs?.toList() ?: emptyList<String>()
            val appMap = mapOf(
                "name" to appName,
                "packageName" to packageName,
                "version" to versionName,
                "apkSize" to totalSize,
                "isSystem" to isSystem,
                "installTime" to installTime,
                "sourceDir" to appInfo.sourceDir,
                "splitSourceDirs" to splitDirs
            )
            resultList.add(appMap)
        }
        return resultList
    }

    private fun getAppIcon(packageName: String): ByteArray? {
        return try {
            val pm = packageManager
            val iconDrawable = pm.getApplicationIcon(packageName)
            val bitmap = when (iconDrawable) {
                is BitmapDrawable -> iconDrawable.bitmap
                else -> {
                    val width = iconDrawable.intrinsicWidth.coerceAtLeast(1)
                    val height = iconDrawable.intrinsicHeight.coerceAtLeast(1)
                    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                    val canvas = Canvas(bitmap)
                    iconDrawable.setBounds(0, 0, canvas.width, canvas.height)
                    iconDrawable.draw(canvas)
                    bitmap
                }
            }
            val stream = ByteArrayOutputStream()
            bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
            stream.toByteArray()
        } catch (e: Exception) {
            null
        }
    }

    private fun getApkIcon(apkPath: String): ByteArray? {
        val lowerPath = apkPath.lowercase()
        if (lowerPath.endsWith(".xapk") || lowerPath.endsWith(".apks") || lowerPath.endsWith(".apkm")) {
            return try {
                val zipFile = java.util.zip.ZipFile(apkPath)
                var iconBytes: ByteArray? = null
                
                // For XAPK, look for icon.png/icon.webp first
                if (lowerPath.endsWith(".xapk")) {
                    val entries = zipFile.entries()
                    while (entries.hasMoreElements()) {
                        val entry = entries.nextElement()
                        if (entry.name.equals("icon.png", ignoreCase = true) || 
                            entry.name.equals("icon.webp", ignoreCase = true)) {
                            val stream = zipFile.getInputStream(entry)
                            val outStream = ByteArrayOutputStream()
                            val buffer = ByteArray(1024)
                            var length: Int
                            while (stream.read(buffer).also { length = it } != -1) {
                                outStream.write(buffer, 0, length)
                            }
                            iconBytes = outStream.toByteArray()
                            stream.close()
                            break
                        }
                    }
                }
                
                // If icon is not found, extract base.apk or the first/largest apk
                if (iconBytes == null) {
                    var apkEntry: java.util.zip.ZipEntry? = null
                    val entries = zipFile.entries()
                    var maxApkSize = 0L
                    
                    while (entries.hasMoreElements()) {
                        val entry = entries.nextElement()
                        if (entry.name.endsWith(".apk", ignoreCase = true)) {
                            // base.apk is preferred, otherwise take largest apk
                            if (entry.name.equals("base.apk", ignoreCase = true) || 
                                entry.name.split("/").last().equals("base.apk", ignoreCase = true)) {
                                apkEntry = entry
                                break
                            } else if (entry.size > maxApkSize) {
                                apkEntry = entry
                                maxApkSize = entry.size
                            }
                        }
                    }
                    
                    if (apkEntry != null) {
                        val tempFile = java.io.File.createTempFile("temp_base", ".apk", cacheDir)
                        val stream = zipFile.getInputStream(apkEntry)
                        val outStream = java.io.FileOutputStream(tempFile)
                        val buffer = ByteArray(4096)
                        var length: Int
                        while (stream.read(buffer).also { length = it } != -1) {
                            outStream.write(buffer, 0, length)
                        }
                        outStream.close()
                        stream.close()
                        
                        iconBytes = getApkIconFromPath(tempFile.absolutePath)
                        tempFile.delete()
                    }
                }
                zipFile.close()
                iconBytes
            } catch (e: Exception) {
                null
            }
        }
        return getApkIconFromPath(apkPath)
    }

    private fun getApkIconFromPath(apkPath: String): ByteArray? {
        return try {
            val pm = packageManager
            val info = pm.getPackageArchiveInfo(apkPath, 0)
            if (info != null) {
                val appInfo = info.applicationInfo
                if (appInfo != null) {
                    appInfo.sourceDir = apkPath
                    appInfo.publicSourceDir = apkPath
                    val iconDrawable = appInfo.loadIcon(pm)
                    val bitmap = when (iconDrawable) {
                        is BitmapDrawable -> iconDrawable.bitmap
                        else -> {
                            val width = iconDrawable.intrinsicWidth.coerceAtLeast(1)
                            val height = iconDrawable.intrinsicHeight.coerceAtLeast(1)
                            val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                            val canvas = Canvas(bitmap)
                            iconDrawable.setBounds(0, 0, canvas.width, canvas.height)
                            iconDrawable.draw(canvas)
                            bitmap
                        }
                    }
                    val stream = ByteArrayOutputStream()
                    bitmap.compress(Bitmap.CompressFormat.PNG, 100, stream)
                    stream.toByteArray()
                } else {
                    null
                }
            } else {
                null
            }
        } catch (e: Exception) {
            null
        }
    }

    private fun isUsageStatsPermissionGranted(): Boolean {
        return try {
            val appOps = getSystemService(Context.APP_OPS_SERVICE) as AppOpsManager
            val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                appOps.unsafeCheckOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), packageName)
            } else {
                appOps.checkOpNoThrow(AppOpsManager.OPSTR_GET_USAGE_STATS, Process.myUid(), packageName)
            }
            mode == AppOpsManager.MODE_ALLOWED
        } catch (e: Exception) {
            false
        }
    }

    private fun checkRootAvailable(): Boolean {
        return try {
            val process = Runtime.getRuntime().exec(arrayOf("su", "-c", "id"))
            val exitCode = process.waitFor()
            exitCode == 0
        } catch (e: Exception) {
            false
        }
    }

    private fun runShellCommand(command: String, useRoot: Boolean): String {
        val process: java.lang.Process = if (useRoot) {
            Runtime.getRuntime().exec(arrayOf("su", "-c", command))
        } else {
            val method = Shizuku::class.java.getDeclaredMethod("newProcess", Array<String>::class.java, Array<String>::class.java, String::class.java)
            method.isAccessible = true
            method.invoke(null, arrayOf("sh", "-c", command), null, null) as java.lang.Process
        }

        val reader = BufferedReader(InputStreamReader(process.inputStream))
        val errReader = BufferedReader(InputStreamReader(process.errorStream))

        val output = StringBuilder()
        var line: String?
        while (reader.readLine().also { line = it } != null) {
            output.append(line).append("\n")
        }

        val errOutput = StringBuilder()
        while (errReader.readLine().also { line = it } != null) {
            errOutput.append(line).append("\n")
        }

        val exitCode = process.waitFor()
        if (exitCode != 0 && output.isEmpty() && errOutput.isNotEmpty()) {
            throw Exception(errOutput.toString().trim())
        }
        return output.toString()
    }
}
