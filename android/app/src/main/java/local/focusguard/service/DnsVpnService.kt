package local.focusguard.service

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.VpnService
import android.os.Build
import android.os.ParcelFileDescriptor
import android.util.Log
import local.focusguard.Guard
import local.focusguard.R
import local.focusguard.core.Domain
import java.io.FileInputStream
import java.io.FileOutputStream
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.nio.ByteBuffer
import kotlin.concurrent.thread

/**
 * Optional DNS blocker. A local VPN that only routes one fake DNS server address (10.111.222.1)
 * through the tunnel. Queries for listed domains get NXDOMAIN; everything else is forwarded to
 * 1.1.1.1 over a protected socket. No traffic other than DNS goes through the VPN.
 *
 * Blocked: hard-block list (unless unlocked) always; your block list while Focus is on.
 */
class DnsVpnService : VpnService() {
    private var tun: ParcelFileDescriptor? = null
    @Volatile private var running = false

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_STOP) { stopVpn(); stopSelf(); return START_NOT_STICKY }
        if (running) return START_STICKY
        startForegroundNotice()
        val builder = Builder().setSession("Focus Guard DNS")
            .addAddress("10.111.222.2", 32)
            .addDnsServer(FAKE_DNS)
            .addRoute(FAKE_DNS, 32)
            .setBlocking(true)
        runCatching { builder.addDisallowedApplication(packageName) }
        tun = builder.establish() ?: run { stopSelf(); return START_NOT_STICKY }
        running = true
        thread(name = "fg-dns") { loop(tun!!) }
        return START_STICKY
    }

    override fun onDestroy() { stopVpn(); super.onDestroy() }
    override fun onRevoke() { stopVpn(); Guard.setSettings { it.copy(dnsBlock = false) }; super.onRevoke() }

    private fun stopVpn() {
        running = false
        runCatching { tun?.close() }
        tun = null
    }

    private fun loop(fd: ParcelFileDescriptor) {
        val input = FileInputStream(fd.fileDescriptor)
        val output = FileOutputStream(fd.fileDescriptor)
        val upstream = DatagramSocket().also { protect(it); it.soTimeout = 4000 }
        val buf = ByteArray(32767)
        while (running) {
            val n = try { input.read(buf) } catch (_: Exception) { break }
            if (n <= 0) continue
            try {
                val pkt = buf.copyOf(n)
                val reply = handle(pkt, upstream) ?: continue
                synchronized(output) { output.write(reply) }
            } catch (e: Exception) {
                Log.w(TAG, "dns packet failed", e)
            }
        }
        upstream.close()
    }

    /** Handles one IPv4/UDP/53 packet; returns the IPv4 reply packet. */
    private fun handle(p: ByteArray, upstream: DatagramSocket): ByteArray? {
        if ((p[0].toInt() shr 4) != 4) return null
        val ihl = (p[0].toInt() and 0x0f) * 4
        if (p[9].toInt() != 17) return null // UDP only
        val dstPort = ((p[ihl + 2].toInt() and 0xff) shl 8) or (p[ihl + 3].toInt() and 0xff)
        if (dstPort != 53) return null
        val dns = p.copyOfRange(ihl + 8, p.size)
        val name = Dns.questionName(dns) ?: return null
        val host = name.lowercase().removePrefix("www.")
        val blocked = Guard.engine.dnsBlockedDomains()
        val answer = if (Domain.firstMatch(host, blocked) != null) {
            Dns.nxdomain(dns)
        } else {
            upstream.send(DatagramPacket(dns, dns.size, InetAddress.getByName(UPSTREAM), 53))
            val r = DatagramPacket(ByteArray(4096), 4096)
            try { upstream.receive(r) } catch (_: Exception) { return null }
            r.data.copyOf(r.length)
        }
        return Dns.ipv4UdpReply(p, ihl, answer)
    }

    private fun startForegroundNotice() {
        val nm = getSystemService(NotificationManager::class.java)
        if (Build.VERSION.SDK_INT >= 26) nm.createNotificationChannel(NotificationChannel(CHANNEL, "DNS blocker", NotificationManager.IMPORTANCE_LOW))
        val n = Notification.Builder(this, CHANNEL).setContentTitle("Focus Guard DNS blocker is on")
            .setContentText("Listed domains are refused in every app").setSmallIcon(R.drawable.ic_shield).build()
        if (Build.VERSION.SDK_INT >= 34) startForeground(1, n, ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE)
        else startForeground(1, n)
    }

    companion object {
        private const val TAG = "FocusGuard.DNS"
        private const val FAKE_DNS = "10.111.222.1"
        private const val UPSTREAM = "1.1.1.1"
        private const val CHANNEL = "dns"
        private const val ACTION_STOP = "stop"

        /** Starts or stops the VPN to match settings (consent must already be granted). */
        fun refresh(ctx: Context) {
            val want = Guard.settings.value.dnsBlock
            if (want && prepare(ctx) == null) {
                runCatching { ctx.startForegroundService(Intent(ctx, DnsVpnService::class.java)) }
            } else if (!want) {
                runCatching { ctx.startService(Intent(ctx, DnsVpnService::class.java).setAction(ACTION_STOP)) }
            }
        }
    }
}

/** Minimal DNS / IPv4 packet helpers. Pure functions, kept small on purpose. */
object Dns {
    fun questionName(msg: ByteArray): String? {
        if (msg.size < 12) return null
        val qd = ((msg[4].toInt() and 0xff) shl 8) or (msg[5].toInt() and 0xff)
        if (qd < 1) return null
        var i = 12
        val labels = mutableListOf<String>()
        while (i < msg.size) {
            val len = msg[i].toInt() and 0xff
            if (len == 0) break
            if (len and 0xc0 != 0 || i + 1 + len > msg.size) return null
            labels += String(msg, i + 1, len, Charsets.US_ASCII)
            i += 1 + len
        }
        return labels.joinToString(".").ifEmpty { null }
    }

    /** Same id and question, QR=1, RA=1, RCODE=3 (NXDOMAIN), no answers. */
    fun nxdomain(q: ByteArray): ByteArray {
        var end = 12
        while (end < q.size && q[end].toInt() != 0) end += 1 + (q[end].toInt() and 0xff)
        end = minOf(end + 5, q.size) // zero byte + QTYPE + QCLASS
        val r = q.copyOf(end)
        r[2] = ((q[2].toInt() and 0x01) or 0x80).toByte()      // QR + keep RD
        r[3] = 0x83.toByte()                                    // RA + NXDOMAIN
        r[4] = 0; r[5] = 1; r[6] = 0; r[7] = 0; r[8] = 0; r[9] = 0; r[10] = 0; r[11] = 0
        return r
    }

    /** Builds the IPv4/UDP reply to `req` (addresses and ports swapped) carrying `payload`. */
    fun ipv4UdpReply(req: ByteArray, ihl: Int, payload: ByteArray): ByteArray {
        val total = 20 + 8 + payload.size
        val b = ByteBuffer.allocate(total)
        b.put(0x45.toByte()).put(0).putShort(total.toShort()).putShort(0).putShort(0x4000.toShort())
        b.put(64).put(17).putShort(0)
        b.put(req, 16, 4).put(req, 12, 4)                     // src = old dst, dst = old src
        b.put(req, ihl + 2, 2).put(req, ihl, 2)               // ports swapped
        b.putShort((8 + payload.size).toShort()).putShort(0)   // UDP checksum 0 = none (allowed for IPv4)
        b.put(payload)
        val out = b.array()
        var sum = 0
        for (i in 0 until 20 step 2) sum += ((out[i].toInt() and 0xff) shl 8) or (out[i + 1].toInt() and 0xff)
        while (sum shr 16 != 0) sum = (sum and 0xffff) + (sum shr 16)
        val cs = sum.inv() and 0xffff
        out[10] = (cs shr 8).toByte(); out[11] = cs.toByte()
        return out
    }
}
