import 'dart:async';
import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:latlong2/latlong.dart' hide Path;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:geolocator/geolocator.dart';
import 'package:local_auth/local_auth.dart';
import 'package:uuid/uuid.dart';
import 'firebase_options.dart'; // يولّده الأمر: flutterfire configure

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  runApp(MaterialApp(
    title: 'بصمة فورية',
    theme: ThemeData(colorSchemeSeed: const Color(0xFF0F5C63)),
    builder: (_, child) =>
        Directionality(textDirection: TextDirection.rtl, child: child!),
    home: StreamBuilder<User?>(
      stream: FirebaseAuth.instance.authStateChanges(),
      builder: (_, s) => s.data == null ? const LoginPage() : const PunchPage(),
    ),
  ));
}

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginState();
}

class _LoginState extends State<LoginPage> {
  final email = TextEditingController(), pass = TextEditingController();
  String msg = '';

  Future<void> login() async {
    try {
      await FirebaseAuth.instance.signInWithEmailAndPassword(
          email: email.text.trim(), password: pass.text);
    } on FirebaseAuthException {
      if (mounted) setState(() => msg = 'تعذر الدخول، تحقق من البريد وكلمة المرور');
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('تسجيل الدخول')),
        body: ListView(padding: const EdgeInsets.all(24), children: [
          TextField(controller: email, keyboardType: TextInputType.emailAddress,
              decoration: const InputDecoration(labelText: 'البريد')),
          TextField(controller: pass, obscureText: true,
              decoration: const InputDecoration(labelText: 'كلمة المرور')),
          const SizedBox(height: 24),
          FilledButton(onPressed: login, child: const Text('دخول')),
          Text(msg, textAlign: TextAlign.center),
        ]),
      );
}

class PunchPage extends StatefulWidget {
  const PunchPage({super.key});
  @override
  State<PunchPage> createState() => _PunchState();
}

class _PunchState extends State<PunchPage> {
  bool busy = false;
  String msg = '';
  String name = '';
  Position? here;
  List<QueryDocumentSnapshot<Map<String, dynamic>>> zones = [];
  bool hasPreliminary = false;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
    refresh();
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> refresh() async {
    setState(() => msg = 'جارٍ تحديد الموقع...');
    try {
      final db = FirebaseFirestore.instance;
      final uid = FirebaseAuth.instance.currentUser!.uid;
      zones = (await db.collection('zones').get()).docs;
      final d = DateTime.now().toUtc().add(const Duration(hours: 3));
      final today = await db.doc('attendance/${uid}_${d.year}-${d.month}-${d.day}').get();
      hasPreliminary = today.data()?['preliminary'] != null;
      try {
        name = (await db.doc('profiles/$uid').get()).data()?['name'] ?? '';
      } on FirebaseException {
        name = '';
      }
      here = await location();
      msg = '';
    } catch (e) {
      msg = e is String ? e : 'تعذر التحديث، حاول مرة أخرى';
    }
    if (mounted) setState(() {});
  }

  double distance(Map<String, dynamic> z) {
    final dy = (here!.latitude - z['lat']) * 111320;
    final dx = (here!.longitude - z['lng']) * 111320 * 0.85;
    return sqrt(dx * dx + dy * dy);
  }

  // أقرب منطقة من نوع معين
  Map<String, dynamic>? nearest(String type) {
    final list = zones.map((z) => z.data()).where((z) => z['type'] == type).toList();
    if (list.isEmpty) return null;
    if (here != null) {
      list.sort((a, b) => (distance(a) - a['radius']).compareTo(distance(b) - b['radius']));
    }
    return list.first;
  }

  bool inside(Map<String, dynamic>? z) =>
      z != null && here != null && distance(z) <= z['radius'];

  // وقت بدء البصمة: الحقلان startHour و startMinute في المنطقة، وإلا 15:00
  Duration untilStart(Map<String, dynamic>? z) {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day,
        (z?['startHour'] ?? 15).toInt(), (z?['startMinute'] ?? 0).toInt());
    return start.difference(now);
  }

  Future<String> deviceId() async {
    const store = FlutterSecureStorage();
    var id = await store.read(key: 'deviceId');
    if (id == null) {
      id = const Uuid().v4();
      await store.write(key: 'deviceId', value: id);
    }
    return id;
  }

  Future<Position> location() async {
    if (!await Geolocator.isLocationServiceEnabled()) throw 'فعّل خدمة الموقع';
    var p = await Geolocator.checkPermission();
    if (p == LocationPermission.denied) p = await Geolocator.requestPermission();
    if (p == LocationPermission.denied || p == LocationPermission.deniedForever) {
      throw 'اسمح للتطبيق باستخدام الموقع من إعدادات الهاتف';
    }
    return Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 30)));
  }

  Future<String> save(String stage, Position pos) async {
    final db = FirebaseFirestore.instance;
    final uid = FirebaseAuth.instance.currentUser!.uid;
    const server = GetOptions(source: Source.server);

    final id = await deviceId();
    final user = await db.doc('users/$uid').get(server);
    if (!user.exists) {
      await db.doc('users/$uid').set({'deviceId': id});
    } else if (user.data()!['deviceId'] != id) {
      throw 'هذا ليس هاتفك المسجل';
    }

    final type = stage == 'preliminary' ? 'checkpoint' : 'work';
    final zones = await db.collection('zones').where('type', isEqualTo: type).get(server);
    String? zoneId;
    for (final z in zones.docs) {
      final dy = (pos.latitude - z['lat']) * 111320;
      final dx = (pos.longitude - z['lng']) * 111320 * 0.85;
      if (sqrt(dx * dx + dy * dy) <= z['radius']) zoneId = z.id;
    }
    if (zoneId == null) throw 'أنت خارج النطاق المسموح';

    final d = DateTime.now().toUtc().add(const Duration(hours: 3));
