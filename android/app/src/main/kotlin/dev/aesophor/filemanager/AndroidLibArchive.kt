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
            // Only the formats this app sends here: less parser code exposed to untrusted files
            Archive.readSupportFormatRar(a)
            Archive.readSupportFormatRar5(a)
            Archive.readSupportFormat7zip(a)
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

    override fun writeOpen7z(dest: File, level: Int): Long {
        val a = Archive.writeNew()
        try {
            Archive.writeSetFormat7zip(a)
            val module = "7zip".toByteArray()
            if (level <= 0) {
                Archive.writeSetFormatOption(a, module, "compression".toByteArray(), "store".toByteArray())
            } else {
                Archive.writeSetFormatOption(a, module, "compression".toByteArray(), "lzma2".toByteArray())
                Archive.writeSetFormatOption(a, module, "compression-level".toByteArray(), level.coerceIn(1, 9).toString().toByteArray())
            }
            // Our own output instead of writeOpenFileName: the binding's free() always
            // finishes the archive (even after a failure) and, if that fails, reads
            // the freed archive. Writing through this callback, an abandoned or
            // failed write just discards the rest, so finishing is quick and can't fail.
            // Callbacks get the default 10 KB block padding (only open-by-name detects
            // a regular file); 7z must end where its data ends
            Archive.writeSetBytesInLastBlock(a, 1)
            val state = WriteState(FileOutputStream(dest).channel)
            writes[a] = state
            Archive.writeOpen(a, state, null, writeCallback, null)
            return a
        } catch (e: Exception) {
            runCatching { Archive.free(a) }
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
