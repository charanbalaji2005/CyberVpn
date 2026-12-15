package com.cybervpn.cybervpn

import android.app.Activity
import android.app.KeyguardManager
import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.net.VpnService
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.view.WindowManager
import com.wireguard.android.backend.GoBackend
import com.wireguard.android.backend.Tunnel
import com.wireguard.config.Config
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/**
 * Bridges Flutter to the official WireGuard engine (GoBackend from
 * com.wireguard.android:tunnel). Channel: "cybervpn/wg".
 */
class MainActivity : FlutterActivity() {
    private val io = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private var pendingVpn: MethodChannel.Result? = null
    private var pendingPick: MethodChannel.Result? = null
    private var pendingLock: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "cybervpn/wg")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "prepare" -> prepareVpn(result)
                    "connect" -> {
                        val conf = call.argument<String>("config") ?: ""
                        background(result) { Wg.up(applicationContext, conf); null }
                    }
                    "disconnect" -> background(result) { Wg.down(applicationContext); null }
                    "status" -> background(result) { Wg.status(applicationContext) }
                    "validate" -> {
                        val conf = call.argument<String>("config") ?: ""
                        background(result) { Wg.validate(conf) }
                    }
                    "pickConfig" -> pickConfig(result)
                    "openVpnSettings" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_VPN_SETTINGS))
                            result.success(null)
                        } catch (e: ActivityNotFoundException) {
                            result.error("SETTINGS", "VPN settings are not available on this device.", null)
                        }
                    }
                    "confirmScreenLock" -> confirmScreenLock(result)
                    "hideFromScreenshots" -> {
                        val flag = WindowManager.LayoutParams.FLAG_SECURE
                        if (call.argument<Boolean>("on") == true) window.addFlags(flag) else window.clearFlags(flag)
                        result.success(null)
                    }
                    "forgetLast" -> {
                        val key = call.argument<String>("privateKey")
                        background(result) { Wg.forgetLast(applicationContext, key); null }
                    }
                    "loadStore" -> background(result) { Store.load(applicationContext) }
                    "saveStore" -> {
                        val json = call.argument<String>("json") ?: "{}"
                        background(result) { Store.save(applicationContext, json); null }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    /** GoBackend blocks (it waits for the VpnService), so never on the UI thread. */
    private fun background(result: MethodChannel.Result, block: () -> Any?) {
        io.execute {
            try {
                val value = block()
                main.post { result.success(value) }
            } catch (t: Throwable) {
                val msg = Wg.describe(t)
                val code = if (t is RolledBackException) "ROLLED_BACK" else "WG"
                main.post { result.error(code, msg, null) }
            }
        }
    }

    private fun prepareVpn(result: MethodChannel.Result) {
        val intent = try {
            VpnService.prepare(this)
        } catch (e: Exception) {
            result.error("VPN", e.message ?: "Could not request VPN permission.", null)
            return
        }
        if (intent == null) {
            result.success(true)
            return
        }
        pendingVpn?.success(false)
        pendingVpn = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_VPN)
        } catch (e: ActivityNotFoundException) {
            pendingVpn = null
            result.error("VPN", "This device has no VPN support.", null)
        }
    }

    /**
     * Asks for the phone's fingerprint, face, PIN or pattern. A phone without a
     * screen lock has nothing to check, so it passes.
     */
    private fun confirmScreenLock(result: MethodChannel.Result) {
        val keyguard = getSystemService(KeyguardManager::class.java)
        @Suppress("DEPRECATION")
        val intent = keyguard?.createConfirmDeviceCredentialIntent("CyberVPN", "Unlock to open CyberVPN")
        if (intent == null) {
            result.success(keyguard?.isDeviceSecure != true)
            return
        }
        pendingLock?.success(false)
        pendingLock = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_LOCK)
        } catch (e: ActivityNotFoundException) {
            pendingLock = null
            result.error("LOCK", "This phone can't show its screen lock.", null)
        }
    }

    private fun pickConfig(result: MethodChannel.Result) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
        }
        pendingPick?.success(null)
        pendingPick = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(intent, REQ_PICK)
        } catch (e: ActivityNotFoundException) {
            pendingPick = null
            result.error("PICK", "No file picker is available.", null)
        }
    }

    @Suppress("DEPRECATION", "OVERRIDE_DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        when (requestCode) {
            REQ_VPN -> {
                pendingVpn?.success(resultCode == Activity.RESULT_OK)
                pendingVpn = null
            }
            REQ_LOCK -> {
                pendingLock?.success(resultCode == Activity.RESULT_OK)
                pendingLock = null
            }
            REQ_PICK -> {
                val res = pendingPick ?: return
                pendingPick = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    res.success(null)
                    return
                }
                io.execute {
                    try {
                        val bytes = contentResolver.openInputStream(uri)?.use { input ->
                            val buf = ByteArray(MAX_CONF + 1)
                            var n = 0
                            while (n < buf.size) {
                                val r = input.read(buf, n, buf.size - n)
                                if (r < 0) break
                                n += r
                            }
                            buf.copyOf(n)
                        } ?: ByteArray(0)
                        if (bytes.size > MAX_CONF) {
                            main.post { res.error("PICK", "That file is too large to be a WireGuard config.", null) }
                        } else {
                            val text = String(bytes, Charsets.UTF_8)
                            main.post { res.success(text) }
                        }
                    } catch (e: Exception) {
                        main.post { res.error("PICK", e.message ?: "Could not read the file.", null) }
                    }
                }
            }
        }
    }

    companion object {
        private const val REQ_VPN = 4101
        private const val REQ_PICK = 4102
        private const val REQ_LOCK = 4103
        private const val MAX_CONF = 32 * 1024
    }
}

/** Thrown when switching failed but the previous server was restored. */
class RolledBackException(message: String) : Exception(message)

/** One process-wide WireGuard backend and a single tunnel named "cybervpn". */
object Wg {
    private const val TUNNEL_NAME = "cybervpn"
    private const val LAST_FILE = "last_tunnel.enc"

    @Volatile private var backend: GoBackend? = null
    @Volatile private var lastConfig: String? = null

    /** When the running tunnel came up (epoch millis), also if Android started it. */
    @Volatile private var upSince = 0L
    private val tunnel = AppTunnel(TUNNEL_NAME)

    private class AppTunnel(private val tunnelName: String) : Tunnel {
        @Volatile var state: Tunnel.State = Tunnel.State.DOWN
        override fun getName(): String = tunnelName
        override fun onStateChange(newState: Tunnel.State) {
            state = newState
        }
    }

    private fun backend(ctx: Context): GoBackend =
        backend ?: synchronized(this) {
            backend ?: GoBackend(ctx.applicationContext).also { backend = it }
        }

    /**
     * Bring the tunnel up with [text]. When switching from a live server and
     * the new one fails, the previous server is restored and a
     * [RolledBackException] tells the UI it is still on the old one.
     */
    @Synchronized
    fun up(ctx: Context, text: String) {
        val config = Config.parse(text.byteInputStream())
        val b = backend(ctx)
        val wasUp = b.getState(tunnel) == Tunnel.State.UP
        val previous = lastConfig ?: SecureStore.read(ctx, LAST_FILE)
        if (wasUp) b.setState(tunnel, Tunnel.State.DOWN, null)
        try {
            b.setState(tunnel, Tunnel.State.UP, config)
        } catch (t: Throwable) {
            if (wasUp && previous != null) {
                val restored = try {
                    b.setState(tunnel, Tunnel.State.UP, Config.parse(previous.byteInputStream()))
                    upSince = System.currentTimeMillis()
                    true
                } catch (e: Exception) {
                    false
                }
                if (restored) {
                    throw RolledBackException(
                        "Couldn't switch (" + describe(t) + "). Still connected to the previous server."
                    )
                }
            }
            throw t
        }
        upSince = System.currentTimeMillis()
        lastConfig = text
        try {
            SecureStore.write(ctx, LAST_FILE, text)
        } catch (e: Exception) {
            // Reconnect-after-restart just won't be available; the tunnel is fine.
        }
    }

    @Synchronized
    fun down(ctx: Context) {
        val b = backend(ctx)
        if (b.getState(tunnel) != Tunnel.State.DOWN) {
            b.setState(tunnel, Tunnel.State.DOWN, null)
        }
    }

    /**
     * Deletes the saved copy used by Always-on VPN, so the tunnel can't come
     * back by itself. With [privateKey], only if the copy belongs to that key.
     */
    @Synchronized
    fun forgetLast(ctx: Context, privateKey: String?) {
        val text = lastConfig ?: SecureStore.read(ctx, LAST_FILE) ?: return
        if (privateKey != null && !text.contains(privateKey)) return
        lastConfig = null
        SecureStore.delete(ctx, LAST_FILE)
    }

    /**
     * Called when Android starts our VPN service on its own (Always-on VPN,
     * boot, or after it killed the app). Re-establishes the last server.
     */
    fun restoreLast(ctx: Context) {
        val text = SecureStore.read(ctx, LAST_FILE) ?: return
        val b = backend(ctx)
        if (b.getState(tunnel) == Tunnel.State.UP) return
        up(ctx, text)
    }

    fun validate(text: String): String? = try {
        Config.parse(text.byteInputStream())
        null
    } catch (t: Throwable) {
        describe(t)
    }

    fun status(ctx: Context): Map<String, Any> {
        val b = backend(ctx)
        val state = try { b.getState(tunnel) } catch (e: Exception) { Tunnel.State.DOWN }
        val out = HashMap<String, Any>()
        out["state"] = state.name
        if (state == Tunnel.State.UP) {
            out["since"] = upSince
            out["online"] = online(ctx)
            try {
                val stats = b.getStatistics(tunnel)
                out["rx"] = stats.totalRx()
                out["tx"] = stats.totalTx()
                val hs = newestHandshake(stats)
                out["handshake"] = hs
                // -1 = this library build didn't expose handshake times.
                out["handshakeKnown"] = hs >= 0
            } catch (e: Exception) {
            }
        }
        return out
    }

    /** True when Wi-Fi, mobile data, etc. offers internet underneath the VPN. */
    @Suppress("DEPRECATION")
    private fun online(ctx: Context): Boolean {
        val cm = ctx.getSystemService(ConnectivityManager::class.java) ?: return true
        return cm.allNetworks.any { network ->
            val caps = cm.getNetworkCapabilities(network)
            caps != null &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) &&
                caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
        }
    }

    /**
     * Newest peer handshake in epoch millis, 0 = none yet, -1 = unknown.
     * Read reflectively so it compiles against both the record-style and
     * field-style PeerStats of different tunnel library releases.
     */
    private fun newestHandshake(stats: Any): Long {
        var newest = 0L
        var known = false
        try {
            val peers = stats.javaClass.getMethod("peers").invoke(stats) as? Array<*> ?: return -1L
            val peerFn = stats.javaClass.methods.firstOrNull { it.name == "peer" && it.parameterTypes.size == 1 }
                ?: return -1L
            for (key in peers) {
                val ps = peerFn.invoke(stats, key) ?: continue
                val v = readLong(ps, "latestHandshakeEpochMillis") ?: continue
                known = true
                if (v > newest) newest = v
            }
            if (peers.isEmpty()) known = true
        } catch (e: Exception) {
            return -1L
        }
        return if (known) newest else -1L
    }

    private fun readLong(obj: Any, name: String): Long? {
        try {
            return (obj.javaClass.getMethod(name).invoke(obj) as Number).toLong()
        } catch (e: Exception) {
        }
        return try {
            obj.javaClass.getField(name).getLong(obj)
        } catch (e: Exception) {
            null
        }
    }

    /** Human-readable error for Flutter, never containing key material. */
    fun describe(t: Throwable): String {
        if (t is RolledBackException) return t.message ?: "Switch failed; previous server restored."
        if (t.javaClass.simpleName == "BackendException") {
            val reason = try {
                t.javaClass.getMethod("getReason").invoke(t)?.toString() ?: ""
            } catch (e: Exception) {
                ""
            }
            return when (reason) {
                "VPN_NOT_AUTHORIZED" -> "VPN permission was not granted."
                "UNABLE_TO_START_VPN" -> "Android couldn't start the VPN. Is another VPN app set to always-on?"
                "TUNNEL_MISSING_CONFIG" -> "The server config is missing."
                "GO_ACTIVATION_ERROR_CODE" -> "WireGuard rejected the config (check keys and addresses)."
                "DNS_RESOLUTION_FAILURE" -> "Couldn't resolve the server's hostname."
                else -> "VPN error: " + (reason.ifBlank { t.message ?: "unknown" }).lowercase().replace('_', ' ')
            }
        }
        val parts = listOf("getSection", "getLocation", "getReason").mapNotNull { m ->
            try {
                t.javaClass.getMethod(m).invoke(t)?.toString()
            } catch (e: Exception) {
                null
            }
        }
        if (parts.isNotEmpty()) {
            return "Invalid config: " + parts.joinToString(" · ").lowercase().replace('_', ' ')
        }
        return t.message?.takeIf { it.isNotBlank() } ?: t.javaClass.simpleName
    }
}

/** App state JSON (server list incl. private keys), encrypted at rest. */
object Store {
    private const val FILE = "servers.enc"
    private const val LEGACY = "servers.json"

    fun load(ctx: Context): String? {
        SecureStore.read(ctx, FILE)?.let { return it }
        // One-time migration from the 1.0 plaintext file.
        val legacy = java.io.File(ctx.filesDir, LEGACY)
        if (!legacy.isFile) return null
        val text = legacy.readText(Charsets.UTF_8)
        SecureStore.write(ctx, FILE, text)
        legacy.delete()
        return text
    }

    fun save(ctx: Context, json: String) = SecureStore.write(ctx, FILE, json)
}
