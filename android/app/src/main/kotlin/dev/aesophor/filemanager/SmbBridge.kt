package dev.aesophor.filemanager

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.os.Handler
import android.os.Looper
import android.util.Log
import com.hierynomus.msdtyp.AccessMask
import com.hierynomus.msfscc.FileAttributes
import com.hierynomus.mssmb2.SMB2CreateDisposition
import com.hierynomus.mssmb2.SMB2ShareAccess
import com.hierynomus.security.bc.BCSecurityProvider
import com.hierynomus.smbj.SMBClient
import com.hierynomus.smbj.SmbConfig
import com.hierynomus.smbj.auth.AuthenticationContext
import com.hierynomus.smbj.connection.Connection
import com.hierynomus.mssmb2.messages.SMB2Echo
import com.hierynomus.mssmb2.SMB2Packet
import com.hierynomus.smbj.session.Session
import com.hierynomus.smbj.share.DiskShare
import com.rapid7.client.dcerpc.mssrvs.ServerService
import com.rapid7.client.dcerpc.transport.SMBTransportFactories
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.Socket
import javax.net.SocketFactory
import java.util.EnumSet
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger

/**
 * Real SMB2/3 client (smbj) exposed to Dart on `dev.aesophor.filemanager/smb`.
 *
 * Paths from Dart are `/share/dir/file`; `/` is the share list.
 */
class SmbBridge(private val context: Context, messenger: BinaryMessenger) {
    private class SmbSession(
        val client: SMBClient,
        var connection: Connection,
        var session: Session,
        private val auth: AuthenticationContext,
        private val host: String,
        private val port: Int,
        /** Encryption "require": every new session must be encrypted too. */
        private val requireEncryption: Boolean,
        val executor: ExecutorService,
    ) {
        /** New session on [connection], checked against [requireEncryption]. */
        fun login(): Session {
            val s = connection.authenticate(auth)
            if (requireEncryption && !runCatching { s.shouldEncryptData() }.getOrDefault(false)) {
                runCatching { s.close() }
                throw IllegalStateException("The server didn't agree to encrypt the connection")
            }
            return s
        }

        /** Last time a request went through, for [ensureAlive]. */
        var lastUsed = System.currentTimeMillis()

        /**
         * After a quiet spell the TCP connection may be gone without either side
         * noticing (a VPN or NAT drops idle flows): the next request would hang for
         * the full 15 s timeout and fail. Ping the server first (SMB2 ECHO, 3 s);
         * if it doesn't answer, reconnect and log in again before running the call.
         */
        fun ensureAlive() {
            val now = System.currentTimeMillis()
            val idle = now - lastUsed
            lastUsed = now
            if (idle < IDLE_PROBE_MS && connection.isConnected) return
            val alive = connection.isConnected && runCatching {
                connection.send<SMB2Packet>(SMB2Echo(connection.negotiatedProtocol.dialect))
                    .get(ECHO_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            }.isSuccess
            if (alive) return
            Log.i("SmbBridge", "Connection idle ${idle / 1000}s and not answering; reconnecting")
            shares.clear()
            openedAt.clear()
            runCatching { connection.close(true) }
            connection = client.connect(host, port)
            session = login()
            lastUsed = System.currentTimeMillis()
        }

        /**
         * Keep-alive ping (runs on [executor], between calls). Something on the
         * path (the VPN) drops a connection after ~15 s without traffic; an ECHO
         * every [KEEPALIVE_MS] keeps it open. When the ping gets no answer, close
         * the connection so the next call reconnects at once instead of hanging.
         */
        fun keepAlive() {
            if (!connection.isConnected) return
            val ok = runCatching {
                connection.send<SMB2Packet>(SMB2Echo(connection.negotiatedProtocol.dialect))
                    .get(ECHO_TIMEOUT_MS, TimeUnit.MILLISECONDS)
            }.isSuccess
            if (!ok) {
                Log.i("SmbBridge", "Keep-alive got no answer; dropping the connection")
                shares.clear()
                openedAt.clear()
                runCatching { connection.close(true) }
            }
        }

        val shares = HashMap<String, DiskShare>()
        /** When each share's tree connect was (re)opened, for [needsFreshListing]. */
        val openedAt = HashMap<String, Long>()
        /** Shares this app changed since their last fresh listing. */
        val dirty = HashSet<String>()

        fun share(name: String): DiskShare {
            val cached = shares[name]
            if (cached != null && cached.isConnected) return cached
            val s = openShare(name)
            shares[name] = s
            openedAt[name] = System.currentTimeMillis()
            return s
        }

        /**
         * Reopen the tree connect before listing only when this app changed the
         * share, or the last reopen is older than [FRESH_LISTING_MS] (changes made
         * elsewhere). Reopening on every listing made some servers (Synology)
         * stall or drop the connection on TREE_CONNECT.
         */
        fun needsFreshListing(name: String): Boolean =
            name in dirty || System.currentTimeMillis() - (openedAt[name] ?: 0L) > FRESH_LISTING_MS

        /**
         * smbj returns the existing tree connect for a share name, and a closed one
         * only leaves its table shortly after close() (event bus). Wait until a live
         * one comes back instead of using the closed one (hangs / "already closed").
         */
        fun openShare(name: String): DiskShare {
            repeat(20) {
                val s = session.connectShare(name) as? DiskShare
                    ?: throw IllegalArgumentException("\"$name\" is not a disk share")
                if (s.isConnected) return s
                Thread.sleep(25)
            }
            // The closed tree connect is still in this session's table (its
            // disconnect hasn't been processed yet): log in again on the same TCP
            // connection; a new session has an empty table, so the share reopens.
            Log.i("SmbBridge", "Share \"$name\" still closing; starting a new session")
            val old = session
            session = login()
            shares.clear()
            openedAt.clear()
            runCatching { old.close() }
            val s = session.connectShare(name) as? DiskShare
                ?: throw IllegalArgumentException("\"$name\" is not a disk share")
            if (s.isConnected) return s
            throw IllegalStateException("Could not reopen share \"$name\"")
        }

        fun close() {
            shares.values.forEach { runCatching { it.close() } }
            runCatching { session.close() }
            runCatching { connection.close() }
            runCatching { client.close() }
            executor.shutdownNow()
        }
    }

    private val channel = MethodChannel(messenger, CHANNEL)
    private val main = Handler(Looper.getMainLooper())
    private val sessions = ConcurrentHashMap<Int, SmbSession>()
    private val nextId = AtomicInteger(1)
    private val connectExecutor = Executors.newCachedThreadPool()

    private val keepAliveTimer = Executors.newSingleThreadScheduledExecutor()

    init {
        channel.setMethodCallHandler { call, result -> handle(call, result) }
        // Ping sessions used in the last few minutes (see SmbSession.keepAlive)
        keepAliveTimer.scheduleWithFixedDelay({
            val now = System.currentTimeMillis()
            for (s in sessions.values) {
                if (now - s.lastUsed < KEEPALIVE_FOR_MS) {
                    runCatching { s.executor.execute { runCatching { s.keepAlive() } } }
                }
            }
        }, KEEPALIVE_MS, KEEPALIVE_MS, TimeUnit.MILLISECONDS)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        if (call.method == "connect") {
            connectExecutor.execute { reply(result) { connect(call) } }
            return
        }
        val id = call.argument<Int>("id")
        val s = id?.let { sessions[it] }
        if (call.method == "disconnect") {
            if (id != null) sessions.remove(id)
            if (s != null) connectExecutor.execute { s.close() }
            result.success(null)
            return
        }
        if (s == null) {
            result.error("SMB_ERROR", "SMB not connected", null)
            return
        }
        val path = call.argument<String>("path") ?: "/"
        val (shareName, inner) = split(path)
        s.executor.execute {
            reply(result) {
                s.ensureAlive()
                when (call.method) {
                    "list" -> {
                        when {
                            shareName == null -> listShares(s)
                            s.needsFreshListing(shareName) -> listFresh(s, shareName, inner)
                            else -> listDir(s.share(shareName), inner)
                        }
                    }
                    "mkdir" -> {
                        requireShare(shareName, "create a folder").let { s.share(it).mkdir(inner); s.dirty.add(it) }
                        null
                    }
                    "delete" -> {
                        val name = requireShare(shareName, "delete")
                        require(inner.isNotEmpty()) { "Cannot delete a share" }
                        s.dirty.add(name)
                        if (call.argument<Boolean>("isDir") == true) deleteFolder(s, name, inner) else s.share(name).rm(inner)
                        null
                    }
                    "space" -> if (shareName == null) serverSpace(s) else {
                        val info = s.share(shareName).shareInformation
                        mapOf("total" to info.totalSpace, "free" to info.callerFreeSpace)
                    }
                    "rename" -> {
                        val share = s.share(requireShare(shareName, "rename"))
                        require(inner.isNotEmpty()) { "Cannot rename a share" }
                        val (toShare, toInner) = split(call.argument<String>("to") ?: "")
                        require(toShare == shareName && toInner.isNotEmpty()) { "Can only rename within the same share" }
                        share.open(
                            inner, EnumSet.of(AccessMask.DELETE, AccessMask.GENERIC_READ), null,
                            SMB2ShareAccess.ALL, SMB2CreateDisposition.FILE_OPEN, null,
                        ).use { it.rename(toInner, false) }
                        s.dirty.add(shareName!!)
                        null
                    }
                    "download" -> {
                        download(s, s.share(requireShare(shareName, "download")), inner,
                            call.argument<String>("local")!!, call.argument<Int>("transferId")!!)
                        null
                    }
                    "upload" -> {
                        val name = requireShare(shareName, "upload")
                        s.dirty.add(name)
                        upload(s, s.share(name), inner, call.argument<String>("local")!!, call.argument<Int>("transferId")!!)
                        null
                    }
                    else -> throw UnsupportedOperationException(call.method)
                }
            }
        }
    }

    private fun reply(result: MethodChannel.Result, block: () -> Any?) {
        try {
            val value = block()
            main.post { result.success(value) }
        } catch (e: Throwable) {
            Log.w(TAG, "SMB call failed", e)
            val root = generateSequence(e) { it.cause }.last()
            val msg = buildString {
                append(e.message ?: e.javaClass.simpleName)
                if (root !== e) append(" (cause: ${root.javaClass.simpleName}: ${root.message})")
            }
            main.post { result.error("SMB_ERROR", msg, null) }
        }
    }

    private fun connect(call: MethodCall): Int {
        val host = call.argument<String>("host")!!
        val port = call.argument<Int>("port") ?: 445
        val user = call.argument<String>("username") ?: ""
        val pass = call.argument<String>("password") ?: ""
        val encryption = call.argument<String>("encryption") ?: "prefer"

        val builder = SmbConfig.builder()
        // If Wi-Fi has no internet, Android routes app traffic over mobile data
        // and a LAN address (192.168.x.x) is unreachable. Bind to the network
        // whose subnet contains the server instead.
        localNetworkSocketFactory(host)?.let { builder.withSocketFactory(it) }
        val config = builder
            .withSecurityProvider(BCSecurityProvider())
            // Ask for SMB3 encryption (AES-CCM / GCM): used whenever the server
            // supports it; SMB 2-only servers still work, unencrypted. "off"
            // doesn't ask (a server that requires encryption still gets it).
            .withEncryptData(encryption != "off")
            // Fail within ~15 s on a flaky network instead of hanging for 30+ s
            .withTimeout(15, TimeUnit.SECONDS)
            .withSoTimeout(15, TimeUnit.SECONDS)
            .build()
        val client = SMBClient(config)
        try {
            val connection = client.connect(host, port)
            // "DOMAIN\user" or "user@domain" are both accepted.
            var domain = ""
            var name = user
            if (user.contains('\\')) {
                domain = user.substringBefore('\\'); name = user.substringAfter('\\')
            }
            val auth = if (name.isEmpty()) AuthenticationContext.guest()
                else AuthenticationContext(name, pass.toCharArray(), domain)
            val session = connection.authenticate(auth)
            val encrypted = runCatching { session.shouldEncryptData() }.getOrDefault(false)
            Log.i(TAG, "Connected to $host: ${connection.negotiatedProtocol.dialect}, encrypted=$encrypted")
            if (encryption == "require" && !encrypted) {
                runCatching { session.close() }
                throw IllegalStateException(
                    "This server didn't agree to encrypt the connection " +
                        "(${connection.negotiatedProtocol.dialect}; SMB3 with encryption is needed). " +
                        "Set Encryption to Prefer to connect without it.",
                )
            }
            val id = nextId.getAndIncrement()
            sessions[id] = SmbSession(
                client, connection, session, auth, host, port, encryption == "require", Executors.newSingleThreadExecutor(),
            )
            return id
        } catch (e: Throwable) {
            runCatching { client.close() }
            throw e
        }
    }

    /** Socket factory of the network (e.g. Wi-Fi) whose subnet contains [host], or null. */
    private fun localNetworkSocketFactory(host: String): SocketFactory? {
        val target = runCatching { InetAddress.getByName(host) }.getOrNull() ?: return null
        val cm = context.getSystemService(ConnectivityManager::class.java) ?: return null
        @Suppress("DEPRECATION")
        for (network in cm.allNetworks) {
            val lp = cm.getLinkProperties(network) ?: continue
            for (la in lp.linkAddresses) {
                if (sameSubnet(la.address, target, la.prefixLength)) return PreferNetworkSocketFactory(network)
            }
        }
        return null
    }

    /**
     * Binds sockets to [network] when allowed. A non-bypassable VPN (e.g. AdGuard)
     * refuses the bind with EPERM; then the socket just uses normal routing.
     */
    private class PreferNetworkSocketFactory(private val network: Network) : SocketFactory() {
        override fun createSocket(): Socket = Socket().also { s ->
            try {
                network.bindSocket(s)
            } catch (e: Exception) {
                Log.i(TAG, "Not binding SMB socket to $network: ${e.message}")
            }
        }

        override fun createSocket(host: String, port: Int): Socket =
            createSocket().also { it.connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS) }

        override fun createSocket(host: String, port: Int, localHost: InetAddress, localPort: Int): Socket =
            createSocket().also {
                it.bind(InetSocketAddress(localHost, localPort))
                it.connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS)
            }

        override fun createSocket(host: InetAddress, port: Int): Socket =
            createSocket().also { it.connect(InetSocketAddress(host, port), CONNECT_TIMEOUT_MS) }

        override fun createSocket(address: InetAddress, port: Int, localAddress: InetAddress, localPort: Int): Socket =
            createSocket().also {
                it.bind(InetSocketAddress(localAddress, localPort))
                it.connect(InetSocketAddress(address, port), CONNECT_TIMEOUT_MS)
            }
    }

    private fun sameSubnet(a: InetAddress, b: InetAddress, prefix: Int): Boolean {
        val x = a.address
        val y = b.address
        if (x.size != y.size || prefix <= 0) return false
        var bits = prefix
        for (i in x.indices) {
            if (bits <= 0) return true
            val mask = if (bits >= 8) 0xFF else (0xFF shl (8 - bits)) and 0xFF
            if ((x[i].toInt() and mask) != (y[i].toInt() and mask)) return false
            bits -= 8
        }
        return true
    }

    private fun listShares(s: SmbSession): List<Map<String, Any>> {
        val shares = try {
            ServerService(SMBTransportFactories.SRVSVC.getTransport(s.session)).shares1
        } catch (e: Exception) {
            throw IllegalStateException(
                "This server doesn't allow listing its shares. Add the connection again " +
                    "and type the share name in \"Share / Folder\" (e.g. /photos).", e)
        }
        val now = System.currentTimeMillis()
        return shares
            // type 0 = STYPE_DISKTREE; high bit = STYPE_SPECIAL (admin shares)
            .filter { it.type == 0 && !it.netName.endsWith("$") }
            .map { mapOf("name" to it.netName, "isDir" to true, "size" to 0L, "mtimeMs" to now) }
            .sortedBy { (it["name"] as String).lowercase() }
    }

    /**
     * Lists through a new tree connection that is closed right after. macOS's SMB
     * server keeps serving the old listing on an already-open share connection, so
     * folders created from this app didn't show up until reconnecting.
     */
    private fun listFresh(s: SmbSession, shareName: String, inner: String): List<Map<String, Any>> {
        // smbj hands back an already-open tree connect with the same name: close it
        // first, then keep the new one for the following operations.
        s.shares.remove(shareName)?.let { runCatching { it.close() } }
        val share = s.openShare(shareName)
        s.shares[shareName] = share
        s.openedAt[shareName] = System.currentTimeMillis()
        s.dirty.remove(shareName)
        return listDir(share, inner)
    }

    /**
     * Space for the whole server (a connection opened at the share list): each
     * volume counted once. Shares on the same volume report the same total / free,
     * so those pairs are de-duplicated before adding up. Null if no share answers.
     */
    private fun serverSpace(s: SmbSession): Map<String, Long>? {
        val volumes = LinkedHashSet<Pair<Long, Long>>()
        for (share in listShares(s).take(16)) {
            runCatching {
                val info = s.share(share["name"] as String).shareInformation
                if (info.totalSpace > 0) volumes.add(info.totalSpace to info.callerFreeSpace)
            }
        }
        if (volumes.isEmpty()) return null
        return mapOf("total" to volumes.sumOf { it.first }, "free" to volumes.sumOf { it.second })
    }

    /** Closes the cached tree connect and opens a new one (see [listFresh]). */
    private fun freshShare(s: SmbSession, shareName: String): DiskShare {
        s.shares.remove(shareName)?.let { runCatching { it.close() } }
        return s.openShare(shareName).also {
            s.shares[shareName] = it
            s.openedAt[shareName] = System.currentTimeMillis()
        }
    }

    /**
     * Deletes a folder and everything in it, then checks through a fresh tree
     * connect that it is really gone (macOS's server keeps serving old listings on
     * an open one, and a folder moved off the share could be left behind empty).
     * Retries a few times before reporting an error.
     */
    private fun deleteFolder(s: SmbSession, shareName: String, inner: String) {
        repeat(4) { attempt ->
            val share = if (attempt == 0) s.share(shareName) else freshShare(s, shareName)
            if (attempt > 0 && !share.folderExists(inner)) return
            deleteTree(share, inner)
            if (!freshShare(s, shareName).folderExists(inner)) return
            Thread.sleep(400L * (attempt + 1))
        }
        throw IllegalStateException("The server didn't remove the folder \"${inner.substringAfterLast('\\')}\"")
    }

    private fun deleteTree(share: DiskShare, path: String) {
        val dirBit = FileAttributes.FILE_ATTRIBUTE_DIRECTORY.value
        for (e in share.list(path)) {
            val name = e.fileName
            if (name == "." || name == "..") continue
            val child = "$path\\$name"
            if (e.fileAttributes and dirBit != 0L) deleteTree(share, child) else share.rm(child)
        }
        share.rmdir(path, false)
    }

    private fun listDir(share: DiskShare, inner: String): List<Map<String, Any>> {
        val dirBit = FileAttributes.FILE_ATTRIBUTE_DIRECTORY.value
        return share.list(inner)
            .filter { it.fileName != "." && it.fileName != ".." }
            .map {
                mapOf(
                    "name" to it.fileName,
                    "isDir" to (it.fileAttributes and dirBit != 0L),
                    "size" to it.endOfFile,
                    "mtimeMs" to it.lastWriteTime.toEpochMillis(),
                )
            }
    }

    private fun download(s: SmbSession, share: DiskShare, inner: String, local: String, transferId: Int) {
        val chunk = s.connection.negotiatedProtocol.maxReadSize.coerceIn(MIN_CHUNK, MAX_CHUNK)
        share.openFile(
            inner, EnumSet.of(AccessMask.GENERIC_READ), null,
            EnumSet.of(SMB2ShareAccess.FILE_SHARE_READ), SMB2CreateDisposition.FILE_OPEN, null,
        ).use { f ->
            // Read exactly endOfFile bytes at explicit offsets: no read-ahead past EOF.
            val total = f.fileInformation.standardInformation.endOfFile
            val out = File(local)
            out.parentFile?.mkdirs()
            val buf = ByteArray(chunk)
            var done = 0L
            val reporter = ProgressReporter(transferId, total)
            FileOutputStream(out).use { output ->
                while (done < total) {
                    val n = f.read(buf, done, 0, minOf(chunk.toLong(), total - done).toInt())
                    if (n <= 0) break
                    output.write(buf, 0, n)
                    done += n
                    reporter.update(done)
                }
            }
            // Ended early (the file shrank, or the server stopped answering
            // reads): not a complete copy
            if (done < total) throw java.io.IOException("${inner.substringAfterLast('\\')} ended after $done of $total bytes")
            reporter.finish(done)
        }
    }

    private fun upload(s: SmbSession, share: DiskShare, inner: String, local: String, transferId: Int) {
        val src = File(local)
        if (!src.exists()) throw IllegalArgumentException("Local file not found: $local")
        val chunk = s.connection.negotiatedProtocol.maxWriteSize.coerceIn(MIN_CHUNK, MAX_CHUNK)
        val total = src.length()
        share.openFile(
            inner, EnumSet.of(AccessMask.GENERIC_WRITE), null,
            EnumSet.noneOf(SMB2ShareAccess::class.java), SMB2CreateDisposition.FILE_OVERWRITE_IF, null,
        ).use { f ->
            val buf = ByteArray(chunk)
            var done = 0L
            val reporter = ProgressReporter(transferId, total)
            FileInputStream(src).use { input ->
                while (true) {
                    val n = input.read(buf)
                    if (n < 0) break
                    var off = 0
                    while (off < n) {
                        val w = f.write(buf, done + off, off, n - off).toInt()
                        if (w <= 0) throw java.io.IOException("SMB write returned $w")
                        off += w
                    }
                    done += n
                    reporter.update(done)
                }
            }
            reporter.finish(done)
        }
    }

    /** Posts progress to Dart at most ~10 times a second. */
    private inner class ProgressReporter(private val transferId: Int, private val total: Long) {
        private var lastReport = 0L
        fun update(done: Long) {
            val now = System.currentTimeMillis()
            if (now - lastReport >= 100) {
                lastReport = now
                progress(transferId, done, total)
            }
        }
        fun finish(done: Long) = progress(transferId, done, total)
    }

    private fun progress(transferId: Int, done: Long, total: Long) {
        main.post {
            channel.invokeMethod("progress", mapOf("transferId" to transferId, "done" to done, "total" to total))
        }
    }

    private fun requireShare(shareName: String?, action: String): String =
        shareName ?: throw IllegalArgumentException("Open a share to $action")

    companion object {
        const val CHANNEL = "dev.aesophor.filemanager/smb"
        private const val TAG = "SmbBridge"
        private const val CONNECT_TIMEOUT_MS = 8000
        /** Max age of a share's tree connect before a listing reopens it. */
        private const val FRESH_LISTING_MS = 30_000L
        /** Quiet time after which a request first checks the connection (ECHO). */
        private const val IDLE_PROBE_MS = 8_000L
        /** Keep-alive ping interval, and how long after the last call to keep pinging. */
        private const val KEEPALIVE_MS = 10_000L
        private const val KEEPALIVE_FOR_MS = 5 * 60_000L
        private const val ECHO_TIMEOUT_MS = 3_000L
        private const val MIN_CHUNK = 64 * 1024
        private const val MAX_CHUNK = 1024 * 1024

        /** `/share/a/b` → ("share", "a\\b"); `/` → (null, ""). */
        fun split(path: String): Pair<String?, String> {
            val parts = path.split('/').filter { it.isNotEmpty() }
            if (parts.isEmpty()) return null to ""
            return parts[0] to parts.drop(1).joinToString("\\")
        }
    }
}
