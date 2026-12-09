package com.affluentlabs.zestssh.devicekeys

import android.content.pm.PackageManager
import android.os.Build
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyInfo
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.security.keystore.StrongBoxUnavailableException
import androidx.biometric.BiometricManager
import androidx.biometric.BiometricPrompt
import androidx.core.content.ContextCompat
import androidx.fragment.app.FragmentActivity
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.PrivateKey
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECGenParameterSpec

/**
 * Device-bound SSH keys (5.3): a P-256 key made in the Android Keystore
 * (StrongBox where the phone has it), never leaving it, signing only after
 * the person approves each signature: a fingerprint or face of the strong
 * kind, or (Android 11 and later) the screen lock.
 * The Dart side is lib/services/device_keys/device_keys.dart.
 */
class DeviceKeysChannel(private val activity: FragmentActivity, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "zestssh/device_keys"
        private const val STORE = "AndroidKeyStore"
        private const val PREFIX = "zestssh_dk_"
    }

    private val channel = MethodChannel(messenger, CHANNEL)

    /**
     * A signature prompt is up. Prompts in one activity share their answer,
     * so a second is refused while one waits (the Dart side asks one at a
     * time; this holds even if it did not): an approval signs only for the
     * host its own prompt named.
     */
    private val prompting = java.util.concurrent.atomic.AtomicBoolean(false)

    init {
        channel.setMethodCallHandler { call, result ->
            try {
                when (call.method) {
                    "hardware" -> result.success(hardware())
                    "create" -> result.success(create(call.argument<String>("id")!!))
                    "publicPoint" -> result.success(publicPoint(call.argument<String>("id")!!))
                    "sign" -> sign(
                        call.argument<String>("id")!!,
                        call.argument<ByteArray>("data")!!,
                        call.argument<String>("reason") ?: "",
                        call.argument<String>("title") ?: "SSH",
                        result,
                    )
                    "delete" -> {
                        keyStore().deleteEntry(alias(call.argument<String>("id")!!))
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            } catch (e: Failure) {
                result.error(e.code, e.message, null)
            } catch (e: Exception) {
                result.error("failed", e.javaClass.simpleName + (e.message?.let { ": $it" } ?: ""), null)
            }
        }
    }

    fun dispose() = channel.setMethodCallHandler(null)

    private class Failure(val code: String, message: String?) : Exception(message)

    private fun keyStore(): KeyStore = KeyStore.getInstance(STORE).apply { load(null) }

    private fun alias(id: String): String {
        require(id.matches(Regex("[A-Za-z0-9_-]{1,64}"))) { "bad key id" }
        return PREFIX + id
    }

    private fun hasStrongBox(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
            activity.packageManager.hasSystemFeature(PackageManager.FEATURE_STRONGBOX_KEYSTORE)

    private val authenticators: Int
        get() = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            BiometricManager.Authenticators.BIOMETRIC_STRONG or BiometricManager.Authenticators.DEVICE_CREDENTIAL
        } else {
            BiometricManager.Authenticators.BIOMETRIC_STRONG
        }

    /** What would hold a new key: strongBox or trustedEnvironment. */
    private fun hardware(): String = if (hasStrongBox()) "strongBox" else "trustedEnvironment"

    private fun spec(alias: String, strongBox: Boolean): KeyGenParameterSpec {
        val b = KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_SIGN)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
            .setDigests(KeyProperties.DIGEST_SHA256)
            .setUserAuthenticationRequired(true)
            // A new fingerprint or face does not end the key: losing every
            // SSH key for that would lock people out of their servers.
            .setInvalidatedByBiometricEnrollment(false)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            // Every signature asks (timeout 0).
            b.setUserAuthenticationParameters(
                0,
                KeyProperties.AUTH_BIOMETRIC_STRONG or KeyProperties.AUTH_DEVICE_CREDENTIAL,
            )
        } else {
            @Suppress("DEPRECATION")
            b.setUserAuthenticationValidityDurationSeconds(-1)
        }
        if (strongBox && Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) b.setIsStrongBoxBacked(true)
        return b.build()
    }

    private fun create(id: String): Map<String, Any> {
        val can = BiometricManager.from(activity).canAuthenticate(authenticators)
        if (can == BiometricManager.BIOMETRIC_ERROR_NONE_ENROLLED) {
            throw Failure("notEnrolled", "no screen lock or strong biometric is set up")
        }
        if (can != BiometricManager.BIOMETRIC_SUCCESS) throw Failure("unavailable", "canAuthenticate=$can")
        val a = alias(id)
        val ks = keyStore()
        if (ks.containsAlias(a)) ks.deleteEntry(a)
        var strong = hasStrongBox()
        try {
            generate(a, strong)
        } catch (e: StrongBoxUnavailableException) {
            strong = false
            generate(a, false)
        }
        return mapOf("publicPoint" to point(a)!!, "hardware" to holder(a, strong))
    }

    private fun generate(alias: String, strongBox: Boolean) {
        KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, STORE).apply {
            initialize(spec(alias, strongBox))
            generateKeyPair()
        }
    }

    /**
     * Where the key really is, as the Keystore says ([madeInStrongBox]: the
     * StrongBox request was taken, the only word before Android 12). A key
     * outside secure hardware is deleted and refused.
     */
    private fun holder(alias: String, madeInStrongBox: Boolean): String {
        val key = keyStore().getKey(alias, null) as PrivateKey
        val info = KeyFactory.getInstance(key.algorithm, STORE).getKeySpec(key, KeyInfo::class.java)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            return when (info.securityLevel) {
                KeyProperties.SECURITY_LEVEL_STRONGBOX -> "strongBox"
                KeyProperties.SECURITY_LEVEL_TRUSTED_ENVIRONMENT -> "trustedEnvironment"
                else -> {
                    keyStore().deleteEntry(alias)
                    throw Failure("unavailable", "the key is not in secure hardware")
                }
            }
        }
        @Suppress("DEPRECATION")
        if (!info.isInsideSecureHardware) {
            keyStore().deleteEntry(alias)
            throw Failure("unavailable", "the key is not in secure hardware")
        }
        return if (madeInStrongBox) "strongBox" else "trustedEnvironment"
    }

    /** The public key as an X9.62 uncompressed point (65 bytes). */
    private fun point(alias: String): ByteArray? {
        val cert = keyStore().getCertificate(alias) ?: return null
        val w = (cert.publicKey as ECPublicKey).w
        return byteArrayOf(4) + fixed(w.affineX) + fixed(w.affineY)
    }

    private fun publicPoint(id: String): ByteArray? = point(alias(id))

    private fun fixed(v: BigInteger): ByteArray {
        val b = v.toByteArray()
        return when {
            b.size == 32 -> b
            b.size > 32 -> b.copyOfRange(b.size - 32, b.size)
            else -> ByteArray(32 - b.size) + b
        }
    }

    private fun sign(id: String, data: ByteArray, reason: String, title: String, result: MethodChannel.Result) {
        if (!prompting.compareAndSet(false, true)) throw Failure("failed", "another signature is waiting for approval")
        try {
            signPrompted(id, data, reason, title, result)
        } catch (e: Exception) {
            prompting.set(false)
            throw e
        }
    }

    private fun signPrompted(id: String, data: ByteArray, reason: String, title: String, result: MethodChannel.Result) {
        val a = alias(id)
        val key = keyStore().getKey(a, null) as? PrivateKey ?: throw Failure("keyGone", "no key $a")
        val signature = Signature.getInstance("SHA256withECDSA")
        try {
            signature.initSign(key)
        } catch (e: KeyPermanentlyInvalidatedException) {
            throw Failure("keyGone", "the screen lock was removed, which ends the key")
        }
        val done = java.util.concurrent.atomic.AtomicBoolean(false)
        fun once(block: () -> Unit) {
            if (done.compareAndSet(false, true)) {
                prompting.set(false)
                block()
            }
        }
        val prompt = BiometricPrompt(
            activity,
            ContextCompat.getMainExecutor(activity),
            object : BiometricPrompt.AuthenticationCallback() {
                override fun onAuthenticationSucceeded(r: BiometricPrompt.AuthenticationResult) {
                    once {
                        try {
                            // Only the operation this prompt unlocked signs.
                            val s = r.cryptoObject?.signature
                            if (s !== signature) {
                                result.error("failed", "the approval was not for this signature", null)
                                return@once
                            }
                            s.update(data)
                            result.success(s.sign())
                        } catch (e: Exception) {
                            result.error("failed", e.javaClass.simpleName + (e.message?.let { ": $it" } ?: ""), null)
                        }
                    }
                }

                override fun onAuthenticationError(code: Int, msg: CharSequence) {
                    once {
                        val kind = when (code) {
                            BiometricPrompt.ERROR_USER_CANCELED, BiometricPrompt.ERROR_NEGATIVE_BUTTON,
                            BiometricPrompt.ERROR_CANCELED -> "cancelled"
                            BiometricPrompt.ERROR_LOCKOUT, BiometricPrompt.ERROR_LOCKOUT_PERMANENT -> "lockedOut"
                            BiometricPrompt.ERROR_NO_BIOMETRICS, BiometricPrompt.ERROR_NO_DEVICE_CREDENTIAL -> "notEnrolled"
                            BiometricPrompt.ERROR_HW_NOT_PRESENT, BiometricPrompt.ERROR_HW_UNAVAILABLE -> "unavailable"
                            else -> "failed"
                        }
                        result.error(kind, msg.toString(), null)
                    }
                }
                // onAuthenticationFailed (a finger not recognised) leaves the
                // prompt up for another try: nothing to answer yet.
            },
        )
        val info = BiometricPrompt.PromptInfo.Builder()
            .setTitle(title.take(80))
            .setSubtitle(reason.take(120))
            .setAllowedAuthenticators(authenticators)
            .apply {
                if (authenticators and BiometricManager.Authenticators.DEVICE_CREDENTIAL == 0) setNegativeButtonText("Cancel")
            }
            .build()
        activity.runOnUiThread { prompt.authenticate(info, BiometricPrompt.CryptoObject(signature)) }
    }
}
