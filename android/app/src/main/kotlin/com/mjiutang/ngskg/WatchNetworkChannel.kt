// Copyright (c) 2025-2026 mjiutang
// SPDX-License-Identifier: MIT

package com.mjiutang.ngskg

import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** One-shot active-network classification for the Wear Flutter client. */
object WatchNetworkChannel {
    private const val CHANNEL = "com.mjiutang.ngskg/active_network"

    fun register(messenger: BinaryMessenger, context: Context) {
        val appContext = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            if (call.method != "getActiveNetworkType") {
                result.notImplemented()
                return@setMethodCallHandler
            }

            result.success(getActiveNetworkType(appContext))
        }
    }

    private fun getActiveNetworkType(context: Context): String {
        return try {
            val manager = context.getSystemService(Context.CONNECTIVITY_SERVICE)
                    as? ConnectivityManager ?: return "unknown"
            val activeNetwork = manager.activeNetwork ?: return "offline"
            val capabilities = manager.getNetworkCapabilities(activeNetwork)
                    ?: return "unknown"

            // A VPN can report multiple underlying transports. Treat cellular
            // as a possibility whenever Android includes it in the snapshot.
            when {
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                capabilities.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> "wifi"
                else -> "other"
            }
        } catch (_: SecurityException) {
            "unknown"
        } catch (_: RuntimeException) {
            "unknown"
        }
    }
}
