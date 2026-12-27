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

class _TrackerHomePageState extends State<TrackerHomePage> {
  final Battery _battery = Battery();
  String _status = 'Ready';
  String _deviceId = 'sales_phone_1';
  int _batteryLevel = -1;
  String _coords = '-';
  DateTime? _lastStationaryAt;

  @override
  void initState() {
    super.initState();
    if (widget.initError != null) {
      _status = 'Firebase init error: ${widget.initError}';
    }
    _syncNow();
  }

  Future<void> _syncNow() async {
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

      final db = FirebaseDatabase.instanceFor(
        app: Firebase.app(),
        databaseURL: kDatabaseUrl,
      );
      _lastStationaryAt ??= DateTime.now();
      await db.ref('devices/$_deviceId').set({
        'battery': _batteryLevel,
        'coords': _coords,
        'stationary_since': _lastStationaryAt!.toIso8601String(),
        'updated_at': DateTime.now().toIso8601String(),
      });

      setState(() => _status = 'Synced');
    } catch (e) {
      setState(() => _status = 'Sync error: $e');
    }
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
