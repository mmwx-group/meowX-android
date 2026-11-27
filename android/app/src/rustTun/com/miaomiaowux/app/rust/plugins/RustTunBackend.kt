package com.miaomiaowux.app.rust.plugins

import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.os.FileObserver
import android.os.SystemClock
import android.os.ParcelFileDescriptor
import android.util.Log
import com.miaomiaowux.app.rust.extensions.toCIDR
import com.miaomiaowux.app.rust.models.VpnOptions
import com.miaomiaowux.app.rust.services.MeowXVpnService
import com.meowx.rustcore.RustTunnel
import java.io.File
import java.nio.ByteBuffer

internal object RustTunBackend {
    const val enabled = true
    private class Session(
        val service: MeowXVpnService, val tun: ParcelFileDescriptor, val address: Int,
        val mtu: Int, var network: Network
    ) {
        val config = File(service.filesDir, "rust-tun.yaml")
        var lastRecoveryAt: Long? = null
        var engine: RustTunnel? = null
        var observer: FileObserver? = null

        fun reload(networkHandover: Boolean = false) {
            require(config.length() in 1L..(4L shl 20)) { "运行配置缺失或超过 4 MiB" }
            val yaml = config.readText()
            // 换节点、改配置、供应器更新：原地换配置，已有连接不断。内核答不了（含 Tailscale、引擎已退出）才重建
            if (!networkHandover && engine?.reload(yaml) == true) {
                Log.i("MeowRustTun", "Rust TUN config swapped in place")
                return
            }
            engine?.close()
            engine = RustTunnel(service, network, tun, yaml, address, mtu, networkHandover) { exited, reason ->
                workerExited(this, exited, reason)
            }
            Log.i("MeowRustTun", "Rust TUN ready")
        }

        fun close() {
            observer?.stopWatching()
            engine?.close()
            tun.close()
        }
    }
    private var active: Session? = null

    // Android retires the old interface during establish(). Keep its worker-exit
    // callback serialized with the handoff so it cannot restart a retired TUN.
    @Synchronized fun replaceAppRouting(service: MeowXVpnService, options: VpnOptions) {
        if (active?.service !== service || !VpnPlugin.getStatus()) return
        val fd = service.establishTun(options)
        check(fd > 0) { "Android 未能建立新的 VPN 接口" }
        if (!VpnPlugin.getStatus()) {
            ParcelFileDescriptor.adoptFd(fd).close()
            return
        }
        try {
            start(service, fd, options)
        } catch (e: Exception) {
            VpnPlugin.handleStop(force = true)
            throw e
        }
    }

    @Synchronized fun start(service: MeowXVpnService, fd: Int, options: VpnOptions) {
        stop()
        val tun = ParcelFileDescriptor.adoptFd(fd)
        try {
            val prefix = options.ipv4Address.toCIDR()
            require(prefix.prefixLength == 30 && prefix.address.address.size == 4) { "Rust TUN 需要 IPv4 /30" }
            val cm = service.getSystemService(ConnectivityManager::class.java)
            fun usable(network: Network): Boolean {
                val caps = cm.getNetworkCapabilities(network) ?: return false
                return caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN) &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED) &&
                    caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
            }
            val network = service.physicalNetwork?.takeIf(::usable)
                ?: cm.activeNetwork?.takeIf(::usable)
                ?: cm.allNetworks.filter(::usable).maxByOrNull { candidate ->
                    val caps = cm.getNetworkCapabilities(candidate)
                    val validated = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
                    val unmetered = caps?.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_METERED) == true
                    (if (validated) 2 else 0) + (if (unmetered) 1 else 0)
                }
            val session = Session(service, tun, ByteBuffer.wrap(prefix.address.address).int,
                options.effectiveMtu, checkNotNull(network) { "找不到 VPN 底层网络" })
            active = session
            @Suppress("DEPRECATION")
            val observer = object : FileObserver(service.filesDir.absolutePath, FileObserver.MOVED_TO) {
                override fun onEvent(event: Int, path: String?) {
                    if (path == session.config.name || path == "rust-provider-reload") update(session)
                }
            }
            session.observer = observer
            observer.startWatching()
            session.reload()
        } catch (e: Exception) {
            if (active == null) tun.close() else stop()
            throw e
        }
    }

    @Synchronized private fun update(session: Session, networkHandover: Boolean = false) {
        if (active !== session || sleeping || dozing) return
        try {
            session.reload(networkHandover)
        } catch (e: Exception) {
            Log.e("MeowRustTun", "无法应用运行配置或底层网络变更")
            stop()
            VpnPlugin.handleStop()
        }
    }

    @Synchronized private fun workerExited(session: Session, engine: RustTunnel, reason: String) {
        if (active !== session || session.engine !== engine || sleeping || dozing) return
        Log.e("MeowRustTun", "Rust TUN worker exited: $reason")
        val now = SystemClock.elapsedRealtime()
        val previous = session.lastRecoveryAt
        if (previous != null && now - previous < 30_000L) {
            VpnPlugin.handleStop(force = true)
            ServicePlugin.notifyVpnStartFailed()
            return
        }
        session.lastRecoveryAt = now
        update(session)
    }

    @Synchronized fun networkChanged(network: Network) {
        val session = active ?: return
        if (network != session.network) {
            session.network = network
            if (!sleeping && !dozing) {
                val migrated = session.engine?.changeNetwork(network) == true
                if (migrated) Log.i("MeowRustTun", "Rust TUN retained on new network")
                else update(session, networkHandover = session.engine != null)
            }
        }
    }

    private var sleeping = false
    private var dozing = false
    private fun suspendOrResume() {
        val session = active ?: return
        if (sleeping || dozing) { session.engine?.close(); session.engine = null }
        else if (session.engine == null) update(session)
    }
    @Synchronized fun sleep(on: Boolean) { sleeping = on; suspendOrResume() }
    @Synchronized fun doze(on: Boolean) { dozing = on; suspendOrResume() }
    @Synchronized fun stop() {
        sleeping = false
        dozing = false
        val session = active ?: return
        active = null
        session.close()
    }
}
