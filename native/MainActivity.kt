package com.shield.shield_app

import android.content.Intent
import android.content.pm.ApplicationInfo
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.StatFs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

class MainActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "shield/native")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getApps" -> Thread {
                        try {
                            val list = loadApps()
                            runOnUiThread { result.success(list) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("ERR", e.message, null) }
                        }
                    }.start()

                    "uninstall" -> {
                        val pkg = call.argument<String>("package")
                        val i = Intent(Intent.ACTION_DELETE, Uri.parse("package:$pkg"))
                        i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        startActivity(i)
                        result.success(true)
                    }

                    "packages" -> {
                        try {
                            @Suppress("DEPRECATION")
                            val l = packageManager.getInstalledPackages(0).map { it.packageName }
                            result.success(l)
                        } catch (e: Exception) {
                            result.error("ERR", e.message, null)
                        }
                    }

                    "storage" -> {
                        try {
                            val sf = StatFs(Environment.getExternalStorageDirectory().path)
                            val m = HashMap<String, Long>()
                            m["total"] = sf.totalBytes
                            m["free"] = sf.availableBytes
                            result.success(m)
                        } catch (e: Exception) {
                            result.error("ERR", e.message, null)
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    @Suppress("DEPRECATION")
    private fun loadApps(): List<Map<String, Any?>> {
        val pm = packageManager
        val flags = PackageManager.GET_PERMISSIONS or
            PackageManager.GET_SERVICES or
            PackageManager.GET_RECEIVERS
        val pkgs: List<PackageInfo> = if (Build.VERSION.SDK_INT >= 33) {
            pm.getInstalledPackages(PackageManager.PackageInfoFlags.of(flags.toLong()))
        } else {
            pm.getInstalledPackages(flags)
        }
        val out = ArrayList<Map<String, Any?>>()
        for (p in pkgs) {
            val ai = p.applicationInfo ?: continue
            val sys = (ai.flags and ApplicationInfo.FLAG_SYSTEM) != 0
            val installer: String? = try {
                if (Build.VERSION.SDK_INT >= 30) {
                    pm.getInstallSourceInfo(p.packageName).installingPackageName
                } else {
                    pm.getInstallerPackageName(p.packageName)
                }
            } catch (e: Exception) {
                null
            }
            val map = HashMap<String, Any?>()
            map["name"] = pm.getApplicationLabel(ai).toString()
            map["package"] = p.packageName
            map["system"] = sys
            map["installer"] = installer
            map["perms"] = p.requestedPermissions?.toList() ?: emptyList<String>()
            map["accessibility"] = p.services?.any {
                it.permission == "android.permission.BIND_ACCESSIBILITY_SERVICE"
            } ?: false
            map["notif"] = p.services?.any {
                it.permission == "android.permission.BIND_NOTIFICATION_LISTENER_SERVICE"
            } ?: false
            map["admin"] = p.receivers?.any {
                it.permission == "android.permission.BIND_DEVICE_ADMIN"
            } ?: false
            map["sha"] = if (sys) null else sha256(ai.sourceDir)
            out.add(map)
        }
        return out
    }

    private fun sha256(path: String?): String? {
        if (path == null) return null
        return try {
            val md = MessageDigest.getInstance("SHA-256")
            File(path).inputStream().use { s ->
                val buf = ByteArray(65536)
                while (true) {
                    val n = s.read(buf)
                    if (n < 0) break
                    md.update(buf, 0, n)
                }
            }
            md.digest().joinToString("") { "%02x".format(it) }
        } catch (e: Exception) {
            null
        }
    }
}
