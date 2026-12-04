package com.miaomiaowux.app.rust.services

import android.annotation.SuppressLint
import android.app.Service
import android.content.Intent
import android.net.VpnService
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.text.SpannableString
import android.text.Spanned
import android.text.style.RelativeSizeSpan
import androidx.core.app.NotificationCompat
import com.miaomiaowux.app.rust.GlobalState
import com.miaomiaowux.app.rust.R
import com.miaomiaowux.app.rust.models.VpnOptions

class MeowXService : Service(), BaseServiceInterface {

    @Volatile
    private var cachedBuilder: NotificationCompat.Builder? = null
    private val binder = LocalBinder()
    @Volatile
    private var hasStartedForeground = false

    private val fairMemoryHelper = FairMemoryHelper("MeowXService")

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (GlobalState.isCurrentlyStopping() || VpnService.prepare(this) != null) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        GlobalState.initServiceEngine(listOf("quick"))
        return START_STICKY
    }

    override fun onBind(intent: Intent): IBinder {
        fairMemoryHelper.register(
            context = this,
            onTrim = { GlobalState.getCurrentVPNPlugin()?.requestGc() },
            onKill = { /* system will kill process; service has no extra state to save */ }
        )
        return binder
    }

    inner class LocalBinder : Binder() {
        fun getService() = this@MeowXService
    }

    override suspend fun start(options: VpnOptions) = 0

    override fun stop() {
        hasStartedForeground = false

        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                stopForeground(true)
            }
        }.onFailure { android.util.Log.e("MeowXService", "Failed to stop foreground: ${it.message}") }

        runCatching {
            getSystemService(android.app.NotificationManager::class.java)
                ?.cancel(GlobalState.NOTIFICATION_ID)
        }.onFailure { android.util.Log.e("MeowXService", "Failed to cancel notification: ${it.message}") }

        stopSelf()
    }

    fun resetNotificationBuilder() {
        cachedBuilder = null
    }

    private suspend fun notificationBuilder() =
        cachedBuilder ?: createMeowXNotificationBuilder().also { cachedBuilder = it }

    @SuppressLint("ForegroundServiceType")
    override suspend fun startForeground() {
        val isSuspended = GlobalState.isSmartStopped
        val isHighPriority = GlobalState.isNotificationHighPriority
        ensureNotificationChannel(isSuspended, isHighPriority)
        val title: String
        val content: String
        if (isSuspended) {
            title = getString(R.string.core_suspended)
            content = getString(R.string.smart_auto_stop_service_running)
        } else {
            title = getString(R.string.core_connected)
            content = getString(R.string.service_running)
        }

        val builder = createMeowXNotificationBuilder(isSuspended, isHighPriority)
        val notification = builder
            .setContentTitle(title)
            .setContentText(content)
            .setStyle(null)
            .build()

        if (!hasStartedForeground) {
            this.startForeground(notification, useSpecialType = !isSuspended)
            hasStartedForeground = true
        } else {
            getSystemService(android.app.NotificationManager::class.java)?.notify(GlobalState.NOTIFICATION_ID, notification)
        }
    }

    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        if (level == 10 || level == 15 || level >= 40) {
            GlobalState.getCurrentVPNPlugin()?.requestGc()
        }
    }

    override fun onDestroy() {
        if (hasStartedForeground) stop()
        fairMemoryHelper.unregister(this)
        super.onDestroy()
    }
}
