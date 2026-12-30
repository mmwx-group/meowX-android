package com.miaomiaowux.app.rust.plugins

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.os.Build
import android.os.IBinder
import android.widget.Toast
import androidx.core.content.getSystemService
import com.miaomiaowux.app.rust.MeowXApplication
import com.miaomiaowux.app.rust.GlobalState
import com.miaomiaowux.app.rust.RunState
import com.miaomiaowux.app.rust.plugins.RustTunBackend
import com.miaomiaowux.app.rust.extensions.awaitResult
import com.miaomiaowux.app.rust.extensions.asSocketAddressText
import com.miaomiaowux.app.rust.extensions.resolveDns
import com.miaomiaowux.app.rust.models.AccessControl
import com.miaomiaowux.app.rust.models.StartForegroundParams
import com.miaomiaowux.app.rust.models.VpnOptions
import com.miaomiaowux.app.rust.modules.SuspendModule
import com.miaomiaowux.app.rust.services.BaseServiceInterface
import com.miaomiaowux.app.rust.services.MeowXService
import com.miaomiaowux.app.rust.services.MeowXVpnService
import com.google.gson.Gson
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import java.util.Collections
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import java.net.InetSocketAddress
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.concurrent.withLock

data object VpnPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
    @Volatile
    private var meowService: BaseServiceInterface? = null
    @Volatile
    private var options: VpnOptions? = null

    @Volatile
    private var connection: ServiceConnection? = null

    private val tunnelStartLock = Mutex()
    private var job = SupervisorJob()
    private var scope = CoroutineScope(Dispatchers.Default + job as kotlin.coroutines.CoroutineContext)
    private var lastStartForegroundParams: StartForegroundParams? = null
    private val uidPageNameMap = ConcurrentHashMap<Int, String>()
    private var suspendModule: SuspendModule? = null

    @Volatile
    private var quickResponseEnabled = false
    private var quickResponseJob: Job? = null
    private var lastNetworkType: Int? = null
    private var lastDns = ""

    val networks: MutableSet<Network> = Collections.newSetFromMap(ConcurrentHashMap())

    private val connectivity by lazy {
        MeowXApplication.getAppContext().getSystemService<ConnectivityManager>()
    }

    private var bindTimeoutJob: Job? = null
    private val attachedMessengers = Collections.newSetFromMap(ConcurrentHashMap<BinaryMessenger, Boolean>())
    private val channelMap = ConcurrentHashMap<BinaryMessenger, MethodChannel>()
    private val activeChannels = CopyOnWriteArrayList<MethodChannel>()
    private val networkCallbackRegistered = AtomicBoolean(false)

    private fun newConnection(generation: Long) = object : ServiceConnection {
        override fun onServiceConnected(className: ComponentName, service: IBinder) {
            GlobalState.runLock.withLock {
                if (connection !== this || generation != GlobalState.stopGate.generation) return
                bindTimeoutJob?.cancel()
                bindTimeoutJob = null
                meowService = when (service) {
                    is MeowXVpnService.LocalBinder -> service.getService()
                    is MeowXService.LocalBinder -> service.getService()
                    else -> throw Exception("invalid binder")
                }
            }
            handleStartService(generation)
        }

        override fun onServiceDisconnected(arg: ComponentName) {
            if (connection !== this) return
            meowService = null
            if (GlobalState.currentRunState == RunState.START) {
                android.util.Log.w("VpnPlugin", "Service unexpectedly disconnected while running, syncing state")
                GlobalState.updateRunState(RunState.STOP)
                ServicePlugin.notifyVpnStartFailed()
                ServicePlugin.notifyRunStateChanged(RunState.STOP)
            }
        }
    }

    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        val isFirstAttach = attachedMessengers.isEmpty()
        attachedMessengers.add(flutterPluginBinding.binaryMessenger)

        if (job.isCancelled) {
            job = SupervisorJob()
            scope = CoroutineScope(Dispatchers.Default + job as kotlin.coroutines.CoroutineContext)
        }

        val channel = MethodChannel(flutterPluginBinding.binaryMessenger, "vpn")
        channel.setMethodCallHandler(this)
        channelMap[flutterPluginBinding.binaryMessenger] = channel
        activeChannels.add(channel)

        if (isFirstAttach) {
            scope.launch { registerNetworkCallback() }
        }

        scope.launch {
            var dns = when {
                lastDns.isNotBlank() -> lastDns
                else -> getCurrentDns()
            }
            if (dns.isBlank()) {
                delay(1000)
                dns = getCurrentDns()
                if (dns.isNotBlank()) lastDns = dns
            }
            withContext(Dispatchers.Main) {
                runCatching {
                    channel.invokeMethod("dnsChanged", dns)
                }
            }
        }

        if (GlobalState.currentRunState == RunState.START && meowService == null) {
            android.util.Log.d("VpnPlugin", "VPN is running but service connection lost, rebinding...")
            options?.let { bindService() }
        }
    }

    override fun onDetachedFromEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        attachedMessengers.remove(flutterPluginBinding.binaryMessenger)
        channelMap.remove(flutterPluginBinding.binaryMessenger)?.let { channel ->
            channel.setMethodCallHandler(null)
            activeChannels.remove(channel)
        }

        if (attachedMessengers.isEmpty()) {
            unRegisterNetworkCallback()
            job.cancel()
        }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "start" -> {
                try {
                    val data = call.argument<String>("data")
                    if (data == null) {
                        result.error("INVALID_ARGUMENT", "data parameter is required", null)
                        return
                    }
                    val vpnOptions = Gson().fromJson(data, VpnOptions::class.java)
                    handleStart(vpnOptions, result)
                } catch (e: Exception) {
                    android.util.Log.e("VpnPlugin", "Failed to start VPN: ${e.message}")
                    result.error("PARSE_ERROR", "Failed to parse VpnOptions: ${e.message}", null)
                }
            }

            "stop" -> handleStop(result)

            "getLocalIpAddresses" -> {
                result.success(getLocalIpAddresses())
            }

            "getLocalGateways" -> {
                result.success(getLocalGateways())
            }

            "setSmartStopped" -> {
                val value = call.argument<Boolean>("value") ?: false
                GlobalState.isSmartStopped = value
                result.success(true)
            }

            "isSmartStopped" -> {
                result.success(GlobalState.isSmartStopped)
            }

            "smartStop" -> {
                handleSmartStop()
                result.success(true)
            }

            "smartResume" -> {
                val data = call.argument<String>("data")
                result.success(handleSmartResume(Gson().fromJson(data, VpnOptions::class.java)))
            }
            
            "setQuickResponse" -> {
                quickResponseEnabled = call.argument<Boolean>("enabled") ?: false
                result.success(true)
            }

            "updateNotificationSpeed" -> {
                handleUpdateNotificationSpeed(
                    call.argument<String>("profileName") ?: "",
                    call.argument<String>("speedInfo") ?: ""
                )
                result.success(true)
            }

            "status" -> {
                result.success(GlobalState.currentRunState == RunState.START)
            }

            // MeowX：拉订阅「直连」那一路绕开自己的 VPN（见 DirectFetch）；VPN 没开 / 没有物理网络时回 null，Dart 照常直连
            "directFetch" -> {
                val network = (meowService as? MeowXVpnService)?.physicalNetwork
                val url = call.argument<String>("url")
                if (network == null || url == null || GlobalState.currentRunState != RunState.START) {
                    result.success(null)
                    return
                }
                val headers = call.argument<Map<String, String>>("headers") ?: emptyMap()
                val connectTimeout = call.argument<Int>("connectTimeoutMs") ?: 10_000
                val readTimeout = call.argument<Int>("readTimeoutMs") ?: 30_000
                val insecure = call.argument<Boolean>("insecure") ?: false
                scope.launch(Dispatchers.IO) {
                    val reply = runCatching { DirectFetch.get(network, url, headers, connectTimeout, readTimeout, insecure) }
                    withContext(Dispatchers.Main) {
                        reply.fold(
                            onSuccess = { result.success(it) },
                            onFailure = { result.error("DIRECT_FETCH", it.message ?: "", it.javaClass.simpleName) },
                        )
                    }
                }
            }

            else -> {
                result.notImplemented()
            }
        }
    }
    
    fun setQuickResponse(enabled: Boolean) {
        quickResponseEnabled = enabled
    }

    private fun getActivePhysicalNetworks(): Set<Network> {
        val current = networks
        if (current.isNotEmpty()) return current

        val cm = connectivity ?: return emptySet()
        val isPhysical: (Network) -> Boolean = { net ->
            cm.getNetworkCapabilities(net)?.hasTransport(NetworkCapabilities.TRANSPORT_VPN) == false
        }

        val available = cm.allNetworks.filter(isPhysical).toSet()
        if (available.isNotEmpty()) return available

        return cm.activeNetwork?.takeIf(isPhysical)?.let { setOf(it) } ?: emptySet()
    }

    fun getLocalIpAddresses(): List<String> = runCatching {
        getActivePhysicalNetworks().flatMap { network ->
            connectivity?.getLinkProperties(network)
                ?.linkAddresses
                ?.mapNotNull { it.address }
                ?.filter { !it.isLoopbackAddress && it.hostAddress?.contains(":") == false }
                ?.mapNotNull { it.hostAddress }
                ?: emptyList()
        }
    }.getOrElse {
        android.util.Log.e("VpnPlugin", "getLocalIpAddresses error: ${it.message}")
        emptyList()
    }

    fun getLocalGateways(): List<String> = runCatching {
        getActivePhysicalNetworks().flatMap { network ->
            connectivity?.getLinkProperties(network)
                ?.routes
                ?.filter { it.isDefaultRoute() }
                ?.mapNotNull { it.gateway }
                ?.filter {
                    !it.isLoopbackAddress && !it.isAnyLocalAddress &&
                        it.hostAddress?.contains(":") == false
                }
                ?.mapNotNull { it.hostAddress }
                ?: emptyList()
        }
    }.getOrElse {
        android.util.Log.e("VpnPlugin", "getLocalGateways error: ${it.message}")
        emptyList()
    }

    fun handleStart(options: VpnOptions, result: MethodChannel.Result) {
        val caller = job
        GlobalState.stopGate.start { generation ->
            check(caller.isActive) { "VPN engine detached" }
            check(!GlobalState.isCurrentlyStopping()) { "VPN 正在停止，请稍后重试" }
            onUpdateNetwork()
            if (options.enable != this.options?.enable) meowService = null
            this.options = options
            if (options.enable) {
                val app = checkNotNull(GlobalState.getCurrentAppPlugin())
                val ready = app.requestVpnPermission { granted ->
                    if (!caller.isActive || generation != GlobalState.stopGate.generation) return@requestVpnPermission
                    if (granted) {
                        GlobalState.initServiceEngine()
                        handleStartService(generation)
                    } else {
                        ServicePlugin.notifyVpnStartFailed()
                    }
                }
                if (!ready) return@start
            }
            handleStartService(generation, failFast = true)
        }.whenComplete { _, error ->
            if (error == null) result.success(true)
            else result.error("VPN_START", (error.cause ?: error).message, null)
        }
    }

    fun requestGc() {
        invokeDart("gc")
    }

    fun onUpdateNetwork() {
        val dns = getCurrentDns()
        if (dns == lastDns) return
        lastDns = dns
        invokeDart("dnsChanged", dns)
    }

    fun notifyScreenStateChanged(isOn: Boolean) {
        invokeDart("screenStateChanged", isOn)
    }

    private fun getCurrentDns(): String {
        val dnsSet = when {
            networkDnsMap.isNotEmpty() -> networkDnsMap.values.flatMap { it }
            else -> {
                val cm = connectivity
                val activeNetwork = cm?.activeNetwork
                activeNetwork?.let { cm.resolveDns(it) } ?: emptyList()
            }
        }.toSet()
        return when {
            dnsSet.isNotEmpty() -> dnsSet.joinToString(",")
            else -> getAllNetworksDns()
        }
    }

    private fun getAllNetworksDns(): String {
        return runCatching {
            connectivity?.allNetworks?.flatMap { network ->
                connectivity?.resolveDns(network) ?: emptyList()
            }?.filter { it.isNotBlank() }?.toSet()?.joinToString(",") ?: ""
        }.getOrElse { "" }
    }

    private val networkDnsMap = ConcurrentHashMap<Network, List<String>>()

    private val callback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) {
            networks.add(network)
            handleNetworkChange()
            invokeDart("networkChanged")
        }

        override fun onLost(network: Network) {
            networks.remove(network)
            networkDnsMap.remove(network)
            onUpdateNetwork()
            handleNetworkChange()
            invokeDart("networkChanged")
        }

        override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
            val dnsList = linkProperties.dnsServers.map { it.asSocketAddressText(53) }
            networkDnsMap[network] = dnsList
            onUpdateNetwork()
        }
    }

    private val request = NetworkRequest.Builder().apply {
        addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
        addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
        addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_RESTRICTED)
    }.build()

    private fun registerNetworkCallback() {
        if (!networkCallbackRegistered.compareAndSet(false, true)) return
        runCatching {
            networks.clear()
            connectivity?.registerNetworkCallback(request, callback)
        }.onFailure {
            networkCallbackRegistered.set(false)
            android.util.Log.e("VpnPlugin", "Failed to register network callback: ${it.message}")
        }
    }

    private fun unRegisterNetworkCallback() {
        if (!networkCallbackRegistered.compareAndSet(true, false)) return
        runCatching {
            connectivity?.unregisterNetworkCallback(callback)
        }.onFailure {
            android.util.Log.e("VpnPlugin", "Failed to unregister network callback: ${it.message}")
        }.also {
            networks.clear()
            networkDnsMap.clear()
            onUpdateNetwork()
        }
    }
    
    private fun handleNetworkChange() {
        val currentNetworkType = getCurrentNetworkType()
        if (lastNetworkType == null) {
            lastNetworkType = currentNetworkType
            return
        }

        if (currentNetworkType != lastNetworkType) {
            lastNetworkType = currentNetworkType

            ServicePlugin.notifyNetworkChanged()
            invokeDart("networkChanged")

            if (!quickResponseEnabled) return

            quickResponseJob?.cancel()
            quickResponseJob = scope.launch {
                delay(150)
                if (GlobalState.currentRunState == RunState.START) {
                    android.util.Log.d("VpnPlugin", "Quick Response: Network changed, notifying Dart")
                    ServicePlugin.notifyQuickResponse()
                }
            }
        }
    }

    private fun invokeDart(method: String, arguments: Any? = null) {
        if (activeChannels.isEmpty()) return
        scope.launch {
            withContext(Dispatchers.Main) {
                activeChannels.forEach { channel ->
                    runCatching { channel.invokeMethod(method, arguments) }
                        .onFailure {
                            android.util.Log.w("VpnPlugin", "invokeDart($method) failed: ${it.message}")
                        }
                }
            }
        }
    }
    
    private fun getCurrentNetworkType(): Int {
        val activeNetwork = connectivity?.activeNetwork ?: return -1
        val caps = connectivity?.getNetworkCapabilities(activeNetwork) ?: return -1
        return when {
            caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) -> 1
            caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> 2
            caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> 3
            else -> 0
        }
    }

    private suspend fun startForeground() {
        val shouldUpdate = GlobalState.runLock.withLock {
            GlobalState.currentRunState == RunState.START || GlobalState.isSmartStopped
        }
        if (!shouldUpdate) return

        try {
            meowService?.startForeground()
        } catch (e: Exception) {
            android.util.Log.e("VpnPlugin", "startForeground error: ${e.message}")
        }
    }

    fun updateNotificationIcon() {
        scope.launch {
            runCatching {
                val context = MeowXApplication.getAppContext()
                val notificationManager = context.getSystemService(android.app.NotificationManager::class.java)
                notificationManager?.cancel(GlobalState.NOTIFICATION_ID)
                (meowService as? MeowXService)?.resetNotificationBuilder()
                (meowService as? MeowXVpnService)?.resetNotificationBuilder()
                meowService?.startForeground()
            }.onFailure {
                android.util.Log.e("VpnPlugin", "updateNotificationIcon error: ${it.message}")
            }
        }
    }

    fun handleUpdateNotificationSpeed(profileName: String, speedInfo: String) {
        if (profileName != GlobalState.currentProfileName ||
            !GlobalState.isSpeedNotificationEnabled
        ) {
            GlobalState.currentProfileName = profileName
            GlobalState.isSpeedNotificationEnabled = true
        }
        updateNotificationSpeed(profileName, speedInfo)
    }

    fun updateNotificationSpeed(profileName: String, speedInfo: String) {
        scope.launch {
            runCatching {
                (meowService as? MeowXVpnService)?.updateNotificationSpeed(profileName, speedInfo)
            }.onFailure {
                android.util.Log.e("VpnPlugin", "updateNotificationSpeed error: ${it.message}")
            }
        }
    }

    fun restoreNotification() {
        scope.launch {
            runCatching {
                (meowService as? MeowXVpnService)?.restoreNotification()
            }.onFailure {
                android.util.Log.e("VpnPlugin", "restoreNotification error: ${it.message}")
            }
        }
    }

    fun setHighPriorityNotification(enabled: Boolean) {
        GlobalState.isNotificationHighPriority = enabled
        (meowService as? MeowXService)?.resetNotificationBuilder()
        (meowService as? MeowXVpnService)?.resetNotificationBuilder()
        if (GlobalState.currentRunState == RunState.START) {
            scope.launch {
                startForeground()
            }
        }
    }

    fun getStatus(): Boolean {
        return GlobalState.runLock.withLock {
            GlobalState.currentRunState == RunState.START && meowService != null
        }
    }

    private fun handleStartService(generation: Long, failFast: Boolean = false) {
        GlobalState.runLock.withLock {
            if (generation != GlobalState.stopGate.generation) return
            if (meowService == null) {
                bindService(failFast)
                return
            }
        }
        
        scope.launch {
            try {
                if (options?.enable == true && android.net.VpnService.prepare(MeowXApplication.getAppContext()) != null) {
                    // Permission can be revoked between the consent check and service startup.
                    if (generation != GlobalState.stopGate.generation) return@launch
                    android.util.Log.w("VpnPlugin", "VPN permission required before start")
                    handleStop()
                    ServicePlugin.notifyVpnStartFailed()
                    return@launch
                }

                val currentOptions = options
                val startAllowed = GlobalState.runLock.withLock {
                    if (generation != GlobalState.stopGate.generation) return@launch
                    if (GlobalState.currentRunState == RunState.START) {
                        android.util.Log.d("VpnPlugin", "Service already running, refreshing notification")
                        scope.launch { startForeground() }
                        return@withLock false
                    }
                    if (currentOptions == null) {
                        android.util.Log.e("VpnPlugin", "Start failed: options is null")
                        GlobalState.updateRunState(RunState.STOP)
                        return@withLock false
                    }
                    GlobalState.updateRunState(RunState.START)
                    lastStartForegroundParams = null
                    true
                }

                if (!startAllowed || currentOptions == null) return@launch

                startCurrentCore(generation, retry = true, notifyOnFailure = true)
            } catch (e: Exception) {
                if (generation != GlobalState.stopGate.generation) return@launch
                android.util.Log.e("VpnPlugin", "Fatal error in start flow: ${e.message}")
                handleStop()
                ServicePlugin.notifyVpnStartFailed()
            }
        }
    }

    fun applyAppRouting(access: AccessControl, result: MethodChannel.Result) {
        val current = options
        if (current == null || !current.enable) {
            result.success(null)
            return
        }
        options = current.copy(accessControl = access)
        val vpn = meowService as? MeowXVpnService
        if (vpn == null || !getStatus()) {
            result.success(null)
            return
        }
        scope.launch {
            runCatching {
                tunnelStartLock.withLock {
                    val latest = options ?: return@withLock
                    if (!latest.enable || meowService !== vpn || !getStatus() ||
                        GlobalState.isSmartStopped || vpn.establishedAppRouting == latest.accessControl) return@withLock

                    RustTunBackend.replaceAppRouting(vpn, latest)
                }
            }.onSuccess { result.success(null) }
                .onFailure { result.error("VPN_APP_ROUTING", it.message, null) }
        }
    }

    private suspend fun startCurrentCore(generation: Long, retry: Boolean, notifyOnFailure: Boolean) {
        tunnelStartLock.withLock {
            val current = options ?: return
            if (generation == GlobalState.stopGate.generation && getStatus()) {
                performStartCore(current, generation, retry, notifyOnFailure)
            }
        }
    }

    private suspend fun performStartCore(
        currentOptions: VpnOptions,
        generation: Long,
        retry: Boolean,
        notifyOnFailure: Boolean
    ) {
        val service = meowService ?: return
        var fd: Int? = 0
        try {
            fd = service.start(currentOptions)
        } catch (e: Exception) {
            android.util.Log.e("VpnPlugin", "First start attempt failed: ${e.message}")
        }

        if (fd == null || (currentOptions.enable && fd <= 0)) {
            if (retry) {
                android.util.Log.w("VpnPlugin", "VPN establish failed, retrying...")
                delay(300)
                if (generation != GlobalState.stopGate.generation || meowService !== service) return
                try {
                    fd = service.start(currentOptions)
                } catch (e: Exception) {
                    android.util.Log.e("VpnPlugin", "Retry start failed: ${e.message}")
                }
            }
        }

        if (fd == null || (currentOptions.enable && fd <= 0)) {
            if (generation != GlobalState.stopGate.generation) return
            android.util.Log.e("VpnPlugin", "VPN start failed after all attempts")
            handleStop()
            if (notifyOnFailure) {
                ServicePlugin.notifyVpnStartFailed()
            }
            return
        }

        val canStart = GlobalState.runLock.withLock {
            if (generation != GlobalState.stopGate.generation || meowService !== service) return@withLock false
            if (GlobalState.currentRunState != RunState.START) {
                meowService?.stop()
                false
            } else true
        }
        if (!canStart) {
            if (fd != null && fd > 0) android.os.ParcelFileDescriptor.adoptFd(fd).close()
            return
        }

        val vpn = service as? MeowXVpnService
        if (RustTunBackend.enabled && vpn != null && currentOptions.enable) {
            try {
                RustTunBackend.start(vpn, requireNotNull(fd), currentOptions)
            } catch (e: Exception) {
                if (generation != GlobalState.stopGate.generation) return
                android.util.Log.e("VpnPlugin", "Rust TUN start failed: ${e.message}")
                handleStop()
                if (notifyOnFailure) ServicePlugin.notifyVpnStartFailed()
                return
            }
        }

        val started = GlobalState.runLock.withLock {
            if (generation != GlobalState.stopGate.generation || GlobalState.currentRunState != RunState.START) {
                return@withLock false
            }
            // Permission can return the activity to the foreground before the tunnel is ready.
            if (currentOptions.enable) ServicePlugin.notifyRunStateChanged(RunState.START)
            scope.launch {
                startForeground()
                startVpnCoreService()
            }
            if (currentOptions.dozeSuspend) {
                suspendModule?.uninstall()
                suspendModule = SuspendModule(MeowXApplication.getAppContext())
                suspendModule?.install()
            }
            true
        }
        if (!started) return stopTun()
        onUpdateNetwork()
    }

    private fun startVpnCoreService() {
        GlobalState.runLock.withLock {
            if (GlobalState.currentRunState != RunState.START || meowService !is MeowXVpnService) return
            val context = MeowXApplication.getAppContext()
            // Android unbinds VpnService as soon as its TUN disappears. Give the
            // core its own started lifetime so Android can restore an active session.
            runCatching {
                context.startService(Intent(context, MeowXService::class.java))
            }.onFailure {
                android.util.Log.w("VpnPlugin", "Could not start VPN core service", it)
            }
        }
    }

    private fun protect(fd: Int): Boolean {
        var retries = 0
        while (retries < 5) {
            val success = runCatching {
                (meowService as? MeowXVpnService)?.protect(fd) == true
            }.getOrDefault(false)
            
            if (success) return true
            
            retries++
            if (retries < 5) {
                Thread.sleep(60)
            }
        }
        android.util.Log.e("VpnPlugin", "protect failed for fd $fd after retries")
        return false
    }

    private fun resolverProcess(
        protocol: Int,
        source: InetSocketAddress,
        target: InetSocketAddress,
        uid: Int,
    ): String = runCatching {
        val nextUid = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            connectivity?.getConnectionOwnerUid(protocol, source, target) ?: -1
        } else {
            uid
        }
        if (nextUid == -1) {
            return@runCatching ""
        }
        uidPageNameMap.getOrPut(nextUid) {
            MeowXApplication.getAppContext().packageManager?.getPackagesForUid(nextUid)
                ?.firstOrNull() ?: ""
        }
    }.getOrElse {
        android.util.Log.e("VpnPlugin", "resolverProcess error: ${it.message}")
        ""
    }

    private fun stopTun() {
        RustTunBackend.stop()
    }

    fun handleStop(result: MethodChannel.Result? = null) {
        val done = GlobalState.stopGate.stop(::stopService)
        if (result != null) done.whenComplete { _, error ->
            if (error == null) result.success(true)
            else result.error("VPN_STOP", error.message, null)
        }
    }

    private fun stopService() {
        var failure: Throwable? = null
        fun cleanup(action: () -> Unit) {
            runCatching(action).onFailure {
                android.util.Log.e("VpnPlugin", "VPN stop error", it)
                if (failure == null) failure = it
            }
        }

        val serviceRef: BaseServiceInterface?
        val binding: ServiceConnection?
        GlobalState.runLock.withLock {
            serviceRef = meowService
            meowService = null
            binding = connection
            connection = null
            bindTimeoutJob?.cancel()
            bindTimeoutJob = null
            GlobalState.isSmartStopped = false
            cleanup { GlobalState.updateRunState(RunState.STOP) }
            cleanup { ServicePlugin.notifyRunStateChanged(RunState.STOP) }
        }

        val context = MeowXApplication.getAppContext()
        cleanup { context.stopService(Intent(context, MeowXService::class.java)) }
        cleanup { suspendModule?.uninstall() }
        suspendModule = null
        cleanup { stopTun() }
        cleanup { serviceRef?.stop() }
        if (binding != null) cleanup { context.unbindService(binding) }
        cleanup { context.stopService(Intent(context, MeowXVpnService::class.java)) }
        runCatching {
            context.getSystemService<android.app.NotificationManager>()
                ?.cancel(GlobalState.NOTIFICATION_ID)
        }.onFailure {
            android.util.Log.e("VpnPlugin", "cancel notification error: ${it.message}")
        }

        failure?.let { throw it }
    }

    fun handleSmartStop() {
        GlobalState.runLock.withLock {
            if (GlobalState.currentRunState == RunState.STOP) return
            GlobalState.updateRunState(RunState.STOP)
            GlobalState.isSmartStopped = true
        }
        suspendModule?.uninstall()
        suspendModule = null
        stopTun()
        RustTunBackend.sleep(true)
        (meowService as? MeowXService)?.resetNotificationBuilder()
        (meowService as? MeowXVpnService)?.resetNotificationBuilder()
        scope.launch {
            startForeground()
        }
        scope.launch(Dispatchers.Main) {
            Toast.makeText(MeowXApplication.getAppContext(), "MeowX 已暂停代理", Toast.LENGTH_SHORT).show()
        }
        ServicePlugin.notifyNetworkChanged()
    }

    fun handleSmartResume(options: VpnOptions): Boolean {
        val generation = GlobalState.stopGate.generation
        scope.launch {
            val startAllowed = GlobalState.runLock.withLock {
                if (generation != GlobalState.stopGate.generation || GlobalState.isCurrentlyStopping()) return@withLock false
                if (GlobalState.currentRunState == RunState.START) return@withLock false
                GlobalState.isSmartStopped = false
                this@VpnPlugin.options = options

                if (meowService == null) {
                    bindService()
                    return@withLock false
                }

                GlobalState.updateRunState(RunState.START)
                lastStartForegroundParams = null
                true
            }
            if (!startAllowed) return@launch

            RustTunBackend.sleep(false)
            (meowService as? MeowXService)?.resetNotificationBuilder()
            (meowService as? MeowXVpnService)?.resetNotificationBuilder()
            startCurrentCore(generation, retry = false, notifyOnFailure = false)
            if (generation != GlobalState.stopGate.generation) return@launch
            withContext(Dispatchers.Main) {
                Toast.makeText(MeowXApplication.getAppContext(), "MeowX 已恢复代理", Toast.LENGTH_SHORT).show()
            }
            ServicePlugin.notifyNetworkChanged()
        }
        return true
    }

    private fun bindService(failFast: Boolean = false): Unit = GlobalState.runLock.withLock {
        if (GlobalState.isCurrentlyStopping() || bindTimeoutJob?.isActive == true) return
        val context = MeowXApplication.getAppContext()
        val binding = newConnection(GlobalState.stopGate.generation)
        connection?.let { runCatching { context.unbindService(it) } }
        connection = binding
        try {
            val intent = Intent(
                context,
                if (options?.enable == true) MeowXVpnService::class.java else MeowXService::class.java
            )
            check(context.bindService(intent, binding, Context.BIND_AUTO_CREATE)) {
                "bindService returned false (rejected by system)"
            }
            bindTimeoutJob = scope.launch {
                delay(10_000L)
                GlobalState.runLock.withLock {
                    if (connection !== binding || meowService != null) return@launch
                    android.util.Log.w("VpnPlugin", "bindService timeout (10s), resetting bind state")
                    connection = null
                    bindTimeoutJob = null
                    runCatching { context.unbindService(binding) }
                    GlobalState.updateRunState(RunState.STOP)
                    ServicePlugin.notifyVpnStartFailed()
                }
            }
        } catch (e: Exception) {
            connection = null
            android.util.Log.e("VpnPlugin", "bindService error: ${e.message}")
            if (failFast) throw e
            ServicePlugin.notifyVpnStartFailed()
        }
    }
}
