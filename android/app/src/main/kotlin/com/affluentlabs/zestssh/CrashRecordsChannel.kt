package com.affluentlabs.zestssh

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.Context
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.InputStream

/**
 * The app's last exits as Android records them (ApplicationExitInfo, Android 11 and later), on
 * zestssh/crash_records: only crashes (REASON_CRASH, REASON_CRASH_NATIVE) and
 * ANRs (REASON_ANR), each with its time, its reason and, where Android gives one, its trace (a
 * native crash's tombstone, an ANR's thread dump). The Dart side
 * (lib/services/crash_reports/phone_crash_records.dart) keeps of each only the frames' modules
 * and offsets and the signal or exception's kind, and writes a local crash report. Nothing is
 * written here and nothing is sent anywhere.
 */
class CrashRecordsChannel(private val context: Context, messenger: BinaryMessenger) {
    companion object {
        const val CHANNEL = "zestssh/crash_records"

        /** The most exits asked for, and the most of one trace read. */
        private const val MAX_EXITS = 16
        private const val MAX_TRACE_BYTES = 4 * 1024 * 1024
    }

    init {
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "exits" -> {
                    try {
                        result.success(exits())
                    } catch (e: Exception) {
                        result.error("exits_failed", e.javaClass.simpleName, null)
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /** The exits, and when this version of the app was installed (an exit before it is an older version's). */
    private fun exits(): Map<String, Any?> {
        val updated = try {
            context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
        } catch (e: Exception) {
            0L
        }
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return mapOf("supported" to false, "lastUpdateTime" to updated, "exits" to emptyList<Any>())
        }
        val manager = context.getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
        val out = ArrayList<Map<String, Any?>>()
        for (info in manager.getHistoricalProcessExitReasons(context.packageName, 0, MAX_EXITS)) {
            val reason = info.reason
            if (reason != ApplicationExitInfo.REASON_CRASH &&
                reason != ApplicationExitInfo.REASON_CRASH_NATIVE &&
                reason != ApplicationExitInfo.REASON_ANR
            ) continue
            out.add(
                mapOf(
                    "reason" to reason,
                    "timestamp" to info.timestamp,
                    // Only a Java crash's: it names the exception's class (the Dart side keeps
                    // nothing else of it).
                    "description" to if (reason == ApplicationExitInfo.REASON_CRASH) info.description else null,
                    "trace" to readTrace(info),
                )
            )
        }
        return mapOf("supported" to true, "lastUpdateTime" to updated, "exits" to out)
    }

    private fun readTrace(info: ApplicationExitInfo): ByteArray? {
        val stream: InputStream = try {
            info.traceInputStream
        } catch (e: Exception) {
            null
        } ?: return null
        return try {
            stream.use { input ->
                val buffer = ByteArrayOutputStream()
                val chunk = ByteArray(64 * 1024)
                while (buffer.size() < MAX_TRACE_BYTES) {
                    val n = input.read(chunk, 0, minOf(chunk.size, MAX_TRACE_BYTES - buffer.size()))
                    if (n < 0) break
                    buffer.write(chunk, 0, n)
                }
                buffer.toByteArray()
            }
        } catch (e: Exception) {
            null
        }
    }
}
