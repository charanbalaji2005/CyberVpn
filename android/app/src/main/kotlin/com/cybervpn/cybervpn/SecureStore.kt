package com.cybervpn.cybervpn

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Small encrypted-file store. AES-256-GCM with a key that lives in the
 * Android Keystore (hardware-backed on most phones, never exportable).
 *
 * File format: [0x01][ivLen][iv][ciphertext+tag]
 */
object SecureStore {
    private const val ALIAS = "cybervpn_store_v1"
    private const val VERSION: Byte = 1

    @Synchronized
    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore")
        ks.load(null)
        val existing = ks.getKey(ALIAS, null)
        if (existing is SecretKey) return existing
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(
                ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build()
        )
        return gen.generateKey()
    }

    @Synchronized
    fun write(ctx: Context, name: String, text: String) {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val iv = cipher.iv
        val ct = cipher.doFinal(text.toByteArray(Charsets.UTF_8))
        val out = ByteArray(2 + iv.size + ct.size)
        out[0] = VERSION
        out[1] = iv.size.toByte()
        System.arraycopy(iv, 0, out, 2, iv.size)
        System.arraycopy(ct, 0, out, 2 + iv.size, ct.size)

        val dest = File(ctx.filesDir, name)
        val tmp = File(ctx.filesDir, "$name.tmp")
        tmp.writeBytes(out)
        if (!tmp.renameTo(dest)) {
            dest.writeBytes(out)
            tmp.delete()
        }
    }

    @Synchronized
    fun delete(ctx: Context, name: String) {
        val f = File(ctx.filesDir, name)
        if (f.exists() && !f.delete()) throw java.io.IOException("Could not delete saved data.")
    }

    /** Decrypted text, or null if missing. An unreadable file is set aside. */
    @Synchronized
    fun read(ctx: Context, name: String): String? {
        val f = File(ctx.filesDir, name)
        if (!f.isFile) return null
        return try {
            val data = f.readBytes()
            require(data.size > 2 && data[0] == VERSION) { "unknown format" }
            val ivLen = data[1].toInt() and 0xFF
            val iv = data.copyOfRange(2, 2 + ivLen)
            val ct = data.copyOfRange(2 + ivLen, data.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(ct), Charsets.UTF_8)
        } catch (e: Exception) {
            // Key lost (e.g. device restore) or file damaged: keep it aside, start clean.
            f.renameTo(File(ctx.filesDir, "$name.unreadable"))
            null
        }
    }
}
