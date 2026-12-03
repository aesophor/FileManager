package dev.aesophor.filemanager

import android.app.Activity
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.view.WindowManager
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.DataInputStream
import java.io.EOFException
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.io.RandomAccessFile
import java.security.MessageDigest
import java.security.SecureRandom
import java.util.concurrent.Executors
import javax.crypto.AEADBadTagException
import javax.crypto.Cipher
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

/**
 * Secure Vault crypto, done natively for the phone's AES hardware and so whole
 * files never sit in memory.
 *
 * The vault key is a random 256-bit key. It's only stored "wrapped": encrypted
 * with a key derived from the passphrase (PBKDF2-HMAC-SHA256). Every vault file
 * carries that wrapped key in its header, so each file opens with the passphrase
 * alone, also after a reinstall or on another phone.
 *
 * File format ("NFILE_VAULT_V2"):
 *   magic        14 bytes
 *   key block    80 bytes  salt(16) | iterations(u32) | nonce(12) | AES-GCM(vault key)(48)
 *   file key     60 bytes  nonce(12) | AES-GCM(random per-file key, by the vault key)(48)
 *   meta length  u32
 *   meta         nonce(12) | AES-GCM(JSON: name, path, size, ...) by the file key
 *   chunks       AES-GCM by the file key, 64 KiB of plaintext each; nonce = chunk
 *                number, AAD = "is last chunk", so chunks can't be reordered, dropped
 *                or the file cut short without the tag check failing
 *
 * The key block's position and size are fixed so a passphrase change only
 * rewrites 80 bytes per file.
 */
class VaultBridge(messenger: BinaryMessenger, private val activity: Activity) {
    private val executor = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val random = SecureRandom()

    init {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method == "setSecure") {
                // No screenshots / screen recording / recent-apps preview while the vault is open
                if (call.argument<Boolean>("on") == true) {
                    activity.window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
                } else {
                    activity.window.clearFlags(WindowManager.LayoutParams.FLAG_SECURE)
                }
                result.success(null)
                return@setMethodCallHandler
            }
            executor.execute {
                try {
                    val value: Any? = when (call.method) {
                        "createKey" -> createKey(call.argument("passphrase")!!, call.argument("iterations")!!)
                        "unwrapKey" -> unwrapKey(call.argument("passphrase")!!, call.argument("keyBlock")!!)
                        "wrapKey" -> wrapKey(call.argument("passphrase")!!, call.argument("key")!!, call.argument("iterations")!!)
                        "seal" -> seal(call.argument("key")!!, call.argument("data")!!)
                        "open" -> open(call.argument("key")!!, call.argument("data")!!)
                        "encryptFile" -> {
                            encryptFile(
                                call.argument("key")!!, call.argument("keyBlock")!!,
                                File(call.argument<String>("src")!!), File(call.argument<String>("dst")!!),
                                call.argument("meta")!!,
                            ); null
                        }
                        "decryptFile" -> decryptFile(call.argument("key")!!, File(call.argument<String>("src")!!), File(call.argument<String>("dst")!!))
                        "readMeta" -> readMeta(call.argument("key")!!, File(call.argument<String>("src")!!))
                        "verifyFile" -> { verifyFile(call.argument("key")!!, File(call.argument<String>("src")!!)); null }
                        "setKeyBlock" -> { setKeyBlock(File(call.argument<String>("path")!!), call.argument("keyBlock")!!); null }
                        "readKeyBlock" -> readKeyBlock(File(call.argument<String>("path")!!))
                        "migrateV1" -> migrateV1(
                            call.argument("pin")!!, call.argument("key")!!, call.argument("keyBlock")!!,
                            File(call.argument<String>("src")!!), File(call.argument<String>("dst")!!),
                        )
                        else -> NOT_IMPLEMENTED
                    }
                    main.post { if (value === NOT_IMPLEMENTED) result.notImplemented() else result.success(value) }
                } catch (e: AEADBadTagException) {
                    main.post { result.error("BAD_KEY", "Wrong passphrase or damaged file", null) }
                } catch (e: Exception) {
                    Log.w(LOG_TAG, "${call.method} failed", e)
                    main.post { result.error("VAULT_ERROR", e.message ?: e.toString(), null) }
                }
            }
        }
    }

    // --- Keys -----------------------------------------------------------------

    private fun kek(passphrase: String, salt: ByteArray, iterations: Int): SecretKeySpec {
        val spec = PBEKeySpec(passphrase.toCharArray(), salt, iterations, 256)
        try {
            val bytes = SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded
            return SecretKeySpec(bytes, "AES")
        } finally {
            spec.clearPassword()
        }
    }

    private fun createKey(passphrase: String, iterations: Int): Map<String, ByteArray> {
        val key = ByteArray(32).also(random::nextBytes)
        return mapOf("key" to key, "keyBlock" to wrapKey(passphrase, key, iterations))
    }

    /**
     * PBKDF2 rounds worth about [TARGET_MS] on this phone (so each guess costs
     * an attacker about as much), within [MIN_ITERATIONS]..[MAX_ITERATIONS].
     */
    private fun calibratedIterations(): Int {
        val probe = 20_000
        val salt = ByteArray(16)
        kek("calibration", salt, 2_000) // warm up
        val t0 = System.nanoTime()
        kek("calibration", salt, probe)
        val ms = maxOf(1L, (System.nanoTime() - t0) / 1_000_000)
        val n = probe.toLong() * TARGET_MS / ms
        return n.coerceIn(MIN_ITERATIONS.toLong(), MAX_ITERATIONS.toLong()).toInt()
    }

    /** [iterations] 0: measured on this phone. */
    private fun wrapKey(passphrase: String, key: ByteArray, requested: Int): ByteArray {
        require(key.size == 32)
        val iterations = if (requested > 0) requested else calibratedIterations()
        Log.i(LOG_TAG, "PBKDF2 rounds: $iterations")
        val salt = ByteArray(16).also(random::nextBytes)
        val nonce = ByteArray(12).also(random::nextBytes)
        val header = salt + u32(iterations)
        val c = Cipher.getInstance(GCM)
        c.init(Cipher.ENCRYPT_MODE, kek(passphrase, salt, iterations), GCMParameterSpec(128, nonce))
        c.updateAAD(header)
        return header + nonce + c.doFinal(key) // 16 + 4 + 12 + 48 = 80
    }

    private fun unwrapKey(passphrase: String, block: ByteArray): ByteArray {
        require(block.size == KEY_BLOCK) { "Bad key block" }
        val salt = block.copyOfRange(0, 16)
        val iterations = readU32(block, 16)
        require(iterations in 1..50_000_000) { "Bad key block" }
        val c = Cipher.getInstance(GCM)
        c.init(Cipher.DECRYPT_MODE, kek(passphrase, salt, iterations), GCMParameterSpec(128, block, 20, 12))
        c.updateAAD(block, 0, 20)
        return c.doFinal(block, 32, 48)
    }

    /** Small blobs (the vault's file list): nonce(12) | ciphertext+tag. */
    private fun seal(key: ByteArray, data: ByteArray): ByteArray {
        val nonce = ByteArray(12).also(random::nextBytes)
        val c = Cipher.getInstance(GCM)
        c.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
        return nonce + c.doFinal(data)
    }

    private fun open(key: ByteArray, data: ByteArray): ByteArray {
        require(data.size >= 28) { "Too short" }
        val c = Cipher.getInstance(GCM)
        c.init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, data, 0, 12))
        return c.doFinal(data, 12, data.size - 12)
    }

    // --- Files ----------------------------------------------------------------

    private fun encryptFile(key: ByteArray, keyBlock: ByteArray, src: File, dst: File, meta: String) {
        BufferedInputStream(FileInputStream(src), BUF).use { input ->
            writeV2(key, keyBlock, dst, meta) { input }
        }
    }

    /**
     * Writes a V2 file to [dst] (via "<dst>.part" + rename, so [dst] is either
     * the old file or the complete new one) from the plaintext [plain] returns.
     */
    private fun writeV2(key: ByteArray, keyBlock: ByteArray, dst: File, meta: String, plain: () -> InputStream) {
        require(keyBlock.size == KEY_BLOCK)
        val part = File(dst.path + ".part")
        try {
            FileOutputStream(part).use { fos ->
                val out = BufferedOutputStream(fos, BUF)
                val fileKey = ByteArray(32).also(random::nextBytes)
                out.write(MAGIC_V2)
                out.write(keyBlock)
                out.write(seal(key, fileKey).also { check(it.size == FILE_KEY_BLOCK) })
                val metaSealed = seal(fileKey, meta.toByteArray(Charsets.UTF_8))
                out.write(u32(metaSealed.size))
                out.write(metaSealed)
                writeChunks(SecretKeySpec(fileKey, "AES"), plain(), out)
                out.flush()
                fos.fd.sync()
            }
            if (!part.renameTo(dst)) {
                dst.delete()
                if (!part.renameTo(dst)) throw IllegalStateException("Can't write ${dst.path}")
            }
        } catch (e: Exception) {
            part.delete()
            throw e
        }
    }

    private fun writeChunks(fileKey: SecretKeySpec, input: InputStream, out: OutputStream) {
        val c = Cipher.getInstance(GCM)
        var cur = ByteArray(CHUNK)
        var next = ByteArray(CHUNK)
        var curLen = readFully(input, cur)
        var index = 0L
        while (true) {
            // Look ahead one chunk to know whether this one is the last
            val nextLen = if (curLen == CHUNK) readFully(input, next) else 0
            val last = nextLen == 0
            c.init(Cipher.ENCRYPT_MODE, fileKey, GCMParameterSpec(128, chunkNonce(index)))
            c.updateAAD(byteArrayOf(if (last) 1 else 0))
            out.write(c.doFinal(cur, 0, curLen))
            if (last) return
            val t = cur; cur = next; next = t
            curLen = nextLen
            index++
        }
    }

    private class Header(val fileKey: SecretKeySpec, val meta: String, val dataStart: Long)

    private fun readHeader(key: ByteArray, input: DataInputStream): Header {
        val magic = ByteArray(MAGIC_V2.size)
        input.readFully(magic)
        require(magic.contentEquals(MAGIC_V2)) { "Not a vault file" }
        input.readFully(ByteArray(KEY_BLOCK))
        val fk = ByteArray(FILE_KEY_BLOCK).also(input::readFully)
        val fileKey = SecretKeySpec(open(key, fk), "AES")
        val metaLen = input.readInt()
        require(metaLen in 28..1_000_000) { "Damaged vault file" }
        val metaSealed = ByteArray(metaLen).also(input::readFully)
        val meta = String(open(fileKey.encoded, metaSealed), Charsets.UTF_8)
        return Header(fileKey, meta, (MAGIC_V2.size + KEY_BLOCK + FILE_KEY_BLOCK + 4 + metaLen).toLong())
    }

    /** Decrypts every chunk to [out] (null: only checks them). */
    private fun readChunks(fileKey: SecretKeySpec, input: InputStream, remaining: Long, out: OutputStream?) {
        val c = Cipher.getInstance(GCM)
        val buf = ByteArray(CHUNK + TAG)
        var left = remaining
        var index = 0L
        if (left < TAG) throw AEADBadTagException("Truncated")
        while (left > 0) {
            val n = minOf(left, (CHUNK + TAG).toLong()).toInt()
            if (readFully(input, buf, n) != n) throw AEADBadTagException("Truncated")
            left -= n
            c.init(Cipher.DECRYPT_MODE, fileKey, GCMParameterSpec(128, chunkNonce(index)))
            c.updateAAD(byteArrayOf(if (left == 0L) 1 else 0))
            val plain = c.doFinal(buf, 0, n)
            out?.write(plain)
            index++
        }
    }

    private fun decryptFile(key: ByteArray, src: File, dst: File): String {
        val part = File(dst.path + ".part")
        try {
            DataInputStream(BufferedInputStream(FileInputStream(src), BUF)).use { input ->
                val h = readHeader(key, input)
                FileOutputStream(part).use { fos ->
                    val out = BufferedOutputStream(fos, BUF)
                    readChunks(h.fileKey, input, src.length() - h.dataStart, out)
                    out.flush()
                    fos.fd.sync()
                }
                // Only a fully verified file gets its real name
                if (!part.renameTo(dst)) {
                    dst.delete()
                    if (!part.renameTo(dst)) throw IllegalStateException("Can't write ${dst.path}")
                }
                return h.meta
            }
        } catch (e: Exception) {
            part.delete()
            throw e
        }
    }

    private fun readMeta(key: ByteArray, src: File): String =
        DataInputStream(BufferedInputStream(FileInputStream(src), BUF)).use { readHeader(key, it).meta }

    private fun verifyFile(key: ByteArray, src: File) {
        DataInputStream(BufferedInputStream(FileInputStream(src), BUF)).use { input ->
            val h = readHeader(key, input)
            readChunks(h.fileKey, input, src.length() - h.dataStart, null)
        }
    }

    private fun readKeyBlock(path: File): ByteArray =
        DataInputStream(FileInputStream(path)).use { input ->
            val magic = ByteArray(MAGIC_V2.size).also(input::readFully)
            require(magic.contentEquals(MAGIC_V2)) { "Not a vault file" }
            ByteArray(KEY_BLOCK).also(input::readFully)
        }

    /** After a passphrase change: the file's key block is fixed-size, so rewrite it in place. */
    private fun setKeyBlock(path: File, keyBlock: ByteArray) {
        require(keyBlock.size == KEY_BLOCK)
        RandomAccessFile(path, "rw").use { f ->
            val magic = ByteArray(MAGIC_V2.size)
            f.readFully(magic)
            require(magic.contentEquals(MAGIC_V2)) { "Not a vault file" }
            f.write(keyBlock)
            f.fd.sync()
        }
    }

    // --- Old format ("NFILE_VAULT_V1", XOR with SHA-256 of the 4-digit PIN) ---

    /**
     * Re-encrypts a V1 file as V2 at [dst] without writing the plaintext anywhere.
     * Returns the V1 file's metadata JSON. [dst] is complete or absent.
     */
    private fun migrateV1(pin: String, key: ByteArray, keyBlock: ByteArray, src: File, dst: File): String {
        val hash = MessageDigest.getInstance("SHA-256").digest(pin.toByteArray(Charsets.UTF_8))
        fun xorKey(i: Int) = (hash[i % hash.size].toInt() and 0xFF) xor (i and 0xFF)

        DataInputStream(BufferedInputStream(FileInputStream(src), BUF)).use { input ->
            val magic = ByteArray(MAGIC_V1.size).also(input::readFully)
            require(magic.contentEquals(MAGIC_V1)) { "Not an old vault file" }
            val metaLen = input.readInt()
            require(metaLen in 1..1_000_000) { "Damaged vault file" }
            val meta = ByteArray(metaLen).also(input::readFully)
            for (i in meta.indices) meta[i] = (meta[i].toInt() xor xorKey(i)).toByte()
            val metaStr = String(meta, Charsets.UTF_8)
            // The PIN was checked against the stored hash, so this only fails on a damaged file
            val size = Regex("\"size\"\\s*:\\s*(\\d+)").find(metaStr)?.groupValues?.get(1)?.toLong()
                ?: throw IllegalStateException("Damaged vault file")
            val scrambled = minOf(V1_SCRAMBLE.toLong(), size).toInt()
            val dataLen = src.length() - MAGIC_V1.size - 4 - metaLen
            require(dataLen == size) { "Damaged vault file (size)" }

            // Undo the XOR on the first bytes while streaming
            val plain = object : InputStream() {
                var pos = 0L
                override fun read(): Int {
                    val b = input.read()
                    if (b < 0) return -1
                    val r = if (pos < scrambled) b xor xorKey(pos.toInt()) else b
                    pos++
                    return r
                }
                override fun read(b: ByteArray, off: Int, len: Int): Int {
                    val n = input.read(b, off, len)
                    if (n <= 0) return n
                    var i = 0
                    while (i < n && pos + i < scrambled) {
                        b[off + i] = (b[off + i].toInt() xor xorKey((pos + i).toInt())).toByte()
                        i++
                    }
                    pos += n
                    return n
                }
            }
            writeV2(key, keyBlock, dst, metaStr) { plain }
            return metaStr
        }
    }

    // --- Helpers --------------------------------------------------------------

    private fun chunkNonce(index: Long): ByteArray {
        val n = ByteArray(12)
        for (i in 0 until 8) n[11 - i] = (index ushr (8 * i)).toByte()
        return n
    }

    private fun u32(v: Int) = byteArrayOf((v ushr 24).toByte(), (v ushr 16).toByte(), (v ushr 8).toByte(), v.toByte())

    private fun readU32(b: ByteArray, off: Int) =
        ((b[off].toInt() and 0xFF) shl 24) or ((b[off + 1].toInt() and 0xFF) shl 16) or
            ((b[off + 2].toInt() and 0xFF) shl 8) or (b[off + 3].toInt() and 0xFF)

    private fun readFully(input: InputStream, buf: ByteArray, len: Int = buf.size): Int {
        var total = 0
        while (total < len) {
            val n = input.read(buf, total, len - total)
            if (n < 0) break
            total += n
        }
        return total
    }

    companion object {
        private const val TAG = 16
        private const val LOG_TAG = "VaultBridge"
        private val NOT_IMPLEMENTED = Any()
        const val CHANNEL = "dev.aesophor.filemanager/vault"
        private const val GCM = "AES/GCM/NoPadding"
        private const val BUF = 256 * 1024
        private const val CHUNK = 64 * 1024
        private const val KEY_BLOCK = 80
        private const val FILE_KEY_BLOCK = 60
        private const val V1_SCRAMBLE = 8192
        private const val TARGET_MS = 1000L
        private const val MIN_ITERATIONS = 210_000
        private const val MAX_ITERATIONS = 2_000_000
        private val MAGIC_V1 = "NFILE_VAULT_V1".toByteArray(Charsets.US_ASCII)
        private val MAGIC_V2 = "NFILE_VAULT_V2".toByteArray(Charsets.US_ASCII)
    }
}
