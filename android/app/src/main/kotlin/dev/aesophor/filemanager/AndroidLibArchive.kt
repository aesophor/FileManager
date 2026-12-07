package dev.aesophor.filemanager

import me.zhanghai.android.libarchive.Archive
import me.zhanghai.android.libarchive.ArchiveEntry
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.util.concurrent.ConcurrentHashMap

/** [LibArchiveApi] on the Android libarchive binding (me.zhanghai.android.libarchive). */
class AndroidLibArchive : LibArchiveApi {
    // ArchiveException extends IOException, so its messages pass through as is

    override fun open(volumes: List<File>): Long {
        val a = Archive.readNew()
        try {
            // Names as UTF-8. Without this libarchive only converts ASCII (no iconv,
            // unknown locale charset): any other name in a 7z (UTF-16) or a pax tar
            // failed with "Pathname cannot be converted ... to current locale"
            Archive.setCharset(a, "UTF-8".toByteArray())
            // Only the formats this app sends here: less parser code exposed to untrusted files
            Archive.readSupportFormatRar(a)
            Archive.readSupportFormatRar5(a)
            Archive.readSupportFormat7zip(a)
            // .tar.zst: the Dart zstd decoder only reads the raw blocks its own
            // encoder wrote, real zstd streams (ours now, and anyone else's) came
            // out as garbage
            Archive.readSupportFormatTar(a)
            Archive.readSupportFilterZstd(a)
            Archive.readOpenFileNames(a, volumes.map { it.path.toByteArray() }.toTypedArray(), 64 * 1024)
            return a
        } catch (e: Exception) {
            runCatching { Archive.free(a) }
            throw e
        }
    }

    override fun nextHeader(archive: Long): Long = Archive.readNextHeader(archive)

    // Reused per thread: list / extract run on several threads at once
    private val direct = ThreadLocal<ByteBuffer>()

    override fun readData(archive: Long, buffer: ByteArray): Int {
        val b = direct.get()?.takeIf { it.capacity() >= buffer.size }
            ?: ByteBuffer.allocateDirect(buffer.size).also { direct.set(it) }
        b.clear()
        b.limit(buffer.size)
        Archive.readData(archive, b)
        val n = b.position()
        b.flip()
        b.get(buffer, 0, n)
        return n
    }

    override fun bytesRead(archive: Long): Long = Archive.filterBytes(archive, -1)
    override fun hasEncryptedEntries(archive: Long): Boolean = Archive.readHasEncryptedEntries(archive) == 1
    override fun free(archive: Long) {
        try {
            Archive.free(archive)
        } finally {
            writes.remove(archive)?.let { runCatching { it.channel.close() } }
        }
    }

    // Raw bytes (UTF-8 on Android); the UTF-8 getter only as a fallback, since it
    // goes through JNI NewStringUTF
    override fun pathname(entry: Long): ByteArray? =
        ArchiveEntry.pathname(entry) ?: ArchiveEntry.pathnameUtf8(entry)?.toByteArray()
    override fun hardlink(entry: Long): ByteArray? = ArchiveEntry.hardlink(entry)
    override fun fileType(entry: Long): Int = ArchiveEntry.filetype(entry)
    override fun size(entry: Long): Long? = if (ArchiveEntry.sizeIsSet(entry)) ArchiveEntry.size(entry) else null
    override fun mtimeSeconds(entry: Long): Long? = if (ArchiveEntry.mtimeIsSet(entry)) ArchiveEntry.mtime(entry) else null
    override fun isEncrypted(entry: Long): Boolean = ArchiveEntry.isDataEncrypted(entry)

    override fun writeOpen(dest: File, format: String, level: Int, password: String?): Long {
        val a = Archive.writeNew()
        try {
            // Entry names are UTF-8 bytes. libarchive would take them as the C
            // locale's: any non-ASCII name then fails in tar ("Can't translate
            // pathname to UTF-8") and 7z, and ZIP stores it without the UTF-8 flag
            Archive.setCharset(a, "UTF-8".toByteArray())
            fun formatOption(module: String, key: String, value: String) =
                Archive.writeSetFormatOption(a, module.toByteArray(), key.toByteArray(), value.toByteArray())
            fun filterOption(module: String, key: String, value: String) =
                Archive.writeSetFilterOption(a, module.toByteArray(), key.toByteArray(), value.toByteArray())
            // Filters have no "store": level 0 is their fastest
            val filterLevel = level.coerceIn(1, 9).toString()
            when (format) {
                "7z" -> {
                    Archive.writeSetFormat7zip(a)
                    if (level <= 0) {
                        formatOption("7zip", "compression", "store")
                    } else {
                        formatOption("7zip", "compression", "lzma2")
                        formatOption("7zip", "compression-level", level.coerceIn(1, 9).toString())
                    }
                }
                "zip" -> {
                    Archive.writeSetFormatZip(a)
                    if (level <= 0) {
                        formatOption("zip", "compression", "store")
                    } else {
                        formatOption("zip", "compression", "deflate")
                        formatOption("zip", "compression-level", level.coerceIn(1, 9).toString())
                    }
                    if (!password.isNullOrEmpty()) {
                        // WinZip AES-256, as the old (Dart) encoder wrote
                        formatOption("zip", "encryption", "aes256")
                        Archive.writeSetPassphrase(a, password.toByteArray())
                    }
                }
                "tar", "tar.gz", "tar.bz2", "tar.lz4", "tar.zst" -> {
                    // POSIX pax: long names and UTF-8 kept, readable by every tar
                    Archive.writeSetFormatPaxRestricted(a)
                    when (format) {
                        "tar.gz" -> {
                            Archive.writeAddFilterGzip(a)
                            filterOption("gzip", "compression-level", filterLevel)
                        }
                        "tar.bz2" -> {
                            Archive.writeAddFilterBzip2(a)
                            filterOption("bzip2", "compression-level", filterLevel)
                        }
                        "tar.lz4" -> {
                            Archive.writeAddFilterLz4(a)
                            filterOption("lz4", "compression-level", filterLevel)
                        }
                        "tar.zst" -> {
                            Archive.writeAddFilterZstd(a)
                            // zstd goes to 22: fast 3 / standard 9 / best 19
                            val zl = when {
                                level <= 0 -> 1
                                level <= 3 -> 3
                                level <= 6 -> 9
                                else -> 19
                            }
                            filterOption("zstd", "compression-level", zl.toString())
                        }
                    }
                }
                else -> throw IOException("Unsupported format $format")
            }
            // Our own output instead of writeOpenFileName: the binding's free() always
            // finishes the archive (even after a failure) and, if that fails, reads
            // the freed archive. Writing through this callback, an abandoned or
            // failed write just discards the rest, so finishing is quick and can't fail.
            // Callbacks get the default 10 KB block padding (only open-by-name detects
            // a regular file), and that padding goes after the filters: zeros behind
            // the compressed stream, which zstd / lz4 reject and gzip / bzip2 warn
            // about. Every format ends where its data ends (tar's own end-of-archive
            // blocks are still written)
            Archive.writeSetBytesInLastBlock(a, 1)
            val state = WriteState(FileOutputStream(dest).channel)
            writes[a] = state
            Archive.writeOpen(a, state, null, writeCallback, null)
            return a
        } catch (e: Exception) {
            // (Ours: also closes the output and drops its entry)
            runCatching { free(a) }
            throw e
        }
    }

    private class WriteState(val channel: FileChannel) {
        @Volatile var discard = false
        @Volatile var error: IOException? = null
    }

    private val writes = ConcurrentHashMap<Long, WriteState>()

    private val writeCallback = Archive.WriteCallback<WriteState> { _, state, buffer ->
        if (!state.discard) {
            try {
                while (buffer.hasRemaining()) state.channel.write(buffer)
            } catch (e: IOException) {
                state.error = e
                state.discard = true
            }
        }
        buffer.position(buffer.limit()) // everything "written"
    }

    private fun checkWrite(archive: Long) {
        writes[archive]?.error?.let { throw IOException(it.message, it) }
    }

    override fun writeHeader(archive: Long, path: ByteArray, isDir: Boolean, size: Long, mtimeSeconds: Long) {
        checkWrite(archive)
        val e = ArchiveEntry.new1()
        try {
            ArchiveEntry.setPathname(e, path)
            ArchiveEntry.setFiletype(e, if (isDir) LibArchiveApi.AE_IFDIR else LibArchiveApi.AE_IFREG)
            ArchiveEntry.setPerm(e, if (isDir) 0x1ED else 0x1A4) // 0755 / 0644
            ArchiveEntry.setSize(e, size)
            ArchiveEntry.setMtime(e, mtimeSeconds, 0)
            Archive.writeHeader(archive, e)
        } finally {
            ArchiveEntry.free(e)
        }
    }

    override fun writeData(archive: Long, buffer: ByteArray, length: Int) {
        checkWrite(archive)
        val b = direct.get()?.takeIf { it.capacity() >= length }
            ?: ByteBuffer.allocateDirect(maxOf(length, 256 * 1024)).also { direct.set(it) }
        b.clear()
        b.put(buffer, 0, length)
        b.flip()
        while (b.hasRemaining()) {
            val before = b.position()
            Archive.writeData(archive, b)
            if (b.position() == before) throw java.io.IOException("Write stalled")
        }
    }

    override fun writeFinishEntry(archive: Long) = Archive.writeFinishEntry(archive)
    override fun writeClose(archive: Long) {
        Archive.writeClose(archive)
        checkWrite(archive)
        val state = writes[archive] ?: return
        state.channel.force(false)
        state.channel.close()
    }

    override fun writeAbort(archive: Long) {
        writes[archive]?.discard = true
    }
}
