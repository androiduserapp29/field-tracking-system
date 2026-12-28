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
  StreamSubscription<DatabaseEvent>? _deviceSub;
  bool _isSyncing = false;
  int _syncIntervalSec = 60;
  String? _lastHandledSyncReq;

  final List<dynamic> _pendingRoutePoints = [];
  Map<dynamic, dynamic>? _pendingDeviceUpdates;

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
  String _usageNote = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.initError != null) {
      _status = 'Firebase init error: ' + widget.initError.toString();
    }
    _listenDeviceCommandsAndConfig();
    _restartTimer();
    _bootstrapPermissionsAndSync();
  }

  void _restartTimer() {
    _syncTimer?.cancel();
    final safeSec = _syncIntervalSec.clamp(30, 3600);
    _syncTimer = Timer.periodic(Duration(seconds: safeSec), (_) {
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
    await _syncNow(force: true);
  }

  Future<void> _openUsageSettings() async {
    try {
      await _nativeChannel.invokeMethod('openUsageSettings');
      if (!mounted) return;
      setState(() {
        _usageNote = 'Opened Screen Usage settings.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _usageNote = 'Native usage settings handler pending.';
      });
    }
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
      _syncNow(force: true);
    } else if (state == AppLifecycleState.resumed) {
      _lockStatus = 'Unlocked';
      _syncNow(force: true);
    }
  }

  void _listenDeviceCommandsAndConfig() {
    _deviceSub?.cancel();
    if (widget.initError != null) return;
    final db = FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL: kDatabaseUrl,
    );
    final devRef = db.ref('devices/' + _deviceId);

    _deviceSub = devRef.onValue.listen((ev) async {
      final raw = ev.snapshot.value;
      if (raw is! Map) return;

      final rawInterval = raw['sync_interval_sec'];
      final parsedInterval = rawInterval is int
          ? rawInterval
          : int.tryParse(rawInterval.toString());
      if (parsedInterval != null &&
          parsedInterval >= 30 &&
          parsedInterval <= 3600 &&
          parsedInterval != _syncIntervalSec) {
        _syncIntervalSec = parsedInterval;
        _restartTimer();
        if (mounted) {
          setState(() {});
        }
      }

      final cmd = raw['remote_command']?.toString();
      final reqAt = raw['sync_requested_at']?.toString();

      if (cmd == 'sync_now' &&
          reqAt != null &&
          reqAt.isNotEmpty &&
          reqAt != _lastHandledSyncReq) {
        _lastHandledSyncReq = reqAt;
        await _syncNow(force: true);
        try {
          await devRef.update({
            'remote_command': 'idle',
            'last_sync_ack_at': DateTime.now().toIso8601String(),
          });
        } catch (_) {}
        return;
      }

      if (cmd == 'lock') {
        final nowIso = DateTime.now().toIso8601String();
        _lockStatus = 'Locked (Remote)';
        _firstLockAt ??= nowIso;
        _lastLockAt = nowIso;
        await devRef.update({
          'lock_status': _lockStatus,
          'first_lock_at': _firstLockAt ?? 'Pending',
          'last_lock_at': _lastLockAt ?? 'Pending',
          'remote_command': 'idle',
          'remote_command_ack': 'lock_recorded',
        });
        if (mounted) {
          setState(() {});
        }
      } else if (cmd == 'unlock') {
        _lockStatus = 'Unlocked';
        await devRef.update({
          'lock_status': _lockStatus,
          'remote_command': 'idle',
          'remote_command_ack': 'unlock_recorded',
        });
        if (mounted) {
          setState(() {});
        }
      }
    });
  }

  Future?> _readNativeData() async {
    try {
      final res = await _nativeChannel.invokeMethod('getMonitorData');
      if (res is Map) {
        final calls =
            res['call_logs'] is List ? (res['call_logs'] as List).length : 0;
        final contacts =
            res['contacts'] is List ? (res['contacts'] as List).length : 0;
        _summaryStatus =
            'Calls (7d): ' + calls.toString() + ' | Contacts: ' + contacts.toString();
        final firstUnlock = res['first_unlock_at'];
        if (firstUnlock is String && firstUnlock.isNotEmpty) {
          _firstLockAt = firstUnlock;
        }
        final lastLock = res['last_lock_at'];
        if (lastLock is String && lastLock.isNotEmpty) {
          _lastLockAt = lastLock;
        }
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

  Future<void> _flushOfflineQueue(DatabaseReference devRef) async {
    final pending = _pendingDeviceUpdates;
    if (pending != null) {
      await devRef.update(Map<String, Object?>.from(pending));
      _pendingDeviceUpdates = null;
    }
    if (_pendingRoutePoints.isNotEmpty) {
      final historyRef = devRef.child('route_history');
      final batch = List<dynamic>.from(_pendingRoutePoints);
      _pendingRoutePoints.clear();
      for (final pt in batch) {
        if (pt is Map) {
          await historyRef.push().set(Map<String, Object?>.from(pt));
        }
      }
    }
  }

  Future<void> _syncNow({bool force = false}) async {
    if (!mounted) return;
    if (_isSyncing && !force) return;
    _isSyncing = true;
    setState(() {
      _status = 'Auto-Syncing...';
    });

    Map<String, Object?>? updates;
    Map<String, Object?>? routePoint;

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
        _coords = pos.latitude.toStringAsFixed(6) +
            ', ' +
            pos.longitude.toStringAsFixed(6);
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
      final devRef = db.ref('devices/' + _deviceId);

      updates = <String, Object?>{
        'name': _deviceId,
        'battery': _batteryLevel,
        'coords': _coords,
        'lat': pos?.latitude ?? 0.0,
        'lng': pos?.longitude ?? 0.0,
        'lock_status': _lockStatus,
        'first_lock_at': _firstLockAt ?? 'Pending',
        'last_lock_at': _lastLockAt ?? 'Pending',
        'stationary_since': (_lastMovedAt ?? now).toIso8601String(),
        'sync_interval_sec': _syncIntervalSec,
        'updated_at': nowIso,
      };

      if (nativeData != null) {
        if (nativeData['call_logs'] != null) {
          updates['call_logs'] = nativeData['call_logs'];
        }
        if (nativeData['contacts'] != null) {
          updates['contacts'] = nativeData['contacts'];
        }
        if (nativeData['screen_usage'] != null) {
          updates['screen_usage'] = nativeData['screen_usage'];
        }
      }

      if (pos != null) {
        routePoint = <String, Object?>{
          'lat': pos.latitude,
          'lng': pos.longitude,
          'time': nowIso,
          'stop_seconds': stopSeconds,
          'stopped_5m': stopped5m,
        };
      }

      await _flushOfflineQueue(devRef);
      await devRef.update(updates);
      if (routePoint != null) {
        await devRef.child('route_history').push().set(routePoint);
      }

      if (!mounted) return;
      final minStr = now.minute.toString().padLeft(2, '0');
      setState(() {
        _status = 'Auto-Synced every ' +
            _syncIntervalSec.toString() +
            's (' +
            now.hour.toString() +
            ':' +
            minStr +
            ')';
      });
    } catch (e) {
      if (updates != null) {
        _pendingDeviceUpdates = updates;
      }
      if (routePoint != null && _pendingRoutePoints.length < 500) {
        _pendingRoutePoints.add(routePoint);
      }
      if (!mounted) return;
      setState(() {
        _status = 'Queued offline (' +
            _pendingRoutePoints.length.toString() +
            '): ' +
            e.toString();
      });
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
      _lastHandledSyncReq = null;
    });
    _listenDeviceCommandsAndConfig();
    _syncNow(force: true);
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _deviceSub?.cancel();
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
            Text('Active ID: ' + _deviceId),
            const SizedBox(height: 6),
            Text('Status: ' + _status),
            const SizedBox(height: 6),
            Text('Sync Interval: ' + _syncIntervalSec.toString() + 's'),
            const SizedBox(height: 6),
            Text(
              'Battery: ' +
                  (_batteryLevel >= 0 ? _batteryLevel.toString() + '%' : '-'),
            ),
            const SizedBox(height: 6),
            Text('Location: ' + _coords),
            const SizedBox(height: 6),
            Text('Lock Status: ' + _lockStatus),
            const SizedBox(height: 6),
            Text('Data: ' + _summaryStatus),
            const SizedBox(height: 16),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                FilledButton(
                  onPressed: () => _syncNow(force: true),
                  child: const Text('Sync Now'),
                ),
                OutlinedButton(
                  onPressed: _openUsageSettings,
                  child: const Text('Screen Usage Access'),
                ),
              ],
            ),
            if (_usageNote.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(_usageNote),
            ],
          ],
        ),
      ),
    );
  }
}
