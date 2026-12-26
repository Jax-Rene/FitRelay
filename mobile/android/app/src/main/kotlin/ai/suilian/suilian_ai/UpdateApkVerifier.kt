package ai.suilian.suilian_ai

import android.content.Context
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.net.Uri
import android.os.Build
import androidx.core.content.pm.PackageInfoCompat
import java.io.File
import java.net.URI
import java.nio.file.Files
import java.nio.file.LinkOption
import java.security.MessageDigest
import java.util.Locale
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive

/**
 * Verifies private update APK files and external fallback download URLs before launching
 * installation permission settings, the system package installer, or an external browser.
 */
internal object UpdateApkVerifier {
    const val MAX_APK_SIZE_BYTES: Long = 256L * 1024L * 1024L
    private const val MAX_EXTERNAL_URL_LENGTH: Int = 2048
    private const val HASH_BUFFER_SIZE_BYTES: Int = 64 * 1024
    private const val UPDATES_DIR_NAME: String = "updates"
    private const val ARM64_V8A_ABI: String = "arm64-v8a"

    private val APK_FILENAME_REGEX = Regex("^FitRelay-([1-9][0-9]*)\\.apk$")
    private val SHA256_HEX_REGEX = Regex("^[0-9a-f]{64}$")

    enum class AbiLane(val prefix: Long) {
        RAW(0L),
        ARMEABI_V7A(1000L),
        ARM64_V8A(2000L),
        X86(3000L),
        X86_64(4000L),
    }

    data class ParsedVersion(
        val rawCode: Long,
        val abiLane: AbiLane,
        val logicalBuild: Long,
    )

    sealed class VerificationResult {
        data class Valid(val apkFile: File) : VerificationResult()
        data class Invalid(val code: String, val message: String) : VerificationResult()
    }

    private sealed class HashResult {
        class Success(val digest: ByteArray, val bytesRead: Long) : HashResult()
        object TooLarge : HashResult()
        object IoFailure : HashResult()
    }

    /**
     * Runs full integrity, package identity, signer set, version progression, and ABI lane checks
     * on a candidate update APK. Must be invoked on a background IO dispatcher.
     */
    suspend fun verifyCandidateApk(
        context: Context,
        rawPath: String,
        expectedSha256: String,
    ): VerificationResult {
        currentCoroutineContext().ensureActive()

        if (rawPath.isBlank() || rawPath.indexOf('\u0000') >= 0) {
            return VerificationResult.Invalid("INVALID_APK", "安装包路径无效")
        }

        val normalizedSha256 = normalizeSha256Hex(expectedSha256)
            ?: return VerificationResult.Invalid("INVALID_CHECKSUM", "安装包校验信息无效，请重新下载")

        val apkFile = resolvePrivateUpdateApk(context.cacheDir, rawPath)
            ?: return VerificationResult.Invalid("INVALID_APK", "找不到有效的安装包文件")

        val expectedFilenameVersionCode = parseApkFilenameVersionCode(apkFile.name)
            ?: return VerificationResult.Invalid("INVALID_APK", "找不到有效的安装包文件")

        val fileSize = try {
            Files.size(apkFile.toPath())
        } catch (_: Throwable) {
            return VerificationResult.Invalid("INVALID_APK", "找不到有效的安装包文件")
        }
        if (fileSize <= 0L) {
            safeDelete(apkFile)
            return VerificationResult.Invalid("INVALID_APK", "安装包已损坏，请重新下载")
        }
        if (fileSize > MAX_APK_SIZE_BYTES) {
            safeDelete(apkFile)
            return VerificationResult.Invalid("APK_TOO_LARGE", "安装包体积异常，无法安装")
        }

        val hashResult = computeSha256WithinLimit(apkFile, MAX_APK_SIZE_BYTES)
        val verifiedBytesRead = when (hashResult) {
            is HashResult.TooLarge -> {
                safeDelete(apkFile)
                return VerificationResult.Invalid("APK_TOO_LARGE", "安装包体积异常，无法安装")
            }
            is HashResult.IoFailure -> {
                return VerificationResult.Invalid("INVALID_APK", "无法读取安装包文件，请重新下载")
            }
            is HashResult.Success -> {
                val expectedDigest = decodeHex(normalizedSha256)
                if (!MessageDigest.isEqual(hashResult.digest, expectedDigest)) {
                    safeDelete(apkFile)
                    return VerificationResult.Invalid("CHECKSUM_MISMATCH", "安装包校验失败，请重新下载")
                }
                hashResult.bytesRead
            }
        }

        currentCoroutineContext().ensureActive()

        val packageManager = context.packageManager
        val currentPackageName = context.packageName
        val installedInfo = getInstalledPackageInfo(packageManager, currentPackageName)
            ?: return VerificationResult.Invalid("INSTALL_FAILED", "无法验证当前应用信息，请稍后重试")

        val archiveInfo = getArchivePackageInfo(packageManager, apkFile.path)
        if (archiveInfo == null) {
            safeDelete(apkFile)
            return VerificationResult.Invalid("INVALID_APK", "安装包已损坏，请重新下载")
        }

        val candidatePackageName = archiveInfo.packageName
        if (candidatePackageName.isNullOrBlank() ||
            candidatePackageName != installedInfo.packageName ||
            candidatePackageName != currentPackageName
        ) {
            safeDelete(apkFile)
            return VerificationResult.Invalid("PACKAGE_MISMATCH", "安装包与当前应用不匹配，已阻止安装")
        }

        val installedSigners = extractCurrentSignerDigests(installedInfo)
        val candidateSigners = extractCurrentSignerDigests(archiveInfo)
        if (!areSignerSetsEqual(installedSigners, candidateSigners)) {
            safeDelete(apkFile)
            return VerificationResult.Invalid("SIGNATURE_MISMATCH", "安装包签名校验失败，已阻止安装")
        }

        val installedVersionCode = PackageInfoCompat.getLongVersionCode(installedInfo)
        val candidateVersionCode = PackageInfoCompat.getLongVersionCode(archiveInfo)
        if (!validateVersionUpgrade(
                installedVersionCode = installedVersionCode,
                candidateVersionCode = candidateVersionCode,
                expectedFilenameVersionCode = expectedFilenameVersionCode,
                supportsArm64Abi = ARM64_V8A_ABI in Build.SUPPORTED_ABIS,
            )
        ) {
            safeDelete(apkFile)
            return VerificationResult.Invalid("VERSION_INVALID", "安装包版本无效或架构不匹配，无法安装")
        }

        // Re-check that the verified regular file was not replaced or truncated mid-check.
        val finalSize = try {
            val apkPath = apkFile.toPath()
            if (!Files.isRegularFile(apkPath, LinkOption.NOFOLLOW_LINKS)) {
                -1L
            } else {
                Files.size(apkPath)
            }
        } catch (_: Throwable) {
            -1L
        }
        if (finalSize != verifiedBytesRead) {
            safeDelete(apkFile)
            return VerificationResult.Invalid("CHECKSUM_MISMATCH", "安装包校验失败，请重新下载")
        }

        return VerificationResult.Valid(apkFile)
    }

    /**
     * Resolves [rawPath] strictly to a direct, non-symlink regular file inside `cache/updates`.
     */
    fun resolvePrivateUpdateApk(cacheDir: File, rawPath: String): File? {
        return try {
            val rawUpdatesDir = File(cacheDir, UPDATES_DIR_NAME)
            if (Files.isSymbolicLink(rawUpdatesDir.toPath())) return null
            val updatesRoot = rawUpdatesDir.canonicalFile
            if (!updatesRoot.exists() || !updatesRoot.isDirectory) return null

            val rawFile = File(rawPath)
            val rawPathObj = rawFile.toPath()
            if (rawPathObj.normalize() != rawPathObj) return null
            if (Files.isSymbolicLink(rawPathObj)) return null

            val rawParentCanonical = rawFile.parentFile?.canonicalFile ?: return null
            if (rawParentCanonical != updatesRoot) return null

            val canonicalApk = rawFile.canonicalFile
            if (canonicalApk.parentFile != updatesRoot) return null
            if (canonicalApk.name != rawFile.name) return null
            if (!canonicalApk.path.startsWith(updatesRoot.path + File.separator)) return null

            val canonicalPathObj = canonicalApk.toPath()
            if (!Files.isRegularFile(canonicalPathObj, LinkOption.NOFOLLOW_LINKS)) return null
            if (!canonicalApk.canRead()) return null

            canonicalApk
        } catch (_: Throwable) {
            null
        }
    }

    fun parseApkFilenameVersionCode(fileName: String): Long? {
        val match = APK_FILENAME_REGEX.matchEntire(fileName) ?: return null
        return match.groupValues[1].toLongOrNull()?.takeIf { it > 0L }
    }

    fun normalizeSha256Hex(rawSha256: String?): String? {
        val normalized = rawSha256?.trim()?.lowercase(Locale.ROOT) ?: return null
        return normalized.takeIf { SHA256_HEX_REGEX.matches(it) }
    }

    fun parseVersionCode(versionCode: Long): ParsedVersion? {
        if (versionCode <= 0L) return null
        return when (versionCode) {
            in 1000L..1999L -> ParsedVersion(versionCode, AbiLane.ARMEABI_V7A, versionCode - 1000L)
            in 2000L..2999L -> ParsedVersion(versionCode, AbiLane.ARM64_V8A, versionCode - 2000L)
            in 3000L..3999L -> ParsedVersion(versionCode, AbiLane.X86, versionCode - 3000L)
            in 4000L..4999L -> ParsedVersion(versionCode, AbiLane.X86_64, versionCode - 4000L)
            else -> ParsedVersion(versionCode, AbiLane.RAW, versionCode)
        }
    }

    /**
     * Enforces strictly increasing raw and logical version codes, identical ABI split lanes
     * (except one-way migration from legacy unsplit `RAW` `1..999` builds to `ARM64_V8A` `2xxx`
     * when [supportsArm64Abi] is true), and consistency with the `FitRelay-<versionCode>.apk`
     * private filename convention.
     */
    fun validateVersionUpgrade(
        installedVersionCode: Long,
        candidateVersionCode: Long,
        expectedFilenameVersionCode: Long,
        supportsArm64Abi: Boolean = false,
    ): Boolean {
        val installed = parseVersionCode(installedVersionCode) ?: return false
        val candidate = parseVersionCode(candidateVersionCode) ?: return false
        if (expectedFilenameVersionCode <= 0L) return false
        if (candidate.rawCode <= installed.rawCode) return false
        if (candidate.logicalBuild <= installed.logicalBuild) return false

        if (candidate.abiLane == installed.abiLane) {
            return expectedFilenameVersionCode == candidate.rawCode ||
                (expectedFilenameVersionCode in 1L..999L &&
                    candidate.abiLane != AbiLane.RAW &&
                    expectedFilenameVersionCode == candidate.logicalBuild)
        }

        val isLegacyRawToArm64Migration = supportsArm64Abi &&
            installed.abiLane == AbiLane.RAW &&
            installed.rawCode in 1L..999L &&
            candidate.abiLane == AbiLane.ARM64_V8A &&
            candidate.rawCode in 2000L..2999L

        return isLegacyRawToArm64Migration && expectedFilenameVersionCode == candidate.rawCode
    }

    /**
     * Extracts SHA-256 digests of the current signing certificate set using platform APIs:
     * `signingInfo.apkContentsSigners` on Android P+ and `signatures` below P.
     */
    fun extractCurrentSignerDigests(
        packageInfo: PackageInfo,
        sdkInt: Int = Build.VERSION.SDK_INT,
    ): Set<String>? {
        val signatures: Array<out Signature?>? = if (sdkInt >= Build.VERSION_CODES.P) {
            packageInfo.signingInfo?.apkContentsSigners
        } else {
            @Suppress("DEPRECATION")
            packageInfo.signatures
        }
        if (signatures == null || signatures.isEmpty()) {
            return null
        }

        val digests = LinkedHashSet<String>(signatures.size)
        val md = MessageDigest.getInstance("SHA-256")
        for (signature in signatures) {
            val certBytes = signature?.toByteArray() ?: return null
            if (certBytes.isEmpty()) return null
            md.reset()
            digests.add(bytesToHex(md.digest(certBytes)))
        }
        return digests.takeIf { it.isNotEmpty() }
    }

    fun areSignerSetsEqual(
        installedSigners: Set<String>?,
        candidateSigners: Set<String>?,
    ): Boolean {
        if (installedSigners.isNullOrEmpty() || candidateSigners.isNullOrEmpty()) {
            return false
        }
        return installedSigners == candidateSigners
    }

    /**
     * Validates that [rawUrl] is a benign HTTPS URL with a non-empty host and no credentials.
     */
    fun validateExternalHttpsUrl(rawUrl: String?): String? {
        val trimmed = rawUrl?.trim() ?: return null
        if (trimmed.isEmpty() || trimmed.length > MAX_EXTERNAL_URL_LENGTH) return null
        if (trimmed.any { it.isISOControl() || it.isWhitespace() }) return null

        val parsed = try {
            URI(trimmed)
        } catch (_: Throwable) {
            return null
        }
        if (!parsed.isAbsolute || parsed.isOpaque) return null
        if (!parsed.scheme.equals("https", ignoreCase = true)) return null
        if (parsed.rawUserInfo != null || parsed.userInfo != null) return null

        val rawAuthority = parsed.rawAuthority ?: return null
        if (rawAuthority.isEmpty() || rawAuthority.contains('@') || rawAuthority.contains('\\')) {
            return null
        }

        val host = parsed.host
        if (host.isNullOrBlank()) return null
        if (parsed.port != -1 && parsed.port !in 1..65535) return null

        return trimmed
    }

    /**
     * Validates [rawUrl] and verifies that `android.net.Uri` agrees with `java.net.URI`
     * on scheme, host, and absence of credentials.
     */
    fun parseSafeExternalHttpsUri(rawUrl: String?): Uri? {
        val validated = validateExternalHttpsUrl(rawUrl) ?: return null
        val javaUri = try {
            URI(validated)
        } catch (_: Throwable) {
            return null
        }
        val androidUri = try {
            Uri.parse(validated)
        } catch (_: Throwable) {
            return null
        }
        if (!androidUri.scheme.equals("https", ignoreCase = true)) return null
        if (!androidUri.userInfo.isNullOrEmpty()) return null
        val encodedAuthority = androidUri.encodedAuthority ?: return null
        if (encodedAuthority.isEmpty() || encodedAuthority.contains('@') || encodedAuthority.contains('\\')) {
            return null
        }
        val androidHost = androidUri.host
        if (androidHost.isNullOrBlank() || !androidHost.equals(javaUri.host, ignoreCase = true)) {
            return null
        }
        if (androidUri.port != javaUri.port) return null
        return androidUri.normalizeScheme()
    }

    @Suppress("DEPRECATION")
    private fun getInstalledPackageInfo(
        packageManager: PackageManager,
        packageName: String,
    ): PackageInfo? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.PackageInfoFlags.of(
                        PackageManager.GET_SIGNING_CERTIFICATES.toLong(),
                    ),
                )
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.GET_SIGNING_CERTIFICATES,
                )
            } else {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.GET_SIGNATURES,
                )
            }
        } catch (_: Throwable) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun getArchivePackageInfo(
        packageManager: PackageManager,
        apkPath: String,
    ): PackageInfo? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageArchiveInfo(
                    apkPath,
                    PackageManager.PackageInfoFlags.of(
                        (PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES).toLong(),
                    ),
                )
            } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                // Android 9 and 10 only collect offline APK certificates when GET_SIGNATURES is also passed.
                packageManager.getPackageArchiveInfo(
                    apkPath,
                    PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES,
                )
            } else {
                packageManager.getPackageArchiveInfo(
                    apkPath,
                    PackageManager.GET_SIGNATURES,
                )
            }
        } catch (_: Throwable) {
            null
        }
    }

    private suspend fun computeSha256WithinLimit(
        file: File,
        maxBytes: Long,
    ): HashResult {
        return try {
            val digest = MessageDigest.getInstance("SHA-256")
            var totalRead = 0L
            file.inputStream().use { input ->
                val buffer = ByteArray(HASH_BUFFER_SIZE_BYTES)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val read = input.read(buffer)
                    if (read < 0) break
                    if (read == 0) continue
                    totalRead += read
                    if (totalRead > maxBytes) {
                        return HashResult.TooLarge
                    }
                    digest.update(buffer, 0, read)
                }
            }
            if (totalRead <= 0L) {
                HashResult.IoFailure
            } else {
                HashResult.Success(digest.digest(), totalRead)
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Throwable) {
            HashResult.IoFailure
        }
    }

    private fun decodeHex(hex: String): ByteArray {
        val out = ByteArray(hex.length / 2)
        for (i in out.indices) {
            val hi = Character.digit(hex[i * 2], 16)
            val lo = Character.digit(hex[i * 2 + 1], 16)
            out[i] = ((hi shl 4) or lo).toByte()
        }
        return out
    }

    private fun bytesToHex(bytes: ByteArray): String {
        val hexChars = CharArray(bytes.size * 2)
        val digits = "0123456789abcdef"
        for (i in bytes.indices) {
            val value = bytes[i].toInt() and 0xFF
            hexChars[i * 2] = digits[value ushr 4]
            hexChars[i * 2 + 1] = digits[value and 0x0F]
        }
        return String(hexChars)
    }

    private fun safeDelete(file: File) {
        try {
            if (file.exists()) {
                file.delete()
            }
        } catch (_: Throwable) {
        }
    }
}
