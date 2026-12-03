package dev.aesophor.filemanager

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Encrypts saved connection passwords with an AES-256-GCM key that lives in the
 * Android Keystore (hardware-backed where available) and can't be exported: the
 * app only ever stores "v1:<base64(iv | ciphertext+tag)>". A copy of the app's
 * data (backup, adb, file browser on a rooted phone) can't be decrypted elsewhere.
 */
class SecretsBridge(messenger: BinaryMessenger) {
    init {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "seal" -> result.success(seal(call.argument<String>("plain") ?: ""))
                    "open" -> result.success(open(call.argument<String>("sealed") ?: ""))
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                Log.w(TAG, "${call.method} failed", e)
                result.error("SECRETS_ERROR", e.message, null)
            }
        }
    }

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        (ks.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        gen.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .setRandomizedEncryptionRequired(true)
                .build(),
        )
        return gen.generateKey()
    }

    private fun seal(plain: String): String {
        val cipher = Cipher.getInstance(TRANSFORM)
        cipher.init(Cipher.ENCRYPT_MODE, key()) // Keystore picks a random 12-byte IV
        val ct = cipher.doFinal(plain.toByteArray(Charsets.UTF_8))
        return PREFIX + Base64.encodeToString(cipher.iv + ct, Base64.NO_WRAP)
    }

    /** Null when [sealed] can't be decrypted here (key gone: data restored on another phone). */
    private fun open(sealed: String): String? {
        if (!sealed.startsWith(PREFIX)) return null
        val raw = Base64.decode(sealed.substring(PREFIX.length), Base64.NO_WRAP)
        if (raw.size <= IV_BYTES) return null
        val ks = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        val key = ks.getKey(ALIAS, null) as? SecretKey ?: return null
        return try {
            val cipher = Cipher.getInstance(TRANSFORM)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, raw, 0, IV_BYTES))
            String(cipher.doFinal(raw, IV_BYTES, raw.size - IV_BYTES), Charsets.UTF_8)
        } catch (e: Exception) {
            Log.w(TAG, "Can't decrypt a saved password", e)
            null
        }
    }

    companion object {
        const val CHANNEL = "dev.aesophor.filemanager/secrets"
        private const val TAG = "SecretsBridge"
        private const val KEYSTORE = "AndroidKeyStore"
        private const val ALIAS = "nfile_connection_passwords"
        private const val TRANSFORM = "AES/GCM/NoPadding"
        private const val IV_BYTES = 12
        private const val PREFIX = "v1:"
    }
}
