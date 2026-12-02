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

    /** Dot files / folders, Android/data|obb, and the app's own recycle bin. */
    private fun hidden(path: String): Boolean {
        if (path.contains("/.")) return true
        if (path.contains("/Android/data/") || path.contains("/Android/obb/")) return true
        return false
    }
}
