import 'dart:async';
import 'dart:math';

import 'package:battery_plus/battery_plus.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';

const String kDatabaseUrl =
    'https://kitchener-field-tracker-default-rtdb.asia-southeast1.firebasedatabase.app';
const String kProjectId = 'kitchener-field-tracker';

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
  Timer? _syncTimer;
  StreamSubscription<DatabaseEvent>? _cmdSub;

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.initError != null) {
      _status = 'Firebase init error: ${widget.initError}';
    }
    _listenRemoteCommands();
    _syncNow();
    _syncTimer = Timer.periodic(const Duration(seconds: 60), (_) => _syncNow());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final nowIso = DateTime.now().toIso8601String();
    final dayKey = DateTime.now().toIso8601String().substring(0, 10);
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
    if (widget.initError != null) return;
    final db = FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL: kDatabaseUrl,
    );
    _cmdSub = db.ref('devices/$_deviceId/remote_command').onValue.listen((ev) async {
      final cmd = ev.snapshot.value?.toString();
      if (cmd == 'lock') {
        final nowIso = DateTime.now().toIso8601String();
        _lockStatus = 'Locked (Remote)';
        _firstLockAt ??= nowIso;
        _lastLockAt = nowIso;
        await db.ref('devices/$_deviceId').update({
          'lock_status': _lockStatus,
          'first_lock_at': _firstLockAt,
          'last_lock_at': _lastLockAt,
          'remote_command_ack': 'lock_recorded',
        });
        if (mounted) setState(() {});
      } else if (cmd == 'unlock') {
        _lockStatus = 'Unlocked';
        await db.ref('devices/$_deviceId').update({
          'lock_status': _lockStatus,
          'remote_command_ack': 'unlock_recorded',
        });
        if (mounted) setState(() {});
      }
    });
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
    if (!mounted) return;
    setState(() => _status = 'Syncing...');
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

      final db = FirebaseDatabase.instanceFor(
        app: Firebase.app(),
        databaseURL: kDatabaseUrl,
      );

      await db.ref('devices/$_deviceId').update({
        'name': _deviceId,
        'battery': _batteryLevel,
        'coords': _coords,
        'lat': pos?.latitude,
        'lng': pos?.longitude,
        'lock_status': _lockStatus,
        'first_lock_at': _firstLockAt ?? 'Pending',
        'last_lock_at': _lastLockAt ?? 'Pending',
        'stationary_since': (_lastMovedAt ?? now).toIso8601String(),
        'updated_at': nowIso,
      });

      if (pos != null) {
        await db.ref('devices/$_deviceId/route_history').push().set({
          'lat': pos.latitude,
          'lng': pos.longitude,
          'time': nowIso,
          'stop_seconds': stopSeconds,
          'stopped_5m': stopped5m,
        });
      }

      if (mounted) setState(() => _status = 'Auto-Synced (${now.hour}:${now.minute.toString().padLeft(2, '0')})');
    } catch (e) {
      if (mounted) setState(() => _status = 'Sync error: $e');
    }
  }

  @override
  void dispose() {
    _syncTimer?.cancel();
    _cmdSub?.cancel();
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
            Text('Status: $_status'),
            const SizedBox(height: 8),
            Text('Battery: ${_batteryLevel >= 0 ? '$_batteryLevel%' : '-'}'),
            const SizedBox(height: 8),
            Text('Location: $_coords'),
            const SizedBox(height: 8),
            Text('Lock Status: $_lockStatus'),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _syncNow,
              child: const Text('Sync Now'),
            ),
          ],
        ),
      ),
    );
  }
}
