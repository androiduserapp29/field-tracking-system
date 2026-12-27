from pathlib import Path
import re

lt, gt = chr(60), chr(62)

main_dart = Path("mobile_app/lib/main.dart")
if main_dart.exists():
    dart_txt = main_dart.read_text(encoding="utf-8")
    dart_txt = re.sub(
        r"Future>\s*_readNativeMonitor\(\)",
        f"Future{lt}Map{lt}String, dynamic{gt}{gt} _readNativeMonitor()",
        dart_txt,
    )
    main_dart.write_text(dart_txt, encoding="utf-8")

manifest = Path("mobile_app/android/app/src/main/AndroidManifest.xml")
if manifest.exists():
    txt = manifest.read_text(encoding="utf-8")
    perms = [
        ("android.permission.ACCESS_FINE_LOCATION", ""),
        ("android.permission.ACCESS_COARSE_LOCATION", ""),
        ("android.permission.READ_CALL_LOG", ""),
        ("android.permission.READ_PHONE_STATE", ""),
        ("android.permission.PACKAGE_USAGE_STATS", ' tools:ignore="ProtectedPermissions"'),
    ]
    for perm, extra in perms:
        if perm not in txt:
            if "PACKAGE_USAGE_STATS" in perm and "xmlns:tools=" not in txt:
                txt = txt.replace(f"{lt}manifest ", f'{lt}manifest xmlns:tools="http://schemas.android.com/tools" ', 1)
            line = f'    {lt}uses-permission android:name="{perm}"{extra} /{gt}\n'
            txt = txt.replace(f"{lt}application", line + f"    {lt}application", 1)
    manifest.write_text(txt, encoding="utf-8")

kt_files = list(Path("mobile_app/android/app/src/main/kotlin").rglob("MainActivity.kt"))
if kt_files:
    kt = kt_files[0]
    pkg = next(
        (l for l in kt.read_text(encoding="utf-8").splitlines() if l.startswith("package ")),
        "package com.kitchener.field_tracker",
    )
    map_type = f"Map{lt}String, Any{gt}"
    list_type = f"List{lt}{map_type}{gt}"
    empty_call = f"emptyList{lt}{map_type}{gt}()"
    mut_call = f"mutableListOf{lt}{map_type}{gt}()"

    body = f"""

import android.app.usage.UsageStatsManager
import android.content.Context
import android.provider.CallLog
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale

class MainActivity : FlutterActivity() {{
    private val CHANNEL = "kitchener/native_monitor"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler {{ call, result ->
            if (call.method == "getMonitorData") {{
                try {{
                    result.success(
                        mapOf(
                            "screen_usage" to getScreenUsage(),
                            "call_logs" to getCallLogs()
                        )
                    )
                }} catch (e: Exception) {{
                    result.success(
                        mapOf(
                            "screen_usage" to {empty_call},
                            "call_logs" to {empty_call}
                        )
                    )
                }}
            }} else {{
                result.notImplemented()
            }}
        }}
    }}

    private fun getScreenUsage(): {list_type} {{
        val usm = getSystemService(Context.USAGE_STATS_SERVICE) as? UsageStatsManager ?: return emptyList()
        val cal = Calendar.getInstance().apply {{
            set(Calendar.HOUR_OF_DAY, 0)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
        }}
        val stats = usm.queryUsageStats(
            UsageStatsManager.INTERVAL_DAILY,
            cal.timeInMillis,
            System.currentTimeMillis()
        ) ?: return emptyList()
        val merged = mutableMapOf<String, Long>()
        for (s in stats) {{
            if (s.totalTimeInForeground > 0L) {{
                merged[s.packageName] = (merged[s.packageName] ?: 0L) + s.totalTimeInForeground
            }}
        }}
        return merged.entries.sortedByDescending {{ it.value }}.take(15).map {{ (pkg, ms) ->
            val mins = ms / 60000L
            mapOf("app" to pkg, "minutes" to mins, "duration" to "${{mins}}m")
        }}
    }}

    private fun getCallLogs(): {list_type} {{
        val out = {mut_call}
        val fmt = SimpleDateFormat("dd MMM HH:mm", Locale.getDefault())
        try {{
            contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                arrayOf(
                    CallLog.Calls.NUMBER,
                    CallLog.Calls.TYPE,
                    CallLog.Calls.DATE,
                    CallLog.Calls.DURATION
                ),
                null,
                null,
                "${{CallLog.Calls.DATE}} DESC"
            )?.use {{ c ->
                val ni = c.getColumnIndex(CallLog.Calls.NUMBER)
                val ti = c.getColumnIndex(CallLog.Calls.TYPE)
                val di = c.getColumnIndex(CallLog.Calls.DATE)
                val duri = c.getColumnIndex(CallLog.Calls.DURATION)
                var count = 0
                while (c.moveToNext() && count < 20) {{
                    val type = when (if (ti >= 0) c.getInt(ti) else 0) {{
                        CallLog.Calls.INCOMING_TYPE -> "Incoming"
                        CallLog.Calls.OUTGOING_TYPE -> "Outgoing"
                        CallLog.Calls.MISSED_TYPE -> "Missed"
                        else -> "Other"
                    }}
                    out.add(
                        mapOf(
                            "number" to (if (ni >= 0) c.getString(ni) ?: "Unknown" else "Unknown"),
                            "type" to type,
                            "time" to fmt.format(Date(if (di >= 0) c.getLong(di) else 0L)),
                            "duration" to "${{if (duri >= 0) c.getInt(duri) else 0}}s",
                            "recording" to "Android 10+ OS restricted"
                        )
                    )
                    count++
                }}
            }}
        }} catch (_: SecurityException) {{}}
        return out
    }}
}}
"""
    kt.write_text(pkg + body, encoding="utf-8")

settings = Path("mobile_app/android/settings.gradle")
if settings.exists():
    st = settings.read_text(encoding="utf-8")
    st = re.sub(
        r'id\s+"org\.jetbrains\.kotlin\.android"\s+version\s+"[^"]+"',
        'id "org.jetbrains.kotlin.android" version "1.9.24"',
        st,
    )
    if "com.google.gms.google-services" not in st and "plugins {" in st:
        st = st.replace(
            "plugins {",
            'plugins {\n    id "com.google.gms.google-services" version "4.4.2" apply false',
            1,
        )
    settings.write_text(st, encoding="utf-8")

root_gradle = Path("mobile_app/android/build.gradle")
if root_gradle.exists():
    rt = root_gradle.read_text(encoding="utf-8")
    rt = re.sub(r"ext\.kotlin_version\s*=\s*'[^']+'", "ext.kotlin_version = '1.9.24'", rt)
    root_gradle.write_text(rt, encoding="utf-8")

app_gradle = Path("mobile_app/android/app/build.gradle")
if app_gradle.exists():
    gt = app_gradle.read_text(encoding="utf-8")
    if "com.google.gms.google-services" not in gt:
        if "plugins {" in gt:
            gt = gt.replace("plugins {", 'plugins {\n    id "com.google.gms.google-services"', 1)
        else:
            gt += '\napply plugin: "com.google.gms.google-services"\n'
    gt = re.sub(r'compileSdk\s*=?\s*flutter\.compileSdkVersion', 'compileSdk = 34', gt)
    gt = re.sub(r'targetSdk\s*=?\s*flutter\.targetSdkVersion', 'targetSdk = 34', gt)
    app_gradle.write_text(gt, encoding="utf-8")
