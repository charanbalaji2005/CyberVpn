package com.cybervpn.cybervpn

import android.app.Application
import com.wireguard.android.backend.GoBackend

/**
 * Registers the WireGuard always-on hook as soon as the process starts —
 * also when Android starts only our VPN service (Always-on VPN, after boot,
 * or after the system killed the app). The last server is then reconnected
 * without the UI being open.
 */
class CyberApp : Application() {
    override fun onCreate() {
        super.onCreate()
        val ctx = applicationContext
        GoBackend.setAlwaysOnCallback {
            Thread {
                try {
                    Wg.restoreLast(ctx)
                } catch (e: Exception) {
                    // Nothing to restore or the config is no longer valid.
                }
            }.start()
        }
    }
}
