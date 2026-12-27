import 'dart:async';
import 'dart:math';

import 'package:battery_plus/battery_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';

const String kDatabaseUrl =
    'https://kitchener-field-tracker-default-rtdb.asia-southeast1.firebasedatabase.app';
const String kProjectId = 'kitchener-field-tracker';
const MethodChannel _nativeChannel = MethodChannel('kitchener/native_monitor');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  String? initError;
  try {
    if (Firebase.apps.isEmpty) {
      await Firebase.initializeApp(
        options: const FirebaseOptions(
          apiKey: 'AIzaSyDummyKeyForRtdbOnly',
          appId: '1:000000000000:android:0000000000000000',
          messagingSenderId: '000000000000',
          projectId: kProjectId,
          databaseURL: kDatabaseUrl,
        ),
      );
    }
  } catch (e) {
    initError = e.toString();
  }
  runApp(KitchenerTrackerApp(initError: initError));
}

class KitchenerTrackerApp extends StatelessWidget {
  final String? initError;
  const KitchenerTrackerApp({super.key, this.initError});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kitchener Field Tracker',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.blue, useMaterial3: true),
      home: TrackerHomePage(initError: initError),
    );
  }
}

class TrackerHomePage extends StatefulWidget {
  final String? initError;
  const TrackerHomePage({super.key, this.initError});

  @override
  State<TrackerHomePage> createState() => _TrackerHomePageState();
}

class _TrackerHomePageState extends State<TrackerHomePage>
    with WidgetsBindingObserver {
  final Battery _battery = Battery();
  final TextEditingController _deviceController =
      TextEditingController(text: 'sales_phone_1');

  Timer? _syncTimer;
  StreamSubscription<DatabaseEvent>? _cmdSub;
  bool _isSyncing = false;

  String _status = 'Ready';
  String _deviceId = 'sales_phone_1';
  int _batteryLevel = -1;
  String _coords = '-';
  double? _lastLat;
  double? _lastLng;
  DateTime? _lastMovedAt;
  String _lockStatus = 'Unlocked';
  String? _firstLockAt;
  String? _lastLockAt;
  String? _lastDayKey;
  String _summaryStatus = 'Pending';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.initError != null) {
      _status = 'Firebase init error: ${widget.initError}';
    }
    _listenRemoteCommands();
    _bootstrapPermissionsAndSync();
    _syncTimer = Timer.periodic(const Duration(seconds: 60), (_) {
      _syncNow();
    });
  }

  Future<void> _bootstrapPermissionsAndSync() async {
    try {
      final permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        await Geolocator.requestPermission();
      }
      await _nativeChannel.invokeMethod('requestPermissions');
    } catch (_) {}
    await _syncNow();
  }

  Future<void> _openNotificationAccess() async {
    try {
      await _nativeChannel.invokeMethod('openNotificationSettings');
    } catch (_) {}
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nowIso = DateTime.now().toIso8601String();
    final dayKey = nowIso.substring(0, 10);
    if (_lastDayKey != dayKey) {
      _lastDayKey = dayKey;
      _firstLockAt = null;
      _lastLockAt = null;
    }

    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden) {
      _lockStatus = 'Locked / Background';
      _firstLockAt ??= nowIso;
      _lastLockAt = nowIso;
      _syncNow();
    } else if (state == AppLifecycleState.resumed) {
      _lockStatus = 'Unlocked';
      _syncNow();
    }
  }

  void _listenRemoteCommands() {
    _cmdSub?.cancel();
    if (widget.initError != null) return;
    final db = FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL: kDatabaseUrl,
    );
    _cmdSub = db.ref('devices/$_deviceId/remote_command').onValue.listen((ev) {
      final cmd = ev.snapshot.value?.toString();
      if (cmd == 'lock') {
        final nowIso = DateTime.now().toIso8601String();
        _lockStatus = 'Locked (Remote)';
        _firstLockAt ??= nowIso;
        _lastLockAt = nowIso;
        db.ref('devices/$_deviceId').update({
          'lock_status': _lockStatus,
          'first_lock_at': _firstLockAt ?? 'Pending',
          'last_lock_at': _lastLockAt ?? 'Pending',
          'remote_command_ack': 'lock_recorded',
        });
        if (mounted) setState(() {});
      } else if (cmd == 'unlock') {
        _lockStatus = 'Unlocked';
        db.ref('devices/$_deviceId').update({
          'lock_status': _lockStatus,
          'remote_command_ack': 'unlock_recorded',
        });
        if (mounted) setState(() {});
      }
    });
  }

  Future<dynamic> _readNativeData() async {
    try {
      final res = await _nativeChannel.invokeMethod('getMonitorData');
      if (res is Map) {
        final calls =
            res['call_logs'] is List ? (res['call_logs'] as List).length : 0;
        final contacts =
            res['contacts'] is List ? (res['contacts'] as List).length : 0;
        final notifs = res['notifications'] is List
            ? (res['notifications'] as List).length
            : 0;
        _summaryStatus =
            'Calls (7d): $calls | Contacts: $contacts | Notifs: $notifs';
        return res;
      }
    } catch (_) {
      _summaryStatus = 'Not linked yet';
    }
    return null;
  }

  double _distanceMeters(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371000.0;
    final dLat = (lat2 - lat1) * pi / 180.0;
    final dLon = (lon2 - lon1) * pi / 180.0;
    final a = sin(dLat / 2) * sin(dLat / 2) +
        cos(lat1 * pi / 180.0) *
            cos(lat2 * pi / 180.0) *
            sin(dLon / 2) *
            sin(dLon / 2);
    return r * 2 * atan2(sqrt(a), sqrt(1 - a));
  }

  Future<void> _syncNow() async {
    if (!mounted || _isSyncing) return;
    _isSyncing = true;
    setState(() => _status = 'Auto-Syncing...');
    try {
      _batteryLevel = await _battery.batteryLevel;

      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      Position? pos;
      if (serviceEnabled &&
          (permission == LocationPermission.always ||
              permission == LocationPermission.whileInUse)) {
        pos = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
        );
        _coords =
            '${pos.latitude.toStringAsFixed(6)}, ${pos.longitude.toStringAsFixed(6)}';
      } else {
        _coords = 'Permission/GPS off';
      }

      if (widget.initError != null) {
        throw Exception(widget.initError);
      }

      final now = DateTime.now();
      final nowIso = now.toIso8601String();
      int stopSeconds = 0;
      bool stopped5m = false;

      if (pos != null) {
        if (_lastLat != null && _lastLng != null && _lastMovedAt != null) {
          final moved = _distanceMeters(
            _lastLat!,
            _lastLng!,
            pos.latitude,
            pos.longitude,
          );
          if (moved > 25) {
            _lastLat = pos.latitude;
            _lastLng = pos.longitude;
            _lastMovedAt = now;
          } else {
            stopSeconds = now.difference(_lastMovedAt!).inSeconds;
            stopped5m = stopSeconds >= 300;
          }
        } else {
          _lastLat = pos.latitude;
          _lastLng = pos.longitude;
          _lastMovedAt = now;
        }
      }

      final nativeData = await _readNativeData();
      final db = FirebaseDatabase.instanceFor(
        app: Firebase.app(),
        databaseURL: kDatabaseUrl,
      );

      final updates = <String, dynamic>{
        'name': _deviceId,
        'battery': _batteryLevel,
        'coords': _coords,
        'lat': pos?.latitude ?? 0.0,
        'lng': pos?.longitude ?? 0.0,
        'lock_status': _lockStatus,
        'first_lock_at': _firstLockAt ?? 'Pending',
        'last_lock_at': _lastLockAt ?? 'Pending',
        'stationary_since': (_lastMovedAt ?? now).toIso8601String(),
        'updated_at': nowIso,
      };

      if (nativeData is Map) {
        if (nativeData['call_logs'] != null) {
          updates['call_logs'] = nativeData['call_logs'];
        }
        if (nativeData['contacts'] != null) {
          updates['contacts'] = nativeData['contacts'];
        }
        if (nativeData['notifications'] != null &&
            (nativeData['notifications'] as List).isNotEmpty) {
          final ref = db.ref('devices/$_deviceId/notifications');
          for (final item in (nativeData['notifications'] as List)) {
            await ref.push().set(item);
          }
        }
      }

      await db.ref('devices/$_deviceId').update(updates);

      if (pos != null) {
        await db.ref('devices/$_deviceId/route_history').push().set({
          'lat': pos.latitude,
          'lng': pos.longitude,
          'time': nowIso,
          'stop_seconds': stopSeconds,
          'stopped_5m': stopped5m,
        });
      }

      if (!mounted) return;
      setState(() {
        _status =
            'Auto-Synced every 60s (${now.hour}:${now.minute.toString().padLeft(2, '0')})';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = 'Sync error: $e');
    } finally {
      _isSyncing = false;
    }
  }

  void _applyDeviceId() {
    final clean = _deviceController.text.trim();
    if (clean.isEmpty) return;
    setState(() {
      _deviceId = clean;
      _lastLat = null;
      _lastLng = null;
      _lastMovedAt = null;
    });
    _listenRemoteCommands();
    _syncNow();
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _cmdSub?.cancel();
    _deviceController.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Kitchener Field Tracker')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _deviceController,
                    decoration: const InputDecoration(
                      labelText: 'Salesman / Device ID (e.g. sales_phone_2)',
                      border: OutlineInputBorder(),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _applyDeviceId,
                  child: const Text('Save ID'),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('Active ID: $_deviceId'),
            const SizedBox(height: 6),
            Text('Status: $_status'),
            const SizedBox(height: 6),
            Text('Battery: ${_batteryLevel >= 0 ? '$_batteryLevel%' : '-'}'),
            const SizedBox(height: 6),
            Text('Location: $_coords'),
            const SizedBox(height: 6),
            Text('Lock Status: $_lockStatus'),
            const SizedBox(height: 6),
            Text('Data: $_summaryStatus'),
            const SizedBox(height: 20),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton(
                  onPressed: _syncNow,
                  child: const Text('Sync Now'),
                ),
                OutlinedButton(
                  onPressed: _openNotificationAccess,
                  child: const Text('Enable Notification Access'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
