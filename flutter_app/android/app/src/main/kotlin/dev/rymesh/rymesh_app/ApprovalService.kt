package dev.rymesh.rymesh_app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.os.IBinder
import dev.rymesh.mobile.Mobile
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.Proxy
import java.net.URL
import java.net.URLEncoder
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

class ApprovalService : Service() {
    private val worker = Executors.newSingleThreadScheduledExecutor()
    private val posted = mutableMapOf<String, Map<String, List<String>>>()
    @Volatile private var sessionOrigin = ""
    @Volatile private var sessionCookie = ""
    private var watching = false
    private val notifications get() = getSystemService(NotificationManager::class.java)
    private val chinese get() = when (try { Mobile.language() } catch (_: Throwable) { "" }) {
        "zh" -> true
        "en" -> false
        else -> resources.configuration.locales[0].language == "zh"
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val origin = intent?.getStringExtra("origin")
        val cookie = intent?.getStringExtra("cookie")
        if (origin == null || cookie == null) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        sessionOrigin = origin
        sessionCookie = cookie
        if (watching) return START_NOT_STICKY
        watching = true
        notifications.createNotificationChannel(NotificationChannel(
            "console", if (chinese) "控制台" else "Console", NotificationManager.IMPORTANCE_LOW))
        notifications.createNotificationChannel(NotificationChannel(
            "approvals", if (chinese) "审批和提问" else "Approvals and questions", NotificationManager.IMPORTANCE_DEFAULT))
        startForeground(1, Notification.Builder(this, "console")
            .setSmallIcon(R.drawable.ic_stat_rymesh)
            .setColor(0xFF171718.toInt())
            .setContentTitle(if (chinese) "Rymesh 控制台正在运行" else "Rymesh console is running")
            .setContentIntent(openApp(null, null)).setOngoing(true).build())
        worker.scheduleWithFixedDelay({
            try { poll(sessionOrigin, sessionCookie) }
            catch (_: Exception) { /* A failed poll must not clear pending notifications. */ }
        }, 0, 5, TimeUnit.SECONDS)
        return START_NOT_STICKY
    }

    private fun openApp(node: String?, session: String?): PendingIntent {
        val intent = Intent(this, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        if (node != null && session != null) {
            intent.data = android.net.Uri.Builder().scheme("rymesh-notification")
                .authority("chat").appendPath(node).appendPath(session).build()
        }
        return PendingIntent.getActivity(this, 0, intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
    }

    private fun get(origin: String, cookie: String, path: String): JSONObject {
        val conn = URL(origin + path).openConnection(Proxy.NO_PROXY) as HttpURLConnection
        try {
            conn.instanceFollowRedirects = false
            conn.connectTimeout = 3000
            conn.readTimeout = 5000
            conn.setRequestProperty("Cookie", cookie)
            return JSONObject(conn.inputStream.bufferedReader(Charsets.UTF_8).use { it.readText() })
        } finally { conn.disconnect() }
    }

    private fun JSONArray.objects() = (0 until length()).map(::getJSONObject)

    private fun poll(origin: String, cookie: String) {
        if (Build.VERSION.SDK_INT >= 33 &&
            checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) return
        val nodes = get(origin, cookie, "/api/nodes?fast=1").getJSONArray("nodes").objects()
        val known = nodes.map { it.getString("id") }.toSet()
        for (removed in posted.keys.toSet() - known) update(removed, emptyList())
        for (node in nodes) {
            val id = node.getString("id")
            val prefix = if (id == "local") "" else "/n/" + URLEncoder.encode(id, "UTF-8")
            try {
                update(id, get(origin, cookie, "$prefix/api/permissions")
                    .optJSONArray("permissions")?.objects().orEmpty())
            } catch (_: Exception) { /* Keep notifications for a temporarily unreachable node. */ }
        }
    }

    private fun update(node: String, permissions: List<JSONObject>) {
        val pending = permissions.filter { it.optString("status") == "pending" &&
            it.optString("session_id").isNotEmpty() }.groupBy { it.getString("session_id") }
        val previous = posted[node].orEmpty()
        // Include request IDs so a new request in the same chat can alert again.
        val current = pending.mapValues { (_, requests) -> requests.map { it.getString("id") }.sorted() }
        for (session in previous.keys) {
            if (session !in current) notifications.cancel("$node/$session", 2)
        }
        for ((session, ids) in current) {
            if (previous[session] == ids) continue
            val request = pending.getValue(session).first()
            val title = when (request.optString("kind")) {
                "question" -> if (chinese) "Agent 在提问" else "The agent has a question"
                "plan" -> if (chinese) "计划待批准" else "Plan awaiting approval"
                else -> if (chinese) "需要审批" else "Approval needed"
            }
            val conversation = request.optString("session_title").ifBlank {
                if (chinese) "会话 "+session.take(8) else "Conversation "+session.take(8)
            }
            notifications.notify("$node/$session", 2, Notification.Builder(this, "approvals")
                .setSmallIcon(R.drawable.ic_stat_rymesh)
                .setColor(0xFF171718.toInt())
                .setContentTitle(title)
                .setContentText(conversation).setVisibility(Notification.VISIBILITY_PRIVATE)
                .setContentIntent(openApp(node, session)).setAutoCancel(true).build())
        }
        if (current.isEmpty()) posted.remove(node)
        else posted[node] = current
    }

    override fun onDestroy() {
        worker.shutdownNow()
        super.onDestroy()
    }
}
