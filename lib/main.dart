import 'dart:async';
import 'dart:math';
import 'package:android_intent_plus/android_intent.dart';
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

// الوضع الفاتح أو الداكن، ويبقى محفوظاً بالهاتف
final themeMode = ValueNotifier(ThemeMode.light);

class ThemeButton extends StatelessWidget {
  const ThemeButton({super.key});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return IconButton(
      tooltip: dark ? 'الوضع الفاتح' : 'الوضع الداكن',
      onPressed: () {
        themeMode.value = dark ? ThemeMode.light : ThemeMode.dark;
        const FlutterSecureStorage()
            .write(key: 'theme', value: dark ? 'light' : 'dark');
      },
      icon: AnimatedSwitcher(
        duration: const Duration(milliseconds: 400),
        transitionBuilder: (child, a) => RotationTransition(
            turns: a, child: ScaleTransition(scale: a, child: child)),
        child: Icon(dark ? Icons.light_mode : Icons.dark_mode,
            key: ValueKey(dark), color: dark ? Colors.amber : Colors.indigo),
      ),
    );
  }
}

String arabicDate(DateTime d) {
  const days = ['الاثنين', 'الثلاثاء', 'الأربعاء', 'الخميس', 'الجمعة', 'السبت', 'الأحد'];
  const months = ['كانون الثاني', 'شباط', 'آذار', 'نيسان', 'أيار', 'حزيران',
    'تموز', 'آب', 'أيلول', 'تشرين الأول', 'تشرين الثاني', 'كانون الأول'];
  return '${days[d.weekday - 1]}، ${d.day} ${months[d.month - 1]} ${d.year}';
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  if (await const FlutterSecureStorage().read(key: 'theme') == 'dark') {
    themeMode.value = ThemeMode.dark;
  }
  runApp(ValueListenableBuilder<ThemeMode>(
    valueListenable: themeMode,
    builder: (_, mode, __) => MaterialApp(
      title: 'بصمة فورية',
      theme: ThemeData(colorSchemeSeed: const Color(0xFF0F5C63)),
      darkTheme: ThemeData(
          colorSchemeSeed: const Color(0xFF0F5C63), brightness: Brightness.dark),
      themeMode: mode,
      builder: (_, child) =>
          Directionality(textDirection: TextDirection.rtl, child: child!),
      home: StreamBuilder<User?>(
        stream: FirebaseAuth.instance.authStateChanges(),
        builder: (_, s) => s.data == null ? const LoginPage() : const PunchPage(),
      ),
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
        appBar: AppBar(
            title: const Text('تسجيل الدخول'),
            actions: const [ThemeButton()]),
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
  bool hasFinal = false;
  Timer? timer;
  int day = DateTime.now().day;

  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      // عند بداية يوم جديد تتحدث حالة البصمة
      if (DateTime.now().day != day) {
        day = DateTime.now().day;
        hasPreliminary = false;
        hasFinal = false;
        refresh();
      }
      setState(() {});
    });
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
      hasFinal = today.data()?['final'] != null;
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

  // منبه يومي بساعة الهاتف قبل وقت البصمة بربع ساعة
  Future<void> remind() async {
    final z = nearest('checkpoint');
    final t = DateTime(2000, 1, 2, (z?['startHour'] ?? 15).toInt(),
            (z?['startMinute'] ?? 0).toInt())
        .subtract(const Duration(minutes: 15));
    try {
      await AndroidIntent(
        action: 'android.intent.action.SET_ALARM',
        arguments: <String, dynamic>{
          'android.intent.extra.alarm.HOUR': t.hour,
          'android.intent.extra.alarm.MINUTES': t.minute,
          'android.intent.extra.alarm.MESSAGE': 'قرب وقت البصمة',
        },
      ).launch();
    } catch (_) {
      setState(() => msg = 'تعذر فتح تطبيق الساعة');
    }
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
      return 'تم تسجيل حضورك';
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
          biometricOnly: true);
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
    final result = msg;
    await refresh();
    if (mounted) setState(() => msg = result);
  }

  @override
  Widget build(BuildContext context) {
    // نهائية إذا سجّل الأولية، أو وصل مكان العمل مباشرة
    final isFinal = hasFinal || hasPreliminary || inside(nearest('work'));
    final stage = isFinal ? 'final' : 'preliminary';
    final zone = nearest(isFinal ? 'work' : 'checkpoint');
    final title = isFinal ? 'مكان العمل' : 'السيطرة';
    final ok = inside(zone);
    final wait = untilStart(zone);
    final waiting = !isFinal && wait > Duration.zero;
    final enabled = !busy && ok && !waiting && !hasFinal;
    String two(int n) => n.toString().padLeft(2, '0');
    final me = here == null ? null : LatLng(here!.latitude, here!.longitude);
    final center = zone == null
        ? null
        : LatLng(zone['lat'].toDouble(), zone['lng'].toDouble());

    return Scaffold(
      appBar: AppBar(title: const Text('بصمة فورية'), actions: [
        const ThemeButton(),
        IconButton(
            tooltip: 'تذكير',
            onPressed: remind,
            icon: const Icon(Icons.alarm_add)),
        IconButton(
            tooltip: 'تحديث',
            onPressed: busy ? null : refresh,
            icon: const Icon(Icons.refresh)),
        IconButton(
            tooltip: 'خروج',
            onPressed: () => FirebaseAuth.instance.signOut(),
            icon: const Icon(Icons.logout)),
      ]),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(children: [
            Chip(
                avatar: const Icon(Icons.calendar_today, size: 18),
                label: Text(arabicDate(DateTime.now()))),
            if (name.isNotEmpty) Text(name, style: const TextStyle(fontSize: 18)),
            Text(
                hasFinal
                    ? 'اكتملت بصمة اليوم'
                    : 'اضغط على أيقونة البصمة عند وصولك إلى $title',
                textAlign: TextAlign.center),
            if (msg.isNotEmpty) Text(msg, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Expanded(
              child: me == null || center == null
                  ? const Center(child: Text('بانتظار الموقع والمناطق'))
                  : FlutterMap(
                      key: ValueKey('$center $me'),
                      options: MapOptions(
                          initialCameraFit: CameraFit.coordinates(
                              coordinates: [me, center],
                              padding: const EdgeInsets.all(48),
                              maxZoom: 16)),
                      children: [
                        TileLayer(
                            tileBuilder: Theme.of(context).brightness == Brightness.dark
                                ? darkModeTileBuilder
                                : null,
                            urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                            userAgentPackageName: 'com.example.attendance_app'),
                        CircleLayer(circles: [
                          CircleMarker(
                              point: center,
                              radius: zone!['radius'].toDouble(),
                              useRadiusInMeter: true,
                              color: Colors.blue.withAlpha(50),
                              borderColor: Colors.blue,
                              borderStrokeWidth: 2),
                        ]),
                        MarkerLayer(markers: [
                          Marker(
                              point: me,
                              width: 40,
                              height: 40,
                              child: const Icon(Icons.person_pin_circle,
                                  color: Colors.red, size: 40)),
                        ]),
                        const SimpleAttributionWidget(
                            source: Text('OpenStreetMap contributors')),
                      ],
                    ),
            ),
            Card(
              child: ListTile(
                leading: Icon(ok ? Icons.check_circle : Icons.cancel,
                    color: ok ? Colors.green : Colors.red),
                title: Text(title),
                subtitle: Text(here == null || zone == null
                    ? 'غير معروف'
                    : ok
                        ? 'داخل النطاق'
                        : 'خارج النطاق، تبقى ${(distance(zone) - zone['radius']).ceil()} متر'),
              ),
            ),
            if (waiting) ...[
              const Text('تبدأ البصمة بعد'),
              Text(
                  '${two(wait.inHours)}:${two(wait.inMinutes % 60)}:${two(wait.inSeconds % 60)}',
                  textDirection: TextDirection.ltr,
                  style: const TextStyle(
                      fontSize: 36, fontWeight: FontWeight.bold, color: Colors.red)),
            ],
            IconButton(
                iconSize: 88,
                onPressed: enabled ? () => punch(stage) : null,
                icon: const Icon(Icons.fingerprint)),
          ]),
        ),
      ),
    );
  }
}
