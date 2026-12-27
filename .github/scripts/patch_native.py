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
        ("android.permission.READ_CONTACTS", ""),
    ]
    for perm, extra in perms:
        if perm not in txt:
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

import android.Manifest
import android.net.Uri
import android.provider.CallLog
import android.provider.ContactsContract
import androidx.core.app.ActivityCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : FlutterActivity() {{
    private val CHANNEL = "kitchener/native_monitor"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {{
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).setMethodCallHandler {{ call, result ->
            when (call.method) {{
                "requestPermissions" -> {{
                    ActivityCompat.requestPermissions(
                        this,
                        arrayOf(
                            Manifest.permission.READ_CALL_LOG,
                            Manifest.permission.READ_PHONE_STATE,
                            Manifest.permission.READ_CONTACTS
                        ),
                        1001
                    )
                    result.success(true)
                }}
                "getMonitorData" -> {{
                    try {{
                        result.success(
                            mapOf(
                                "call_logs" to getCallLogsLast7Days(),
                                "contacts" to getContacts()
                            )
                        )
                    }} catch (_: Exception) {{
                        result.success(
                            mapOf(
                                "call_logs" to {empty_call},
                                "contacts" to {empty_call}
                            )
                        )
                    }}
                }}
                else -> result.notImplemented()
            }}
        }}
    }}

    private fun lookupContactName(number: String): String {{
        if (number.isBlank()) return "Unknown"
        return try {{
            val uri = Uri.withAppendedPath(
                ContactsContract.PhoneLookup.CONTENT_FILTER_URI,
                Uri.encode(number)
            )
            contentResolver.query(
                uri,
                arrayOf(ContactsContract.PhoneLookup.DISPLAY_NAME),
                null,
                null,
                null
            )?.use {{ c ->
                if (c.moveToFirst()) c.getString(0) ?: number else number
            }} ?: number
        }} catch (_: Exception) {{
            number
        }}
    }}

    private fun getCallLogsLast7Days(): {list_type} {{
        val out = {mut_call}
        val fmt = SimpleDateFormat("dd MMM HH:mm", Locale.getDefault())
        val sevenDaysAgo = System.currentTimeMillis() - (7L * 24L * 60L * 60L * 1000L)
        try {{
            contentResolver.query(
                CallLog.Calls.CONTENT_URI,
                arrayOf(
                    CallLog.Calls.NUMBER,
                    CallLog.Calls.CACHED_NAME,
                    CallLog.Calls.TYPE,
                    CallLog.Calls.DATE,
                    CallLog.Calls.DURATION
                ),
                "${{CallLog.Calls.DATE}} >= ?",
                arrayOf(sevenDaysAgo.toString()),
                "${{CallLog.Calls.DATE}} DESC"
            )?.use {{ c ->
                val ni = c.getColumnIndex(CallLog.Calls.NUMBER)
                val ci = c.getColumnIndex(CallLog.Calls.CACHED_NAME)
                val ti = c.getColumnIndex(CallLog.Calls.TYPE)
                val di = c.getColumnIndex(CallLog.Calls.DATE)
                val duri = c.getColumnIndex(CallLog.Calls.DURATION)
                var count = 0
                while (c.moveToNext() && count < 500) {{
                    val number = if (ni >= 0) c.getString(ni) ?: "Unknown" else "Unknown"
                    val cached = if (ci >= 0) c.getString(ci) else null
                    val name = if (!cached.isNullOrBlank()) cached else lookupContactName(number)
                    val type = when (if (ti >= 0) c.getInt(ti) else 0) {{
                        CallLog.Calls.INCOMING_TYPE -> "Incoming"
                        CallLog.Calls.OUTGOING_TYPE -> "Outgoing"
                        CallLog.Calls.MISSED_TYPE -> "Missed"
                        else -> "Other"
                    }}
                    out.add(
                        mapOf(
                            "number" to number,
                            "contact_name" to name,
                            "type" to type,
                            "time" to fmt.format(Date(if (di >= 0) c.getLong(di) else 0L)),
                            "duration" to "${{if (duri >= 0) c.getInt(duri) else 0}}s"
                        )
                    )
                    count++
                }}
            }}
        }} catch (_: SecurityException) {{}}
        return out
    }}

    private fun getContacts(): {list_type} {{
        val out = {mut_call}
        try {{
            contentResolver.query(
                ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                arrayOf(
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                    ContactsContract.CommonDataKinds.Phone.NUMBER
                ),
                null,
                null,
                "${{ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME}} ASC"
            )?.use {{ c ->
                val ni = c.getColumnIndex(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME)
                val pi = c.getColumnIndex(ContactsContract.CommonDataKinds.Phone.NUMBER)
                var count = 0
                while (c.moveToNext() && count < 1000) {{
                    out.add(
                        mapOf(
                            "name" to (if (ni >= 0) c.getString(ni) ?: "" else ""),
                            "phone" to (if (pi >= 0) c.getString(pi) ?: "" else "")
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
