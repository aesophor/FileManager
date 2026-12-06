package dev.aesophor.filemanager

import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors

/**
 * Channel for RAR / 7z archives (see [RarArchive]):
 * - list(path) → [{index, path, dir, size, mtime, encrypted, linkIndex}]
 * - extract(path, dest?, targets?: [{index, out}], opId) → null;
 *   progress arrives as "progress" calls {opId, done, total, file}
 * - create7z(path = new archive, sources, level, splitBytes?, opId) → [written files]
 * - create(path, sources, format, level, password?, splitBytes?, opId) → [written files] (any format)
 * - cancel(opId)
 * Errors carry RarArchive.ArchiveError codes.
 */
class ArchiveBridge(messenger: BinaryMessenger, cacheDir: File) {
    private val channel = MethodChannel(messenger, CHANNEL)
    private val executor = Executors.newCachedThreadPool()
    private val main = Handler(Looper.getMainLooper())
    private val cancelled: MutableSet<String> = ConcurrentHashMap.newKeySet()
    private val running: MutableSet<String> = ConcurrentHashMap.newKeySet()
    private val archives = RarArchive(AndroidLibArchive())

    init {
        // libarchive's 7z writer needs a temp file; the binding sets TMPDIR from
        // java.io.tmpdir, this makes sure it is the app's cache either way
        if (android.system.Os.getenv("TMPDIR").isNullOrEmpty()) {
            runCatching { android.system.Os.setenv("TMPDIR", cacheDir.path, true) }
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "cancel" -> {
                    // Only running operations: a late cancel mustn't linger in the set
                    call.argument<String>("opId")?.takeIf { it in running }?.let {
                        cancelled.add(it)
                        // Finished in between: don't leave it behind
                        if (it !in running) cancelled.remove(it)
                    }
                    result.success(null)
                }
                "list", "extract", "create7z", "create" -> {
                    val opId = call.argument<String>("opId")
                    opId?.let { running.add(it) } // before the cancel handler can see it
                    executor.execute {
                        val listener = object : RarArchive.Listener {
                            override fun isCancelled() = opId != null && cancelled.contains(opId)
                            override fun onProgress(done: Long, total: Long, file: String) {
                                if (opId == null) return
                                main.post {
                                    channel.invokeMethod(
                                        "progress",
                                        mapOf("opId" to opId, "done" to done, "total" to total, "file" to file),
                                    )
                                }
                            }
                        }
                        try {
                            val path = call.argument<String>("path")!!
                            val value: Any? = if (call.method == "create7z" || call.method == "create") {
                                archives.create(
                                    call.argument<List<String>>("sources")!!.map { File(it) },
                                    File(path),
                                    call.argument<String>("format") ?: "7z",
                                    call.argument<Int>("level") ?: 5,
                                    call.argument<String>("password"),
                                    call.argument<Number>("splitBytes")?.toLong(),
                                    listener,
                                ).map { it.path }
                            } else if (call.method == "list") {
                                archives.list(File(path), listener).map {
                                    mapOf(
                                        "index" to it.index,
                                        "path" to it.path,
                                        "dir" to it.isDir,
                                        "size" to it.size,
                                        "mtime" to it.mtime,
                                        "encrypted" to it.encrypted,
                                        "linkIndex" to it.linkIndex,
                                    )
                                }
                            } else {
                                val targets = call.argument<List<Map<String, Any>>>("targets")?.map {
                                    RarArchive.Target((it["index"] as Number).toInt(), File(it["out"] as String))
                                }
                                val dest = call.argument<String>("dest")?.let { File(it) }
                                require(targets != null || dest != null) { "dest or targets needed" }
                                archives.extract(File(path), dest, targets, listener)
                                null
                            }
                            main.post { result.success(value) }
                        } catch (e: RarArchive.ArchiveError) {
                            main.post { result.error(e.code, e.message, null) }
                        } catch (e: Throwable) {
                            // UnsatisfiedLinkError etc. included: report, don't crash the app
                            Log.w(LOG_TAG, "${call.method} failed", e)
                            main.post { result.error("ARCHIVE_ERROR", e.message ?: e.toString(), null) }
                        } finally {
                            opId?.let {
                                running.remove(it)
                                cancelled.remove(it)
                            }
                        }
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    companion object {
        const val CHANNEL = "dev.aesophor.filemanager/archive"
        private const val LOG_TAG = "ArchiveBridge"
    }
}
