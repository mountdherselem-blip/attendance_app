import 'dart:math';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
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
  String msg = 'اضغط عند وصولك إلى السيطرة أو مكان العمل';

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
    final ref = db.doc('attendance/${uid}_${d.year}-${d.month}-${d.day}');
    final old = (await ref.get(server)).data();
    final point = {
      'at': FieldValue.serverTimestamp(),
      'lat': pos.latitude,
      'lng': pos.longitude,
      'accuracy': pos.accuracy,
      'zoneId': zoneId,
      'deviceId': id,
    };

    if (stage == 'preliminary') {
      if (old != null) throw 'سبق تسجيل بصمة اليوم';
      await ref.set({'preliminary': point});
      return 'تم تسجيل البصمة الأولية. أكدها خلال 30 دقيقة';
    }
    if (old?['final'] != null) throw 'سبق تسجيل البصمة النهائية';
    Future<void> write(String status) =>
        ref.set({'final': point, 'status': status}, SetOptions(merge: true));
    if (old == null) {
      await write('normal');
      return 'تم تسجيل حضورك';
    }
    // الخادم يقرر: يقبل "confirmed" ضمن المهلة فقط
    try {
      await write('confirmed');
      return 'تم تأكيد حضورك بوقت البصمة الأولية';
    } on FirebaseException catch (e) {
      if (e.code != 'permission-denied') rethrow;
      await write('review');
      return 'انتهت المهلة، أُحيلت البصمة للمراجعة';
    }
  }

  Future<void> punch(String stage) async {
    setState(() { busy = true; msg = 'جارٍ التحقق...'; });
    try {
      final ok = await LocalAuthentication().authenticate(
          localizedReason: 'أكد هويتك لتسجيل البصمة',
          options: const AuthenticationOptions(biometricOnly: true));
      if (!ok) throw 'لم يتم التحقق من الهوية';
      final pos = await location();
      if (pos.isMocked) throw 'تم كشف موقع وهمي';
      if (pos.accuracy > 100) throw 'دقة الموقع ضعيفة، حاول في مكان مفتوح';
      msg = await save(stage, pos);
    } on FirebaseException catch (e) {
      msg = e.code == 'permission-denied'
          ? 'رفض الخادم البصمة، تأكد من وقت الهاتف'
          : 'تعذر الاتصال بالخادم';
    } catch (e) {
      msg = e is String ? e : 'حدث خطأ، حاول مرة أخرى';
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('بصمة فورية'), actions: [
          IconButton(
              tooltip: 'خروج',
              onPressed: () => FirebaseAuth.instance.signOut(),
              icon: const Icon(Icons.logout)),
        ]),
        body: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.fingerprint, size: 96),
                const SizedBox(height: 16),
                Text(msg, textAlign: TextAlign.center),
                const SizedBox(height: 32),
                OutlinedButton(
                    onPressed: busy ? null : () => punch('preliminary'),
                    child: const Text('بصمة أولية (عند السيطرة)')),
                const SizedBox(height: 12),
                FilledButton(
                    onPressed: busy ? null : () => punch('final'),
                    child: const Text('بصمة نهائية (في مكان العمل)')),
              ]),
        ),
      );
}
