package dev.aesophor.filemanager

import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException

/**
 * The few libarchive calls [RarArchive] needs. Implemented with the Android
 * libarchive binding in the app (AndroidLibArchive.kt) and with the system
 * libarchive in desktop tests. Pointers are libarchive's `struct archive *` and
 * `struct archive_entry *`.
 */
interface LibArchiveApi {
    /** Opens [volumes] as one stream (multi-part archives). Throws IOException. */
    fun open(volumes: List<File>): Long

    /** Next entry, 0 at the end. Throws IOException with libarchive's message. */
    fun nextHeader(archive: Long): Long

    /** Fills [buffer] from offset 0; bytes read, 0 at the end of the entry. */
    fun readData(archive: Long, buffer: ByteArray): Int

    /** Archive bytes consumed so far (for progress). */
    fun bytesRead(archive: Long): Long
    fun hasEncryptedEntries(archive: Long): Boolean
    fun free(archive: Long)

    fun pathname(entry: Long): ByteArray?
    fun hardlink(entry: Long): ByteArray?

    /** AE_IF* file type bits */
    fun fileType(entry: Long): Int
    fun size(entry: Long): Long?
    fun mtimeSeconds(entry: Long): Long?
    fun isEncrypted(entry: Long): Boolean

    // Writing. [format]: 7z, zip, tar, tar.gz, tar.bz2, tar.lz4, tar.zst.
    // [level] 0 / 3 / 6 / 9 (store, fast, standard, best). [password]: ZIP only
    // (WinZip AES-256).
    fun writeOpen(dest: File, format: String, level: Int, password: String?): Long
    fun writeHeader(archive: Long, path: ByteArray, isDir: Boolean, size: Long, mtimeSeconds: Long)
    fun writeData(archive: Long, buffer: ByteArray, length: Int)
    fun writeFinishEntry(archive: Long)

    /** Finishes the archive file (7z writes its index here). */
    fun writeClose(archive: Long)

    /**
     * Abandons a write: whatever [free] still flushes is thrown away, so it
     * finishes quickly and can't fail.
     */
    fun writeAbort(archive: Long)

    companion object {
        const val AE_IFMT = 0xF000
        const val AE_IFREG = 0x8000
        const val AE_IFDIR = 0x4000
    }
}

/**
 * Reads RAR (4 and 5), 7z and TAR.ZST archives with libarchive, including
 * multi-part RAR and split 7z (no password-protected ones: libarchive can't
 * decrypt RAR or 7z), and creates 7z, ZIP and TAR archives ([create]). (The
 * TAR.ZST files older versions of the app wrote aren't real zstd: Dart keeps
 * reading those, see NativeArchiveService.isLegacyZst.)
 *
 * libarchive reads entries in order, so an "index" is the entry's position.
 */
class RarArchive(private val lib: LibArchiveApi) {
    /** Error with a code Dart understands. */
    class ArchiveError(val code: String, message: String) : IOException(message)

    data class Entry(
        val index: Int,
        val path: String,
        val isDir: Boolean,
        val size: Long,
        val mtime: Long?,
        val encrypted: Boolean,
        /** Hard link: index of the entry holding the data */
        val linkIndex: Int?,
    )

    /** Extract entry [index] to the file [out]. */
    data class Target(val index: Int, val out: File)

    interface Listener {
        fun isCancelled(): Boolean = false
        fun onProgress(done: Long, total: Long, file: String) {}
    }

    companion object {
        const val PART_SUFFIX = ".nfpart"
        private val PART_RAR = Regex("""^(.*)\.part(\d+)\.rar$""", RegexOption.IGNORE_CASE)
        private val SPLIT = Regex("""^(.*)\.(\d{3})$""")

        fun handles(name: String): Boolean {
            val n = name.lowercase()
            return n.endsWith(".rar") || n.endsWith(".7z") || n.endsWith(".7z.001") ||
                n.endsWith(".tar.zst") || n.endsWith(".tzst")
        }

        /** Entry path made safe and relative: no "..", no leading "/" or drive letter. */
        fun safeRelative(raw: String): String? {
            val parts = raw.replace('\\', '/').split('/')
                .filter { it.isNotEmpty() && it != "." && it != ".." }
                .map { part -> if (part.length == 2 && part[1] == ':') part.substring(0, 1) else part }
            return if (parts.isEmpty()) null else parts.joinToString("/")
        }

        /**
         * All parts of the archive [file] belongs to, first part first:
         * name.part1.rar, name.part2.rar, ... / name.rar, name.r00, name.r01, ... /
         * name.7z.001, name.7z.002, ...
         */
        fun volumesOf(file: File): List<File> {
            val dir = file.absoluteFile.parentFile ?: return listOf(file)
            val name = file.name
            PART_RAR.matchEntire(name)?.let { m ->
                val base = m.groupValues[1]
                val width = m.groupValues[2].length
                val ext = name.substring(name.length - 3) // keep the case of "rar"
                val partWord = name.substring(base.length + 1, base.length + 5) // "part" as written
                val first = File(dir, "$base.$partWord${"1".padStart(width, '0')}.$ext")
                if (!first.isFile) return listOf(file)
                val list = mutableListOf(first)
                var n = 2
                while (true) {
                    val f = File(dir, "$base.$partWord${n.toString().padStart(width, '0')}.$ext")
                    if (!f.isFile) break
                    list.add(f)
                    n++
                }
                return list
            }
            if (name.lowercase().endsWith(".rar")) {
                // Old style: name.rar + name.r00, name.r01, ... (only when they exist)
                val base = name.substring(0, name.length - 4)
                val r = name[name.length - 3] // 'r' or 'R'
                val list = mutableListOf(file.absoluteFile)
                var n = 0
                while (n < 1000) {
                    val f = File(dir, "$base.$r${n.toString().padStart(2, '0')}")
                    if (!f.isFile) break
                    list.add(f)
                    n++
                }
                return list
            }
            SPLIT.matchEntire(name)?.let { m ->
                val base = m.groupValues[1]
                val list = mutableListOf<File>()
                var n = 1
                while (n < 1000) {
                    val f = File(dir, "$base.${n.toString().padStart(3, '0')}")
                    if (!f.isFile) break
                    list.add(f)
                    n++
                }
                if (list.isNotEmpty()) return list
            }
            return listOf(file.absoluteFile)
        }

        private fun decode(bytes: ByteArray?): String? = bytes?.let { String(it, Charsets.UTF_8) }

        /** 7z signature: "7z\xBC\xAF\x27\x1C" */
        fun isSevenZip(file: File): Boolean {
            val sig = byteArrayOf(0x37, 0x7A, 0xBC.toByte(), 0xAF.toByte(), 0x27, 0x1C)
            return try {
                file.inputStream().use { input ->
                    val b = ByteArray(6)
                    var n = 0
                    while (n < 6) {
                        val r = input.read(b, n, 6 - n)
                        if (r < 0) break
                        n += r
                    }
                    n == 6 && b.contentEquals(sig)
                }
            } catch (_: IOException) {
                false
            }
        }

        /** An entry may unpack to at most its declared size plus this before it counts as damaged. */
        private const val SIZE_SLACK = 1L shl 20

        /**
         * Whether [file] (the first part) is a solid RAR: there, skipping an entry
         * means unpacking it anyway, and libarchive's skip can loop forever on a
         * damaged solid RAR5, so such entries are read (and checked) instead.
         */
        fun isSolidRar(file: File): Boolean {
            val b = try {
                file.inputStream().use { input ->
                    val buf = ByteArray(64)
                    var n = 0
                    while (n < buf.size) {
                        val r = input.read(buf, n, buf.size - n)
                        if (r < 0) break
                        n += r
                    }
                    buf.copyOf(n)
                }
            } catch (_: IOException) {
                return false
            }
            fun u(i: Int) = if (i < b.size) b[i].toInt() and 0xFF else -1
            val rar = byteArrayOf(0x52, 0x61, 0x72, 0x21, 0x1A, 0x07)
            if (b.size < 12 || !b.copyOfRange(0, 6).contentEquals(rar)) return false
            if (u(6) == 0x00) {
                // RAR 4: MAIN_HEAD after the 7-byte marker; flag 0x0008 = solid
                return u(9) == 0x73 && (u(10) and 0x08) != 0
            }
            if (u(6) != 0x01 || u(7) != 0x00) return false
            // RAR 5: CRC32, then vints: header size, type (1 = main), flags,
            // [extra size], [data size], archive flags (0x0004 = solid)
            var pos = 12
            fun vint(): Long {
                var v = 0L
                var shift = 0
                while (pos < b.size && shift < 63) {
                    val x = u(pos++)
                    v = v or ((x and 0x7F).toLong() shl shift)
                    if (x and 0x80 == 0) return v
                    shift += 7
                }
                return -1
            }
            if (vint() < 0) return false
            if (vint() != 1L) return false
            val flags = vint()
            if (flags < 0) return false
            if (flags and 1L != 0L && vint() < 0) return false
            if (flags and 2L != 0L && vint() < 0) return false
            val archiveFlags = vint()
            return archiveFlags >= 0 && archiveFlags and 4L != 0L
        }
    }

    private inner class Reader(file: File) : AutoCloseable {
        val volumes = volumesOf(file)
        val totalBytes = volumes.sumOf { it.length() }.coerceAtLeast(1)
        val handle: Long
        val solid = isSolidRar(volumes.first())
        var index = -1
            private set

        init {
            if (!file.isFile) throw ArchiveError("NOT_FOUND", "File not found: ${file.name}")
            handle = try {
                lib.open(volumes)
            } catch (e: IOException) {
                throw ArchiveError("UNSUPPORTED", "Not a supported archive: ${e.message}")
            }
        }

        /** Next entry pointer, 0 at the end. */
        fun next(): Long {
            val e = try {
                lib.nextHeader(handle)
            } catch (e: IOException) {
                throw readError(e)
            }
            if (e != 0L) index++
            return e
        }

        fun readError(e: IOException): ArchiveError {
            if (e is ArchiveError) return e
            val msg = e.message ?: ""
            return when {
                lib.hasEncryptedEntries(handle) || msg.contains("encrypt", ignoreCase = true) ->
                    ArchiveError("ENCRYPTED", "Password-protected archives aren't supported")
                volumes.size > 1 || msg.contains("truncat", ignoreCase = true) ->
                    ArchiveError("DAMAGED", "The archive is damaged or a part is missing ($msg)")
                else -> ArchiveError("DAMAGED", "The archive is damaged ($msg)")
            }
        }

        fun entry(e: Long): Entry? {
            val type = lib.fileType(e) and LibArchiveApi.AE_IFMT
            val link = decode(lib.hardlink(e))
            // Symlinks, devices, ...: nothing to show or extract on Android storage
            if (link == null && type != LibArchiveApi.AE_IFREG && type != LibArchiveApi.AE_IFDIR) return null
            val path = decode(lib.pathname(e)) ?: return null
            val isDir = type == LibArchiveApi.AE_IFDIR
            return Entry(
                index = index,
                // Folders: same form with or without the trailing "/" some formats store
                path = if (isDir) path.trimEnd('/') else path,
                isDir = isDir,
                size = lib.size(e) ?: 0L,
                mtime = lib.mtimeSeconds(e)?.let { it * 1000 },
                encrypted = lib.isEncrypted(e),
                linkIndex = null,
            )
        }

        /**
         * Gets past the current entry's data. Solid RAR: read it here (see
         * [isSolidRar]); otherwise the next header skips it cheaply.
         */
        fun pass(e: Long, size: Long?, buffer: ByteArray, checkCancelled: () -> Unit = {}) {
            if (!solid) return
            val type = lib.fileType(e) and LibArchiveApi.AE_IFMT
            if (type == LibArchiveApi.AE_IFDIR) return
            if (lib.isEncrypted(e)) throw ArchiveError("ENCRYPTED", "Password-protected archives aren't supported")
            var total = 0L
            while (true) {
                checkCancelled()
                val n = try {
                    lib.readData(handle, buffer)
                } catch (ex: IOException) {
                    throw readError(ex)
                }
                if (n <= 0) return
                total += n
                if (size != null && total > size + SIZE_SLACK) {
                    throw ArchiveError("DAMAGED", "The archive is damaged (entry larger than declared)")
                }
            }
        }

        override fun close() {
            try {
                lib.free(handle)
            } catch (_: Exception) {
            }
        }
    }

    fun list(file: File, listener: Listener = object : Listener {}): List<Entry> = Reader(file).use { r ->
        val cancelCheck = { if (listener.isCancelled()) throw ArchiveError("CANCELLED", "Cancelled") }
        val out = mutableListOf<Entry>()
        // path → index of the entry holding the data, for hard links
        val byPath = HashMap<String, Int>()
        val buffer = ByteArray(256 * 1024)
        while (true) {
            cancelCheck()
            val e = r.next()
            if (e == 0L) break
            val link = decode(lib.hardlink(e))
            val entry0 = r.entry(e)
            if (link == null) r.pass(e, lib.size(e), buffer, cancelCheck)
            var entry = entry0 ?: continue
            if (link != null) {
                // A hard link has no data of its own; point at the entry that has it
                val target = byPath[safeRelative(link)] ?: continue
                val t = out.first { it.index == target }
                entry = entry.copy(isDir = false, size = t.size, encrypted = t.encrypted, linkIndex = target)
            } else if (!entry.isDir) {
                safeRelative(entry.path)?.let { byPath[it] = entry.index }
            }
            out.add(entry)
        }
        out
    }

    /**
     * Extracts everything into [dest] keeping the folder structure (when
     * [targets] is null), or just [targets] to their exact files. Each file is
     * written to ".<name>.<run>.nfpart" first and renamed over the target once complete.
     */
    fun extract(file: File, dest: File?, targets: List<Target>?, listener: Listener) {
        val root = dest?.canonicalFile
        val wanted: Map<Int, List<File>>? = targets?.groupBy({ it.index }, { it.out })
        val lastWanted = wanted?.keys?.maxOrNull() ?: -1
        val done = HashSet<Int>()
        // Extract-all: archive path → written file, for hard links
        val written = HashMap<String, File>()
        val buffer = ByteArray(256 * 1024)
        // 7z keeps its index at the end, so archive bytes read say nothing about
        // progress there; count unpacked bytes against the listed sizes instead
        // (listing a 7z costs nothing: libarchive skips without unpacking)
        val unpackedTotal: Long = if (isSevenZip(file)) {
            list(file, listener).filter { !it.isDir && (wanted == null || it.index in wanted) }
                .sumOf { it.size * (wanted?.get(it.index)?.size ?: 1) }
        } else {
            0L
        }
        var unpacked = 0L
        Reader(file).use { r ->
            var lastReport = 0L
            var progress = 0L
            fun report(name: String, force: Boolean) {
                val now = System.currentTimeMillis()
                if (!force && now - lastReport < 150) return
                lastReport = now
                if (unpackedTotal > 0) {
                    listener.onProgress(unpacked.coerceAtMost(unpackedTotal), unpackedTotal, name)
                    return
                }
                progress = maxOf(progress, lib.bytesRead(r.handle).coerceAtMost(r.totalBytes))
                listener.onProgress(progress, r.totalBytes, name)
            }
            fun checkCancelled() {
                if (listener.isCancelled()) throw ArchiveError("CANCELLED", "Cancelled")
            }
            while (true) {
                checkCancelled()
                if (wanted != null && r.index >= lastWanted) break // got everything asked for
                val e = r.next()
                if (e == 0L) break
                val idx = r.index
                val link = decode(lib.hardlink(e))
                val entry = r.entry(e)
                val outs: List<File> = when {
                    entry == null -> emptyList()
                    wanted != null -> wanted[idx] ?: emptyList()
                    else -> {
                        val rel = safeRelative(entry.path)
                        val out = rel?.let { File(root, it) }
                        // Belt and braces against path traversal; and an entry below a
                        // name that an earlier entry wrote as a file can't be placed
                        if (out == null || !out.canonicalPath.startsWith(root!!.path + File.separator) || underFile(out, root) ||
                            (!entry.isDir && out.isDirectory)
                        ) {
                            emptyList()
                        } else {
                            listOf(out)
                        }
                    }
                }
                // Unwanted entries: passed over (read when solid, else skipped by the next header)
                if (outs.isEmpty()) {
                    if (link == null) r.pass(e, lib.size(e), buffer, ::checkCancelled)
                    continue
                }
                done.add(idx)
                if (entry!!.isDir) {
                    outs.forEach { it.mkdirs() }
                    continue
                }
                report(entry.path, true)
                if (link != null) {
                    // Hard link: copy the file written for its target
                    val src = written[safeRelative(link)]
                        ?: throw ArchiveError("DAMAGED", "${entry.path}: linked file is missing")
                    for (out in outs) {
                        writeAtomically(out) { os -> src.inputStream().use { it.copyTo(os) } }
                        unpacked += src.length()
                    }
                    continue
                }
                if (entry.encrypted) throw ArchiveError("ENCRYPTED", "Password-protected archives aren't supported")
                val first = outs.first()
                val declared = lib.size(e)
                writeAtomically(first) { os ->
                    var total = 0L
                    while (true) {
                        checkCancelled()
                        val n = try {
                            lib.readData(r.handle, buffer)
                        } catch (ex: IOException) {
                            throw r.readError(ex)
                        }
                        if (n <= 0) break
                        total += n
                        if (declared != null && total > declared + SIZE_SLACK) {
                            throw ArchiveError("DAMAGED", "The archive is damaged (${entry.path} larger than declared)")
                        }
                        os.write(buffer, 0, n)
                        unpacked += n
                        report(entry.path, false)
                    }
                }
                entry.mtime?.let { first.setLastModified(it) }
                for (out in outs.drop(1)) {
                    writeAtomically(out) { os -> first.inputStream().use { it.copyTo(os) } }
                    unpacked += first.length()
                    entry.mtime?.let { out.setLastModified(it) }
                }
                if (wanted == null) safeRelative(entry.path)?.let { written[it] = first }
                report(entry.path, true)
            }
            // Skipped entries were counted in the 7z total: end at 100%
            if (unpackedTotal > 0) listener.onProgress(unpackedTotal, unpackedTotal, "")
        }
        if (wanted != null) {
            val missing = wanted.keys - done
            if (missing.isNotEmpty()) throw ArchiveError("DAMAGED", "Item(s) $missing not found in the archive")
        }
    }

    /**
     * Creates the archive [dest] in [format] (any [LibArchiveApi.writeOpen] takes)
     * from [sources] (files and folders, folders with everything inside, empty
     * ones included; links to folders skipped). [password]: ZIP only. With
     * [splitBytes], an archive bigger than that is cut into dest.001, dest.002, ...
     * (what 7-Zip calls volumes). Returns the files written. Nothing is left
     * behind on failure or cancel.
     */
    fun create(
        sources: List<File>,
        dest: File,
        format: String,
        level: Int,
        password: String?,
        splitBytes: Long?,
        listener: Listener,
    ): List<File> {
        val part = partFileFor(dest)
        // (file on disk, path inside the archive)
        val items = mutableListOf<Pair<File, String>>()
        fun add(f: File, name: String) {
            if (f.isDirectory) {
                // A link to a folder could loop or leave the selection: skipped
                if (isSymlink(f)) return
                items.add(f to name)
                // Unreadable: fail rather than archive it as empty ("Delete source"
                // would then remove files that aren't in the archive)
                val children = f.listFiles() ?: throw ArchiveError("READ_FAILED", "Can't read the folder $name")
                children.sortedBy { it.name }.forEach { add(it, "$name/${it.name}") }
            } else if (f.isFile) {
                // (The archive saved inside a folder it holds, or what an
                // interrupted run left of one: not archived)
                if (isPartFile(f)) return
                // A link to a file is stored as that file's content (as ZIP does)
                items.add(f to name)
            }
        }
        for (s in sources) {
            if (!s.exists()) throw ArchiveError("NOT_FOUND", "File not found: ${s.name}")
            add(s, s.name)
        }
        // (Only links to folders, devices, ...: not an empty archive that
        // "Delete source" then takes for a copy)
        if (items.isEmpty()) throw ArchiveError("READ_FAILED", "Nothing to compress in ${sources.joinToString { it.name }}")
        val total = items.filter { it.first.isFile }.sumOf { it.first.length() }.coerceAtLeast(1)
        dest.parentFile?.mkdirs()
        val written = mutableListOf<File>()
        var ok = false
        try {
            val a = try {
                lib.writeOpen(part, format, level, password)
            } catch (e: IOException) {
                throw ArchiveError("WRITE_FAILED", "Can't create ${dest.name}: ${e.message}")
            }
            var closed = false
            try {
                val buffer = ByteArray(256 * 1024)
                var done = 0L
                var lastReport = 0L
                for ((f, name) in items) {
                    if (listener.isCancelled()) throw ArchiveError("CANCELLED", "Cancelled")
                    val isDir = f.isDirectory
                    val size = if (isDir) 0L else f.length()
                    listener.onProgress(done, total, name)
                    lib.writeHeader(a, name.toByteArray(), isDir, size, f.lastModified() / 1000)
                    if (!isDir) {
                        var sent = 0L
                        f.inputStream().use { input ->
                            while (sent < size) {
                                if (listener.isCancelled()) throw ArchiveError("CANCELLED", "Cancelled")
                                val n = input.read(buffer, 0, minOf(buffer.size.toLong(), size - sent).toInt())
                                if (n < 0) break
                                lib.writeData(a, buffer, n)
                                sent += n
                                done += n
                                val now = System.currentTimeMillis()
                                if (now - lastReport >= 150) {
                                    lastReport = now
                                    listener.onProgress(done, total, name)
                                }
                            }
                        }
                        // The file shrank while being read: the header promised [size]
                        if (sent < size) throw ArchiveError("WRITE_FAILED", "$name changed while being compressed")
                    }
                    lib.writeFinishEntry(a)
                }
                listener.onProgress(total, total, "Finishing ${dest.name}...")
                lib.writeClose(a)
                closed = true
            } finally {
                try {
                    if (!closed) lib.writeAbort(a)
                    lib.free(a)
                } catch (_: Exception) {
                }
            }
            if (splitBytes != null && splitBytes > 0 && part.length() > splitBytes) {
                val count = ((part.length() + splitBytes - 1) / splitBytes).toInt()
                fun volume(n: Int) = File(dest.parentFile, "${dest.name}.${n.toString().padStart(3, '0')}")
                part.inputStream().use { input ->
                    val buf = ByteArray(256 * 1024)
                    for (n in 1..count) {
                        if (listener.isCancelled()) throw ArchiveError("CANCELLED", "Cancelled")
                        val vol = volume(n)
                        written.add(vol)
                        var left = splitBytes
                        vol.outputStream().buffered().use { out ->
                            while (left > 0) {
                                val r = input.read(buf, 0, minOf(buf.size.toLong(), left).toInt())
                                if (r < 0) break
                                out.write(buf, 0, r)
                                left -= r
                            }
                        }
                    }
                }
                // Parts left from an older, longer archive of the same name would be
                // read as part of this one
                var n = count + 1
                while (volume(n).isFile && volume(n).delete()) n++
                part.delete()
            } else {
                if (dest.isDirectory) throw ArchiveError("WRITE_FAILED", "${dest.name} already exists as a folder")
                if (!part.renameTo(dest)) {
                    dest.delete()
                    if (!part.renameTo(dest)) throw ArchiveError("WRITE_FAILED", "Can't write ${dest.name}")
                }
                written.add(dest)
            }
            ok = true
            return written
        } catch (e: ArchiveError) {
            throw e
        } catch (e: IOException) {
            throw ArchiveError("WRITE_FAILED", "Can't create ${dest.name}: ${e.message}")
        } finally {
            if (!ok) {
                part.delete()
                written.forEach { it.delete() }
            }
        }
    }

    /** A symbolic link (followed, it could loop or leave the selected folders). */
    private fun isSymlink(f: File): Boolean {
        val parent = f.absoluteFile.parentFile ?: return false
        val inCanonicalParent = File(parent.canonicalFile, f.name)
        return inCanonicalParent.canonicalPath != inCanonicalParent.absolutePath
    }

    /**
     * Hidden ".<name>.<run>.nfpart" file next to [out]. Its own per run: a run
     * cancelled but not stopped yet would otherwise share it with the same job
     * started again (and delete it under that one).
     */
    private fun partFileFor(out: File): File {
        // Very long names: ".<name>...nfpart" would pass the 255-byte limit
        val base = if (out.name.toByteArray().size > 200) "nf${out.name.hashCode().toUInt()}" else out.name
        return File(out.parentFile, ".$base.${java.lang.Long.toHexString(System.nanoTime())}$PART_SUFFIX")
    }

    private fun isPartFile(f: File) = f.name.startsWith(".") && f.name.endsWith(PART_SUFFIX)

    /** Writes [out] through a hidden ".nfpart" file; removed again on any failure. */
    private fun writeAtomically(out: File, write: (BufferedOutputStream) -> Unit) {
        if (out.isDirectory) throw ArchiveError("WRITE_FAILED", "${out.name} already exists as a folder")
        out.parentFile?.mkdirs()
        val part = partFileFor(out)
        val partName = part.name.removeSuffix(PART_SUFFIX)
        try {
            BufferedOutputStream(FileOutputStream(part), 64 * 1024).use(write)
        } catch (e: ArchiveError) {
            part.delete()
            throw e
        } catch (e: IOException) {
            part.delete()
            throw ArchiveError("WRITE_FAILED", "Can't write ${out.name}: ${e.message}")
        } catch (e: Throwable) {
            part.delete()
            throw e
        }
        if (part.renameTo(out)) return
        // renameTo doesn't replace on every filesystem: move the old file aside
        // first, and put it back if the new one still can't take its place
        val old = File(out.parentFile, "$partName.${System.nanoTime()}.nfold")
        if (out.exists() && !out.renameTo(old)) {
            part.delete()
            throw ArchiveError("WRITE_FAILED", "Can't replace ${out.name}")
        }
        if (!part.renameTo(out)) {
            part.delete()
            old.renameTo(out)
            throw ArchiveError("WRITE_FAILED", "Can't write ${out.name}")
        }
        old.delete()
    }

    /** Whether a folder on the way from [root] to [out] exists as a file. */
    private fun underFile(out: File, root: File): Boolean {
        var dir = out.parentFile
        while (dir != null && dir.path.length > root.path.length) {
            if (dir.isFile) return true
            dir = dir.parentFile
        }
        return false
    }
}
