package dev.aesophor.filemanager

import android.content.ContentResolver
import android.content.Context
import android.database.ContentObserver
import android.net.Uri
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * Recent files straight from MediaStore (the way Files by Google does it): one indexed
 * query instead of walking the storage, plus a ContentObserver so new / changed files
 * show up on Home within a second or two.
 */
class RecentsBridge(private val context: Context, messenger: BinaryMessenger) {
    private val main = Handler(Looper.getMainLooper())
    private val io = Executors.newSingleThreadExecutor()
    private val filesUri: Uri = MediaStore.Files.getContentUri("external")

    private var sink: EventChannel.EventSink? = null
    private val notify = Runnable { sink?.success(null) }
    private val observer = object : ContentObserver(main) {
        override fun onChange(selfChange: Boolean) {
            // Copies / downloads fire many changes in a row: report once they settle
            main.removeCallbacks(notify)
            main.postDelayed(notify, 800)
        }
    }

    init {
        MethodChannel(messenger, "dev.aesophor.filemanager/recents").setMethodCallHandler { call, result ->
            when (call.method) {
                "query" -> {
                    val limit = call.argument<Int>("limit") ?: 60
                    io.execute {
                        try {
                            val rows = query(limit)
                            main.post { result.success(rows) }
                        } catch (e: Exception) {
                            Log.w("RecentsBridge", "query failed", e)
                            main.post { result.error("RECENTS_ERROR", e.message, null) }
                        }
                    }
                }
                "byExtension" -> {
                    val exts = call.argument<List<String>>("extensions") ?: emptyList()
                    io.execute {
                        try {
                            val rows = byExtension(exts)
                            main.post { result.success(rows) }
                        } catch (e: Exception) {
                            Log.w("RecentsBridge", "byExtension failed", e)
                            main.post { result.error("RECENTS_ERROR", e.message, null) }
                        }
                    }
                }
                "storageBreakdown" -> {
                    val path = call.argument<String>("path") ?: "/storage/emulated/0"
                    val top = call.argument<Int>("top") ?: 20
                    io.execute {
                        try {
                            val r = storageBreakdown(path, top)
                            main.post { result.success(r) }
                        } catch (e: Exception) {
                            Log.w("RecentsBridge", "storageBreakdown failed", e)
                            main.post { result.error("RECENTS_ERROR", e.message, null) }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
        EventChannel(messenger, "dev.aesophor.filemanager/recents_changes").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                sink = events
                // Changes are announced per volume (external_primary, the SD card's id),
                // so watch the whole media authority
                context.contentResolver.registerContentObserver(MediaStore.AUTHORITY_URI, true, observer)
            }

            override fun onCancel(arguments: Any?) {
                context.contentResolver.unregisterContentObserver(observer)
                main.removeCallbacks(notify)
                sink = null
            }
        })
    }

    private fun query(limit: Int): List<Map<String, Any>> {
        val nowSec = System.currentTimeMillis() / 1000
        // path -> [size, modifiedMs, sortKeySec]
        val found = LinkedHashMap<String, Triple<Long, Long, Long>>()
        // Newest additions (new downloads, copies, screenshots) and newest edits;
        // date_modified in the future (bad mtimes from archives) is ignored
        for ((sortCol, extra) in listOf(
            MediaStore.MediaColumns.DATE_ADDED to "",
            MediaStore.MediaColumns.DATE_MODIFIED to " AND ${MediaStore.MediaColumns.DATE_MODIFIED} <= $nowSec",
        )) {
            val args = Bundle().apply {
                putString(
                    ContentResolver.QUERY_ARG_SQL_SELECTION,
                    "format != 12289$extra", // 0x3001 = folder
                )
                putString(ContentResolver.QUERY_ARG_SQL_SORT_ORDER, "$sortCol DESC")
                putInt(ContentResolver.QUERY_ARG_LIMIT, limit * 4)
                // Files pushed over adb stay pending forever; in-progress downloads
                // are pending too but named ".pending-…", so hidden() drops them
                putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
            }
            context.contentResolver.query(
                filesUri,
                arrayOf(
                    MediaStore.MediaColumns.DATA,
                    MediaStore.MediaColumns.SIZE,
                    MediaStore.MediaColumns.DATE_ADDED,
                    MediaStore.MediaColumns.DATE_MODIFIED,
                ),
                args,
                null,
            )?.use { c ->
                while (c.moveToNext()) {
                    val path = c.getString(0) ?: continue
                    if (found.containsKey(path) || hidden(path)) continue
                    val added = if (c.isNull(2)) 0L else c.getLong(2)
                    var modified = if (c.isNull(3)) 0L else c.getLong(3)
                    if (modified > nowSec) modified = 0L
                    found[path] = Triple(c.getLong(1), modified, maxOf(added, modified))
                }
            }
        }
        val out = ArrayList<Map<String, Any>>()
        for ((path, v) in found.entries.sortedByDescending { it.value.third }) {
            if (out.size >= limit) break
            val f = File(path)
            // Index rows can outlive the file (deleted over USB, moved by a root shell)
            if (!f.isFile) continue
            out.add(
                mapOf(
                    "path" to path,
                    "size" to f.length(),
                    "modified" to f.lastModified(),
                    "sortKey" to v.third * 1000,
                ),
            )
        }
        return out
    }

    /**
     * Paths of every indexed file whose name ends in one of [exts] ('.pdf', ...), on
     * all volumes. Replaces walking the whole storage for the Documents / Archives /
     * APKs categories. Pending rows are included: files pushed over adb stay pending.
     */
    private fun byExtension(exts: List<String>): List<String> {
        if (exts.isEmpty()) return emptyList()
        val where = exts.joinToString(" OR ") { "${MediaStore.MediaColumns.DISPLAY_NAME} LIKE ?" }
        val args = Bundle().apply {
            putString(ContentResolver.QUERY_ARG_SQL_SELECTION, "format != 12289 AND ($where)")
            putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, exts.map { "%$it" }.toTypedArray())
            putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
        }
        val out = ArrayList<String>()
        context.contentResolver.query(filesUri, arrayOf(MediaStore.MediaColumns.DATA), args, null)?.use { c ->
            while (c.moveToNext()) {
                // Stale rows (file removed behind the index's back) are dropped
                c.getString(0)?.let { if (File(it).isFile) out.add(it) }
            }
        }
        return out
    }

    /**
     * What fills the volume at [volumePath], from the MediaStore index in one pass
     * (instead of walking every file): bytes per category, the [top] largest
     * files, and the volume's total / free. Internal storage also gets app bytes
     * (APKs + app data, cache included) when Usage access is granted.
     */
    private fun storageBreakdown(volumePath: String, top: Int): Map<String, Any?> {
        val root = volumePath.trimEnd('/')
        val docExt = setOf(
            "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "csv", "odt", "ods", "odp",
            "rtf", "epub", "md", "json", "xml", "html", "htm", "log",
        )
        val archiveExt = setOf("zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst", "lz4")
        var images = 0L; var videos = 0L; var audio = 0L; var docs = 0L
        var archives = 0L; var apks = 0L; var otherFiles = 0L; var fileCount = 0L
        // Smallest of the current top-N first, so it's the one replaced. Keeps a
        // few extra: index rows can outlive their file and are dropped below.
        val keep = top + 10
        val largest = java.util.PriorityQueue<Triple<String, Long, Long>>(keep + 1, compareBy { it.second })
        // LIKE treats '_' and '%' as wildcards: escape them in the volume path
        val likeRoot = root.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")

        val args = Bundle().apply {
            putString(
                ContentResolver.QUERY_ARG_SQL_SELECTION,
                "format != 12289 AND ${MediaStore.MediaColumns.DATA} LIKE ? ESCAPE '\\'",
            )
            putStringArray(ContentResolver.QUERY_ARG_SQL_SELECTION_ARGS, arrayOf("$likeRoot/%"))
            putInt(MediaStore.QUERY_ARG_MATCH_PENDING, MediaStore.MATCH_INCLUDE)
        }
        context.contentResolver.query(
            filesUri,
            arrayOf(
                MediaStore.MediaColumns.DATA,
                MediaStore.MediaColumns.SIZE,
                MediaStore.Files.FileColumns.MEDIA_TYPE,
                MediaStore.MediaColumns.DATE_MODIFIED,
            ),
            args,
            null,
        )?.use { c ->
            while (c.moveToNext()) {
                val path = c.getString(0) ?: continue
                val size = if (c.isNull(1)) 0L else c.getLong(1)
                if (size <= 0) continue
                fileCount++
                when (c.getInt(2)) {
                    MediaStore.Files.FileColumns.MEDIA_TYPE_IMAGE -> images += size
                    MediaStore.Files.FileColumns.MEDIA_TYPE_VIDEO -> videos += size
                    MediaStore.Files.FileColumns.MEDIA_TYPE_AUDIO -> audio += size
                    else -> {
                        val ext = path.substringAfterLast('.', "").lowercase()
                        when {
                            ext == "apk" -> apks += size
                            ext in archiveExt -> archives += size
                            ext in docExt -> docs += size
                            else -> otherFiles += size
                        }
                    }
                }
                if (!hidden(path)) {
                    if (largest.size < keep) {
                        largest.add(Triple(path, size, c.getLong(3) * 1000))
                    } else if (size > largest.peek()!!.second) {
                        largest.poll()
                        largest.add(Triple(path, size, c.getLong(3) * 1000))
                    }
                }
            }
        }

        // Totals: StorageStatsManager for internal storage (the device's real size,
        // e.g. 256 GB rather than the data partition), StatFs for other volumes
        val internal = root == "/storage/emulated/0" || root.startsWith("/storage/emulated/")
        var total = 0L
        var free = 0L
        var appBytes: Long? = null
        val ssm = context.getSystemService(android.content.Context.STORAGE_STATS_SERVICE)
            as? android.app.usage.StorageStatsManager
        if (internal && ssm != null) {
            runCatching {
                total = ssm.getTotalBytes(android.os.storage.StorageManager.UUID_DEFAULT)
                free = ssm.getFreeBytes(android.os.storage.StorageManager.UUID_DEFAULT)
            }
            // Needs Usage access; otherwise null and the screen says so
            appBytes = runCatching {
                val st = ssm.queryStatsForUser(
                    android.os.storage.StorageManager.UUID_DEFAULT,
                    android.os.Process.myUserHandle(),
                )
                st.appBytes + st.dataBytes // dataBytes already includes cacheBytes
            }.getOrNull()
        }
        if (total <= 0) {
            runCatching {
                val fs = android.os.StatFs(root)
                total = fs.totalBytes
                free = fs.availableBytes
            }
        }

        return mapOf(
            "total" to total,
            "free" to free,
            "apps" to appBytes,
            "images" to images,
            "videos" to videos,
            "audio" to audio,
            "documents" to docs,
            "archives" to archives,
            "apks" to apks,
            "otherFiles" to otherFiles,
            "fileCount" to fileCount,
            "largest" to largest.sortedByDescending { it.second }
                .filter { File(it.first).isFile }
                .take(top)
                .map { mapOf("path" to it.first, "size" to it.second, "modified" to it.third) },
        )
    }

    /** Dot files / folders, Android/data|obb, and the app's own recycle bin. */
    private fun hidden(path: String): Boolean {
        if (path.contains("/.")) return true
        if (path.contains("/Android/data/") || path.contains("/Android/obb/")) return true
        return false
    }
}
