package com.xie.novelai_client

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.graphics.BitmapFactory
import android.os.Build
import android.net.wifi.WifiManager
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import java.io.File

/**
 * 后台生成前台服务（v0.8.36）。
 *
 * 生成/自动超分全程由 Dart 侧经 novelai_client/background 通道启停；
 * 服务只负责保活进程 + 常驻进度通知，不持有生成逻辑，
 * 因此切后台/锁屏时 Flutter 引擎与网络请求不被系统冻结回收。
 * 完成/失败通知也由本文件统一发出（带缩略图，点按回 App）。
 */
class GenerationService : Service() {

    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        // 部分国产 ROM 切后台会冻结进程/断网：CPU 与 WiFi 锁与前台服务同寿命，
        // 服务停即释放，不常驻耗电。生成/超分单任务最长数分钟，超时自动放。
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK, "shuicangyu:generation"
            ).apply { setReferenceCounted(false); acquire(30 * 60 * 1000L) }
        } catch (e: Exception) {
        }
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as WifiManager
            @Suppress("DEPRECATION")
            wifiLock = wm.createWifiLock(
                WifiManager.WIFI_MODE_FULL_LOW_LATENCY, "shuicangyu:generation"
            ).apply { setReferenceCounted(false); acquire() }
        } catch (e: Exception) {
        }
    }

    override fun onDestroy() {
        try { if (wakeLock?.isHeld == true) wakeLock?.release() } catch (e: Exception) {}
        try { if (wifiLock?.isHeld == true) wifiLock?.release() } catch (e: Exception) {}
        wakeLock = null
        wifiLock = null
        super.onDestroy()
    }

    // Android 15 dataSync 前台服务超时回调：停服务保进程不被系统强杀记过
    override fun onTimeout(startId: Int) {
        stopSelf()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val title = intent?.getStringExtra(EXTRA_TITLE) ?: "正在生成"
        val text = intent?.getStringExtra(EXTRA_TEXT) ?: "生成进行中，可切到后台等待"
        val progress = intent?.getIntExtra(EXTRA_PROGRESS, -1) ?: -1
        val notification = buildProgressNotification(this, title, text, progress)
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIFY_PROGRESS_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                )
            } else {
                startForeground(NOTIFY_PROGRESS_ID, notification)
            }
        } catch (e: Exception) {
            // 个别 ROM 对前台服务类型校验更严：降级无类型再试一次，仍失败则自停，
            // 生成本身在 Dart 侧继续（只是失去保活），不让服务崩溃拖垮 App。
            try {
                startForeground(NOTIFY_PROGRESS_ID, notification)
            } catch (e2: Exception) {
                stopSelf()
            }
        }
        return START_NOT_STICKY
    }

    companion object {
        const val CHANNEL_PROGRESS = "generation_progress"
        const val CHANNEL_DONE = "generation_done"
        const val NOTIFY_PROGRESS_ID = 3601
        const val NOTIFY_DONE_ID = 3602
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_PROGRESS = "progress"

        fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val manager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            if (manager.getNotificationChannel(CHANNEL_PROGRESS) == null) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_PROGRESS, "生成进度",
                        NotificationManager.IMPORTANCE_LOW
                    ).apply {
                        description = "后台生成时的常驻进度通知，保障生成不被系统中断"
                        setShowBadge(false)
                    }
                )
            }
            if (manager.getNotificationChannel(CHANNEL_DONE) == null) {
                manager.createNotificationChannel(
                    NotificationChannel(
                        CHANNEL_DONE, "生成完成",
                        NotificationManager.IMPORTANCE_DEFAULT
                    ).apply {
                        description = "后台生成完成或失败时提醒，点按回到应用看图"
                    }
                )
            }
        }

        private fun contentIntent(context: Context): PendingIntent {
            val intent = Intent(context, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            return PendingIntent.getActivity(
                context, 0, intent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        fun buildProgressNotification(
            context: Context, title: String, text: String, progress: Int
        ): Notification {
            ensureChannels(context)
            val builder = NotificationCompat.Builder(context, CHANNEL_PROGRESS)
                .setSmallIcon(R.drawable.ic_stat_notify)
                .setContentTitle(title)
                .setContentText(text)
                .setOngoing(true)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setContentIntent(contentIntent(context))
                .setCategory(NotificationCompat.CATEGORY_PROGRESS)
            if (progress in 0..100) {
                builder.setProgress(100, progress, false)
            } else {
                builder.setProgress(0, 0, true)
            }
            return builder.build()
        }

        fun updateProgress(context: Context, title: String, text: String, progress: Int) {
            val manager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(
                NOTIFY_PROGRESS_ID,
                buildProgressNotification(context, title, text, progress)
            )
        }

        /** 生成完成/失败通知：完成带缩略图大图样式，点按回 App。 */
        fun notifyResult(
            context: Context, title: String, text: String, imagePath: String?
        ) {
            ensureChannels(context)
            val builder = NotificationCompat.Builder(context, CHANNEL_DONE)
                .setSmallIcon(R.drawable.ic_stat_notify)
                .setContentTitle(title)
                .setContentText(text)
                .setAutoCancel(true)
                .setContentIntent(contentIntent(context))
                .setCategory(NotificationCompat.CATEGORY_STATUS)
                .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            if (!imagePath.isNullOrEmpty() && File(imagePath).exists()) {
                try {
                    // 先量尺寸再按比例采样解码，避免大图（超分 x4）整图进内存
                    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeFile(imagePath, bounds)
                    var sample = 1
                    while (bounds.outWidth / sample > 1024 ||
                        bounds.outHeight / sample > 1024
                    ) {
                        sample *= 2
                    }
                    val bitmap = BitmapFactory.decodeFile(
                        imagePath,
                        BitmapFactory.Options().apply { inSampleSize = sample }
                    )
                    if (bitmap != null) {
                        builder.setLargeIcon(bitmap)
                        builder.setStyle(
                            NotificationCompat.BigPictureStyle()
                                .bigPicture(bitmap)
                                .bigLargeIcon(null as android.graphics.Bitmap?)
                        )
                    }
                } catch (e: Exception) {
                    // 缩略图失败不影响通知本身
                }
            }
            val manager =
                context.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
            manager.notify(NOTIFY_DONE_ID, builder.build())
        }
    }
}
