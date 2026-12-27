import 'dart:async';
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:geolocator/geolocator.dart';
import 'package:battery_plus/battery_plus.dart';

const String dbUrl =
    'https://kitchener-field-tracker-default-rtdb.asia-southeast1.firebasedatabase.app';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp();
  runApp(const TrackerApp());
}

class TrackerApp extends StatefulWidget {
  const TrackerApp({super.key});
  @override
  State<TrackerApp> createState() => _TrackerAppState();
}

class _TrackerAppState extends State<TrackerApp> {
  final TextEditingController _nameCtrl = TextEditingController(text: 'Salesman-1');
  final Battery _battery = Battery();
  Timer? _timer;
  Position? _lastPos;
  DateTime? _stationarySince;
  String _status = 'Ready';
  bool _locked = false;

  @override
  void initState() {
    super.initState();
    _startTracking();
  }

  Future<void> _startTracking() async {
    LocationPermission perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    _listenCommands();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _syncNow());
    await _syncNow();
  }

  void _listenCommands() {
    final id = _deviceId();
    FirebaseDatabase.instanceFor(app: Firebase.app(), databaseURL: dbUrl)
        .ref('commands/$id')
        .onValue
        .listen((event) {
      final val = event.snapshot.value;
      if (val is Map && val['action'] != null) {
        final action = val['action'].toString();
        if (mounted) setState(() => _locked = action == 'lock');
      }
    });
  }

  String _deviceId() {
    final clean = _nameCtrl.text.trim().toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]'), '_');
    return clean.isEmpty ? 'salesman_1' : clean;
  }

  Future<void> _syncNow() async {
    try {
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
      );
      final bat = await _battery.batteryLevel;
      final now = DateTime.now();

      bool stoppedOver5Min = false;
      if (_lastPos != null) {
        final dist = Geolocator.distanceBetween(
          _lastPos!.latitude,
          _lastPos!.longitude,
          pos.latitude,
          pos.longitude,
        );
        if (dist < 15) {
          _stationarySince ??= now;
          stoppedOver5Min = now.difference(_stationarySince!).inMinutes >= 5;
        } else {
          _stationarySince = null;
          _lastPos = pos;
        }
      } else {
        _lastPos = pos;
      }

      final id = _deviceId();
      await FirebaseDatabase.instanceFor(app: Firebase.app(), databaseURL: dbUrl)
          .ref('devices/$id')
          .set({
        'name': _nameCtrl.text.trim(),
        'lat': pos.latitude,
        'lng': pos.longitude,
        'battery': bat,
        'locked': _locked,
        'stoppedOver5Min': stoppedOver5Min,
        'updatedAt': ServerValue.timestamp,
      });

      if (mounted) {
        setState(() => _status = 'Synced ${now.hour}:${now.minute.toString().padLeft(2, '0')} | Bat: $bat%');
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Error: $e');
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('Kitchener Field Tracker')),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextField(
                controller: _nameCtrl,
                decoration: const InputDecoration(labelText: 'Salesman Name / ID'),
              ),
              const SizedBox(height: 16),
              Text('Status: $_status'),
              const SizedBox(height: 8),
              Text('Dashboard Lock Flag: ${_locked ? "LOCKED" : "UNLOCKED"}'),
              const SizedBox(height: 20),
              ElevatedButton(onPressed: _syncNow, child: const Text('Sync Now')),
            ],
          ),
        ),
      ),
    );
  }
}
