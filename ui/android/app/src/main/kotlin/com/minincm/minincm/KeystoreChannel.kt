package com.minincm.minincm

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * Keystore 凭据后端(通道层, 问题 1 起改为"主密钥 + Rust 单文件加密后端").
 *
 * - 密钥: Android Keystore 里 AES-256-GCM, alias `minincm-cred-v1`,
 *   不设 setUserAuthenticationRequired(后台/无感读取).
 * - 主密钥: `masterKey()` 生成/解包 32 字节随机主密钥(以 Keystore 密钥 AES-GCM
 *   包在 `filesDir/cred/master.key`), 以 64 位十六进制交给 Dart → Rust. Rust 用它
 *   加解密 `<dataDir>/credentials.android` 单文件(见 ncm-service credential_android).
 * - 旧数据迁移: `list/get` 仍可读旧 `filesDir/cred/<key>.bin`; `clearLegacy()`
 *   在新文件合并成功后删除旧 `.bin` 文件.
 * - 失效语义: 清数据/备份恢复导致密钥丢失或解密失败时, 一律删文件并回
 *   null / false, 绝不把异常抛到 Dart.
 * - 不打任何含明文的日志; 已由 Dart CredentialSync 接线(启动主密钥激活 / 迁移,
 *   主路径不再经 Dart drainPending 落盘).
 */
object KeystoreChannel {
    private const val CHANNEL = "ncm/keystore"
    private const val KEY_ALIAS = "minincm-cred-v1"
    private const val ANDROID_KEYSTORE = "AndroidKeyStore"
    private const val TRANSFORMATION = "AES/GCM/NoPadding"
    private const val IV_LEN = 12
    private const val TAG_BITS = 128
    private const val MASTER_KEY_LEN = 32
    private const val MASTER_KEY_FILE = "master.key"

    fun register(messenger: FlutterEngine, context: Context) {
        val channel = MethodChannel(messenger.dartExecutor.binaryMessenger, CHANNEL)
        channel.setMethodCallHandler { call, result ->
            val args = call.arguments as? Map<*, *>
            val key = args?.get("key") as? String
            try {
                when (call.method) {
                    "put" -> {
                        val value = args?.get("value") as? String
                        if (key.isNullOrEmpty() || value == null) {
                            result.error("bad_args", "key/value missing", null)
                        } else {
                            result.success(put(context, key, value))
                        }
                    }
                    "get" -> {
                        if (key.isNullOrEmpty()) {
                            result.error("bad_args", "key missing", null)
                        } else {
                            result.success(get(context, key))
                        }
                    }
                    "remove" -> {
                        if (key.isNullOrEmpty()) {
                            result.error("bad_args", "key missing", null)
                        } else {
                            result.success(remove(context, key))
                        }
                    }
                    "list" -> result.success(listKeys(context))
                    "available" -> result.success(available())
                    "masterKey" -> result.success(masterKey(context))
                    "clearLegacy" -> result.success(clearLegacy(context))
                    else -> result.notImplemented()
                }
            } catch (e: Exception) {
                // 兜底: 任何 Keystore/IO 异常都不抛到 Dart, 按失效处理
                when (call.method) {
                    "get", "masterKey" -> result.success(null)
                    "list" -> result.success(emptyList<String>())
                    else -> result.success(false)
                }
            }
        }
    }

    private fun credDir(context: Context): File = File(context.filesDir, "cred")

    private fun fileFor(context: Context, key: String): File {
        // key 来自 Dart, 只允许文件名安全字符, 其余替换成 _ 防路径穿越
        val safe = key.replace(Regex("[^A-Za-z0-9._-]"), "_")
        return File(credDir(context), "$safe.bin")
    }

    /// 现存旧凭据 key 列表(去 .bin 后缀), 供启动迁移读取.
    /// 只回文件名, 不含任何明文; master.key 不匹配 .bin 不会被列出.
    @Synchronized
    private fun listKeys(context: Context): List<String> = try {
        val dir = credDir(context)
        (dir.listFiles() ?: emptyArray())
            .filter { it.isFile && it.name.endsWith(".bin") }
            .map { it.name.removeSuffix(".bin") }
    } catch (e: Exception) {
        emptyList()
    }

    @Synchronized
    private fun obtainKey(): SecretKey? = try {
        val ks = KeyStore.getInstance(ANDROID_KEYSTORE).apply { load(null) }
        (ks.getEntry(KEY_ALIAS, null) as? KeyStore.SecretKeyEntry)?.secretKey
            ?: run {
                val gen = KeyGenerator.getInstance(
                    KeyProperties.KEY_ALGORITHM_AES,
                    ANDROID_KEYSTORE,
                )
                gen.init(
                    KeyGenParameterSpec.Builder(
                        KEY_ALIAS,
                        KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                    )
                        .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                        .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                        .setKeySize(256)
                        .build(),
                )
                gen.generateKey()
            }
    } catch (e: Exception) {
        null
    }

    fun available(): Boolean = try {
        obtainKey() != null
    } catch (e: Exception) {
        false
    }

    /// Keystore 包住的 32 字节主密钥(64 位十六进制). 失败/不可用返回 null.
    /// 已有 master.key 但解不开(密钥换代/损坏)时删掉重建, 等价"清数据"语义.
    @Synchronized
    private fun masterKey(context: Context): String? {
        val wrapping = obtainKey() ?: return null
        val dir = credDir(context)
        if (!dir.exists()) dir.mkdirs()
        val file = File(dir, MASTER_KEY_FILE)
        if (file.isFile) {
            val raw = readBytes(file)
            val plain = raw?.let { decryptBlob(wrapping, it) }
            if (plain != null && plain.size == MASTER_KEY_LEN) {
                return hex(plain)
            }
            file.delete()
        }
        val fresh = ByteArray(MASTER_KEY_LEN).also { SecureRandom().nextBytes(it) }
        val blob = encryptBlob(wrapping, fresh) ?: return null
        if (!writeBlob(file, blob)) return null
        return hex(fresh)
    }

    /// 新凭据文件合并成功后删掉旧每键 `.bin` 文件(含遗留 tmp). 返回是否无异常.
    @Synchronized
    private fun clearLegacy(context: Context): Boolean = try {
        val dir = credDir(context)
        (dir.listFiles() ?: emptyArray())
            .filter {
                it.isFile &&
                    (it.name.endsWith(".bin") || it.name.endsWith(".bin.tmp"))
            }
            .forEach { it.delete() }
        true
    } catch (e: Exception) {
        false
    }

    @Synchronized
    private fun put(context: Context, key: String, value: String): Boolean {
        val wrapping = obtainKey() ?: return false
        val blob = encryptBlob(wrapping, value.toByteArray(Charsets.UTF_8)) ?: return false
        val dir = credDir(context)
        if (!dir.exists()) dir.mkdirs()
        return writeBlob(fileFor(context, key), blob)
    }

    @Synchronized
    private fun get(context: Context, key: String): String? {
        val f = fileFor(context, key)
        if (!f.isFile) return null
        val blob = readBytes(f) ?: return null
        val wrapping = obtainKey()
        if (wrapping == null) {
            f.delete()
            return null
        }
        val plain = decryptBlob(wrapping, blob)
        if (plain == null) {
            // AEADBadTagException / KeyPermanentlyInvalidated = 密钥已换, 删掉旧密文
            f.delete()
            return null
        }
        return String(plain, Charsets.UTF_8)
    }

    @Synchronized
    private fun remove(context: Context, key: String): Boolean = try {
        fileFor(context, key).delete()
    } catch (e: Exception) {
        false
    }

    private fun encryptBlob(key: SecretKey, plain: ByteArray): ByteArray? = try {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        cipher.init(Cipher.ENCRYPT_MODE, key)
        val iv = cipher.iv
        val ct = cipher.doFinal(plain)
        iv + ct
    } catch (e: KeyPermanentlyInvalidatedException) {
        null
    } catch (e: Exception) {
        null
    }

    private fun decryptBlob(key: SecretKey, blob: ByteArray): ByteArray? {
        if (blob.size <= IV_LEN) return null
        return try {
            val cipher = Cipher.getInstance(TRANSFORMATION)
            cipher.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, blob, 0, IV_LEN))
            cipher.doFinal(blob, IV_LEN, blob.size - IV_LEN)
        } catch (e: KeyPermanentlyInvalidatedException) {
            null
        } catch (e: Exception) {
            null
        }
    }

    private fun readBytes(file: File): ByteArray? = try {
        if (file.isFile) file.readBytes() else null
    } catch (e: Exception) {
        null
    }

    private fun writeBlob(out: File, blob: ByteArray): Boolean = try {
        val dir = out.parentFile ?: return false
        if (!dir.exists()) dir.mkdirs()
        val tmp = File(dir, out.name + ".tmp")
        tmp.outputStream().use { s -> s.write(blob) }
        if (tmp.renameTo(out)) {
            true
        } else {
            out.delete()
            tmp.renameTo(out)
        }
    } catch (e: Exception) {
        false
    }

    private fun hex(bytes: ByteArray): String {
        val sb = StringBuilder(bytes.size * 2)
        for (b in bytes) {
            val v = b.toInt() and 0xFF
            sb.append("0123456789abcdef"[v ushr 4])
            sb.append("0123456789abcdef"[v and 0x0F])
        }
        return sb.toString()
    }
}
