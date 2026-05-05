// lib/main.dart
import 'dart:convert';
import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:confetti/confetti.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:crypto/crypto.dart';
import 'package:url_launcher/url_launcher.dart';
import 'analytics_report.dart';

// ─────────────────────────────────────────────────────────────────────────────
// Developer / monetization config — edit these for your account.
// ─────────────────────────────────────────────────────────────────────────────
const String kDeveloperName = 'Manoj Pali';
const String kDeveloperPhone = '+918770276989';
const String kDeveloperUpiId = 'manojpali@ybl'; // ← Replace with your real PhonePe UPI ID
const double kSubscriptionAmount = 99.0;        // ₹ — change as needed
const int kTrialDays = 30;
// Private salt used to derive license keys. Injected at build time via:
//   flutter run --dart-define-from-file=secrets.json
//   flutter build apk --release --dart-define-from-file=secrets.json
// The default value is intentionally insecure — release builds MUST override it
// or any APK will leak the secret. Keep your real secret stable across releases;
// changing it invalidates every license you've already issued.
const String _kLicenseSecret = String.fromEnvironment(
  'LICENSE_SECRET',
  defaultValue: 'DEV-INSECURE-SECRET-DO-NOT-SHIP',
);

// Build identity — shown in About so the user can prove this APK was compiled
// from their source tree. Update kBuildDate every time you ship a new release;
// the fingerprint is derived from build date + license secret, so it cannot be
// forged without knowing the secret.
const String kBuildDate = '2026-05-05'; // ← update on each release
String get kBuildFingerprint {
  final hex = sha256
      .convert(utf8.encode('$kBuildDate|$_kLicenseSecret'))
      .toString()
      .toUpperCase();
  return '${hex.substring(0, 4)}-${hex.substring(4, 8)}-${hex.substring(8, 12)}';
}

// ─────────────────────────────────────────────────────────────────────────────
// LicenseManager — tracks install date, generates a per-device ID, validates
// license keys handed out by the developer.
//
// License formula: take SHA-256 of (deviceId + secret), take first 12 hex
// chars, format as XXXX-XXXX-XXXX. The same deviceId always yields the same
// license, so the developer can reproduce it offline.
// ─────────────────────────────────────────────────────────────────────────────
class LicenseManager {
  static const String _boxName = 'license';

  static Future<void> init() async {
    final box = await Hive.openBox(_boxName);
    if (!box.containsKey('installDate')) {
      await box.put('installDate', DateTime.now().toIso8601String());
    }
    if (!box.containsKey('deviceId')) {
      await box.put('deviceId', _newDeviceId());
    }
  }

  static Box get _box => Hive.box(_boxName);

  static String _newDeviceId() {
    final ts = DateTime.now().millisecondsSinceEpoch;
    final r = Random.secure().nextInt(0xFFFFFFFF);
    final raw = '${ts.toRadixString(36)}${r.toRadixString(36)}'.toUpperCase();
    final padded = raw.padLeft(12, '0');
    return 'DEV-${padded.substring(0, 4)}-${padded.substring(4, 8)}-${padded.substring(8, 12)}';
  }

  static String get deviceId => _box.get('deviceId') as String;
  static DateTime get installDate => DateTime.parse(_box.get('installDate') as String);
  static String? get savedLicense => _box.get('license') as String?;

  static int get daysUsed => DateTime.now().difference(installDate).inDays;
  static int get daysRemaining => max(0, kTrialDays - daysUsed);
  static bool get isTrialActive => daysUsed < kTrialDays;

  static String expectedLicense(String dev) {
    final bytes = utf8.encode('$dev|$_kLicenseSecret');
    final hex = sha256.convert(bytes).toString().toUpperCase();
    return '${hex.substring(0, 4)}-${hex.substring(4, 8)}-${hex.substring(8, 12)}';
  }

  static String _normalize(String input) =>
      input.trim().toUpperCase().replaceAll(RegExp(r'\s+'), '');

  static bool validate(String input) =>
      _normalize(input) == expectedLicense(deviceId);

  static Future<void> activate(String input) async {
    await _box.put('license', _normalize(input));
  }

  static bool get isLicensed {
    final saved = savedLicense;
    return saved != null && saved == expectedLicense(deviceId);
  }

  static bool get hasAccess => isLicensed || isTrialActive;
}

// Duolingo-style feedback phrases — picked randomly on each answer.
const List<String> kCorrectPhrases = [
  'शाबाश!',
  'बहुत बढ़िया!',
  'बिल्कुल सही!',
  'वाह!',
  'शानदार!',
  'एकदम सही!',
  'क्या बात है!',
  'बहुत खूब!',
];

const List<String> kWrongPhrases = [
  'कोई बात नहीं!',
  'फिर से कोशिश करो!',
  'अगली बार सही करोगे!',
  'थोड़ा ध्यान से!',
];

// Curriculum levels — derived from how many letters are mastered (mastery
// score >= 3). Bases (length 1 letters) are sorted first by `_nextQuestion`,
// so levels 1–4 are base-consonant levels; matra-combined letters (length 2+)
// start unlocking from level 5 onward.
const List<String> kLevelNames = [
  'Beginner',          // 1
  'Apprentice',        // 2
  'Learner',           // 3
  'Almost There',      // 4
  'Base Master',       // 5
  'Matra Explorer',    // 6
  'Skilled',           // 7
  'Advanced',          // 8
  'Expert',            // 9
  'Barahkhadi Master', // 10
];

int kLevelFor(int mastered) {
  if (mastered < 5) return 1;
  if (mastered < 10) return 2;
  if (mastered < 20) return 3;
  if (mastered < 36) return 4;
  if (mastered < 72) return 5;
  if (mastered < 144) return 6;
  if (mastered < 250) return 7;
  if (mastered < 350) return 8;
  if (mastered < 432) return 9;
  return 10;
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Hive init
  await Hive.initFlutter();

  // Open boxes
  await Hive.openBox('letterStats');
  await Hive.openBox('gamification');
  await LicenseManager.init();

  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Indian Scripts Barahkhadi Trainer',
      theme: ThemeData(primarySwatch: Colors.teal),
      home: const SplashScreen(),
      debugShowCheckedModeBanner: false,
    );
  }
}

// AppGate decides whether to show the main app or the paywall, based on
// LicenseManager state. Re-evaluated whenever activation succeeds.
class AppGate extends StatefulWidget {
  const AppGate({super.key});
  @override
  State<AppGate> createState() => _AppGateState();
}

class _AppGateState extends State<AppGate> {
  @override
  Widget build(BuildContext context) {
    if (LicenseManager.hasAccess) {
      return const LanguageHomePage();
    }
    return LicenseScreen(onActivated: () => setState(() {}));
  }
}

class LanguageHomePage extends StatefulWidget {
  const LanguageHomePage({super.key});
  @override
  State<LanguageHomePage> createState() => _LanguageHomePageState();
}

class _LanguageHomePageState extends State<LanguageHomePage> {
  String selectedLanguage = 'Telugu (తెలుగు)';

  // Telugu consonants used as the canonical base for every language mapping.
  static const List<String> _teluguBase = [
    'క','ఖ','గ','ఘ','ఙ','చ','ఛ','జ','ఝ','ఞ','ట','ఠ','డ','ఢ','ణ',
    'త','థ','ద','ధ','న','ప','ఫ','బ','భ','మ','య','ర','ల','వ','శ',
    'ష','స','హ','ళ','క్ష','జ్ఞ'
  ];

  // Telugu vowel sign -> per-language matra (empty string = inherent 'a').
  final Map<String, Map<String, String>> languageVowelSigns = {
    'Telugu (తెలుగు)':   {'': '', 'ా': 'ా', 'ి': 'ి', 'ీ': 'ీ', 'ు': 'ు', 'ూ': 'ూ', 'ె': 'ె', 'ే': 'ే', 'ై': 'ై', 'ొ': 'ొ', 'ో': 'ో', 'ౌ': 'ౌ'},
    'Hindi (हिन्दी)':     {'': '', 'ా': 'ा', 'ి': 'ि', 'ీ': 'ी', 'ు': 'ु', 'ూ': 'ू', 'ె': 'े', 'ే': 'े', 'ై': 'ै', 'ొ': 'ो', 'ో': 'ो', 'ౌ': 'ौ'},
    'Bengali (বাংলা)':    {'': '', 'ా': 'া', 'ి': 'ি', 'ీ': 'ী', 'ు': 'ু', 'ూ': 'ূ', 'ె': 'ে', 'ే': 'ে', 'ై': 'ৈ', 'ొ': 'ো', 'ో': 'ো', 'ౌ': 'ৌ'},
    'Assamese (অসমীয়া)': {'': '', 'ా': 'া', 'ి': 'ি', 'ీ': 'ী', 'ు': 'ু', 'ూ': 'ূ', 'ె': 'ে', 'ే': 'ে', 'ై': 'ৈ', 'ొ': 'ো', 'ో': 'ো', 'ౌ': 'ৌ'},
    'Manipuri (মৈতৈ)':    {'': '', 'ా': 'া', 'ి': 'ি', 'ీ': 'ী', 'ు': 'ু', 'ూ': 'ূ', 'ె': 'ে', 'ే': 'ে', 'ై': 'ৈ', 'ొ': 'ো', 'ో': 'ো', 'ౌ': 'ৌ'},
    'Gujarati (ગુજરાતી)':  {'': '', 'ా': 'ા', 'ి': 'િ', 'ీ': 'ી', 'ు': 'ુ', 'ూ': 'ૂ', 'ె': 'ે', 'ే': 'ે', 'ై': 'ૈ', 'ొ': 'ો', 'ో': 'ો', 'ౌ': 'ૌ'},
    'Punjabi (ਪੰਜਾਬੀ)':    {'': '', 'ా': 'ਾ', 'ి': 'ਿ', 'ీ': 'ੀ', 'ు': 'ੁ', 'ూ': 'ੂ', 'ె': 'ੇ', 'ే': 'ੇ', 'ై': 'ੈ', 'ొ': 'ੋ', 'ో': 'ੋ', 'ౌ': 'ੌ'},
    'Odia (ଓଡ଼ିଆ)':         {'': '', 'ా': 'ା', 'ి': 'ି', 'ీ': 'ୀ', 'ు': 'ୁ', 'ూ': 'ୂ', 'ె': 'େ', 'ే': 'େ', 'ై': 'ୈ', 'ొ': 'ୋ', 'ో': 'ୋ', 'ౌ': 'ୌ'},
    'Tamil (தமிழ்)':       {'': '', 'ా': 'ா', 'ి': 'ி', 'ీ': 'ீ', 'ు': 'ு', 'ూ': 'ூ', 'ె': 'ெ', 'ే': 'ே', 'ై': 'ை', 'ొ': 'ொ', 'ో': 'ோ', 'ౌ': 'ௌ'},
    'Kannada (ಕನ್ನಡ)':    {'': '', 'ా': 'ಾ', 'ి': 'ಿ', 'ీ': 'ೀ', 'ు': 'ು', 'ూ': 'ೂ', 'ె': 'ೆ', 'ే': 'ೇ', 'ై': 'ೈ', 'ొ': 'ೊ', 'ో': 'ೋ', 'ౌ': 'ೌ'},
    'Malayalam (മലയാളം)': {'': '', 'ా': 'ാ', 'ి': 'ി', 'ీ': 'ീ', 'ు': 'ു', 'ూ': 'ൂ', 'ె': 'െ', 'ే': 'േ', 'ై': 'ൈ', 'ొ': 'ൊ', 'ో': 'ോ', 'ౌ': 'ൗ'},
  };

  // Telugu base consonant -> per-language consonant.
  final Map<String, Map<String, String>> teluguToLangMap = {
    'Telugu (తెలుగు)': {
      for (final c in _teluguBase) c: c,
    },
    'Hindi (हिन्दी)': {
      'క': 'क', 'ఖ': 'ख', 'గ': 'ग', 'ఘ': 'घ', 'ఙ': 'ङ', 'చ': 'च', 'ఛ': 'छ',
      'జ': 'ज', 'ఝ': 'झ', 'ఞ': 'ञ', 'ట': 'ट', 'ఠ': 'ठ', 'డ': 'ड', 'ఢ': 'ढ',
      'ణ': 'ण', 'త': 'त', 'థ': 'थ', 'ద': 'द', 'ధ': 'ध', 'న': 'न', 'ప': 'प',
      'ఫ': 'फ', 'బ': 'ब', 'భ': 'भ', 'మ': 'म', 'య': 'य', 'ర': 'र', 'ల': 'ल',
      'వ': 'व', 'శ': 'श', 'ష': 'ष', 'స': 'स', 'హ': 'ह', 'ళ': 'ळ', 'క్ష': 'क्ष', 'జ్ఞ': 'ज्ञ',
    },
    'Bengali (বাংলা)': {
      'క': 'ক', 'ఖ': 'খ', 'గ': 'গ', 'ఘ': 'ঘ', 'ఙ': 'ঙ', 'చ': 'চ', 'ఛ': 'ছ',
      'జ': 'জ', 'ఝ': 'ঝ', 'ఞ': 'ঞ', 'ట': 'ট', 'ఠ': 'ঠ', 'డ': 'ড', 'ఢ': 'ঢ',
      'ణ': 'ণ', 'త': 'ত', 'థ': 'থ', 'ద': 'দ', 'ధ': 'ধ', 'న': 'ন', 'ప': 'প',
      'ఫ': 'ফ', 'బ': 'ব', 'భ': 'ভ', 'మ': 'ম', 'య': 'য', 'ర': 'র', 'ల': 'ল',
      'వ': 'ব', 'శ': 'শ', 'ష': 'ষ', 'స': 'স', 'హ': 'হ', 'ళ': 'ল', 'క్ష': 'ক্ষ', 'జ్ఞ': 'জ্ঞ',
    },
    'Assamese (অসমীয়া)': {
      'క': 'ক', 'ఖ': 'খ', 'గ': 'গ', 'ఘ': 'ঘ', 'ఙ': 'ঙ', 'చ': 'চ', 'ఛ': 'ছ',
      'జ': 'জ', 'ఝ': 'ঝ', 'ఞ': 'ঞ', 'ట': 'ট', 'ఠ': 'ঠ', 'డ': 'ড', 'ఢ': 'ঢ',
      'ణ': 'ণ', 'త': 'ত', 'థ': 'থ', 'ద': 'দ', 'ధ': 'ধ', 'న': 'ন', 'ప': 'প',
      'ఫ': 'ফ', 'బ': 'ব', 'భ': 'ভ', 'మ': 'ম', 'య': 'য', 'ర': 'ৰ', 'ల': 'ল',
      'వ': 'ৱ', 'శ': 'শ', 'ష': 'ষ', 'స': 'স', 'హ': 'হ', 'ళ': 'ল', 'క్ష': 'ক্ষ', 'జ్ఞ': 'জ্ঞ',
    },
    'Manipuri (মৈতৈ)': {
      'క': 'ক', 'ఖ': 'খ', 'గ': 'গ', 'ఘ': 'ঘ', 'ఙ': 'ঙ', 'చ': 'চ', 'ఛ': 'ছ',
      'జ': 'জ', 'ఝ': 'ঝ', 'ఞ': 'ঞ', 'ట': 'ট', 'ఠ': 'ঠ', 'డ': 'ড', 'ఢ': 'ঢ',
      'ణ': 'ণ', 'త': 'ত', 'థ': 'থ', 'ద': 'দ', 'ధ': 'ধ', 'న': 'ন', 'ప': 'প',
      'ఫ': 'ফ', 'బ': 'ব', 'భ': 'ভ', 'మ': 'ম', 'య': 'য', 'ర': 'র', 'ల': 'ল',
      'వ': 'ব', 'శ': 'শ', 'ష': 'ষ', 'స': 'স', 'హ': 'হ', 'ళ': 'ল', 'క్ష': 'ক্ষ', 'జ్ఞ': 'জ্ঞ',
    },
    'Gujarati (ગુજરાતી)': {
      'క': 'ક', 'ఖ': 'ખ', 'గ': 'ગ', 'ఘ': 'ઘ', 'ఙ': 'ઙ', 'చ': 'ચ', 'ఛ': 'છ',
      'జ': 'જ', 'ఝ': 'ઝ', 'ఞ': 'ઞ', 'ట': 'ટ', 'ఠ': 'ઠ', 'డ': 'ડ', 'ఢ': 'ઢ',
      'ణ': 'ણ', 'త': 'ત', 'థ': 'થ', 'ద': 'દ', 'ధ': 'ધ', 'న': 'ન', 'ప': 'પ',
      'ఫ': 'ફ', 'బ': 'બ', 'భ': 'ભ', 'మ': 'મ', 'య': 'ય', 'ర': 'ર', 'ల': 'લ',
      'వ': 'વ', 'శ': 'શ', 'ష': 'ષ', 'స': 'સ', 'హ': 'હ', 'ళ': 'ળ', 'క్ష': 'ક્ષ', 'జ్ఞ': 'જ્ઞ',
    },
    'Punjabi (ਪੰਜਾਬੀ)': {
      'క': 'ਕ', 'ఖ': 'ਖ', 'గ': 'ਗ', 'ఘ': 'ਘ', 'ఙ': 'ਙ', 'చ': 'ਚ', 'ఛ': 'ਛ',
      'జ': 'ਜ', 'ఝ': 'ਝ', 'ఞ': 'ਞ', 'ట': 'ਟ', 'ఠ': 'ਠ', 'డ': 'ਡ', 'ఢ': 'ਢ',
      'ణ': 'ਣ', 'త': 'ਤ', 'థ': 'ਥ', 'ద': 'ਦ', 'ధ': 'ਧ', 'న': 'ਨ', 'ప': 'ਪ',
      'ఫ': 'ਫ', 'బ': 'ਬ', 'భ': 'ਭ', 'మ': 'ਮ', 'య': 'ਯ', 'ర': 'ਰ', 'ల': 'ਲ',
      'వ': 'ਵ', 'శ': 'ਸ਼', 'ష': 'ਸ਼', 'స': 'ਸ', 'హ': 'ਹ', 'ళ': 'ਲ਼', 'క్ష': 'ਕ੍ਸ਼', 'జ్ఞ': 'ਜ੍ਞ',
    },
    'Odia (ଓଡ଼ିଆ)': {
      'క': 'କ', 'ఖ': 'ଖ', 'గ': 'ଗ', 'ఘ': 'ଘ', 'ఙ': 'ଙ', 'చ': 'ଚ', 'ఛ': 'ଛ',
      'జ': 'ଜ', 'ఝ': 'ଝ', 'ఞ': 'ଞ', 'ట': 'ଟ', 'ఠ': 'ଠ', 'డ': 'ଡ', 'ఢ': 'ଢ',
      'ణ': 'ଣ', 'త': 'ତ', 'థ': 'ଥ', 'ద': 'ଦ', 'ధ': 'ଧ', 'న': 'ନ', 'ప': 'ପ',
      'ఫ': 'ଫ', 'బ': 'ବ', 'భ': 'ଭ', 'మ': 'ମ', 'య': 'ଯ', 'ర': 'ର', 'ల': 'ଲ',
      'వ': 'ଵ', 'శ': 'ଶ', 'ష': 'ଷ', 'స': 'ସ', 'హ': 'ହ', 'ళ': 'ଳ', 'క్ష': 'କ୍ଷ', 'జ్ఞ': 'ଜ୍ଞ',
    },
    'Tamil (தமிழ்)': {
      'క': 'க', 'ఖ': 'க', 'గ': 'க', 'ఘ': 'க', 'ఙ': 'ங', 'చ': 'ச', 'ఛ': 'ச',
      'జ': 'ஜ', 'ఝ': 'ஜ', 'ఞ': 'ஞ', 'ట': 'ட', 'ఠ': 'ட', 'డ': 'ட', 'ఢ': 'ட',
      'ణ': 'ண', 'త': 'த', 'థ': 'த', 'ద': 'த', 'ధ': 'த', 'న': 'ந', 'ప': 'ப',
      'ఫ': 'ப', 'బ': 'ப', 'భ': 'ப', 'మ': 'ம', 'య': 'ய', 'ర': 'ர', 'ల': 'ல',
      'వ': 'வ', 'శ': 'ஶ', 'ష': 'ஷ', 'స': 'ஸ', 'హ': 'ஹ', 'ళ': 'ள', 'క్ష': 'க்ஷ', 'జ్ఞ': 'ஜ்ஞ',
    },
    'Kannada (ಕನ್ನಡ)': {
      'క': 'ಕ', 'ఖ': 'ಖ', 'గ': 'ಗ', 'ఘ': 'ಘ', 'ఙ': 'ಙ', 'చ': 'ಚ', 'ఛ': 'ಛ',
      'జ': 'ಜ', 'ఝ': 'ಝ', 'ఞ': 'ಞ', 'ట': 'ಟ', 'ఠ': 'ಠ', 'డ': 'ಡ', 'ఢ': 'ಢ',
      'ణ': 'ಣ', 'త': 'ತ', 'థ': 'ಥ', 'ద': 'ದ', 'ధ': 'ಧ', 'న': 'ನ', 'ప': 'ಪ',
      'ఫ': 'ಫ', 'బ': 'ಬ', 'భ': 'ಭ', 'మ': 'ಮ', 'య': 'ಯ', 'ర': 'ರ', 'ల': 'ಲ',
      'వ': 'ವ', 'శ': 'ಶ', 'ష': 'ಷ', 'స': 'ಸ', 'హ': 'ಹ', 'ళ': 'ಳ', 'క్ష': 'ಕ್ಷ', 'జ్ఞ': 'ಜ್ಞ',
    },
    'Malayalam (മലയാളം)': {
      'క': 'ക', 'ఖ': 'ഖ', 'గ': 'ഗ', 'ఘ': 'ഘ', 'ఙ': 'ങ', 'చ': 'ച', 'ఛ': 'ഛ',
      'జ': 'ജ', 'ఝ': 'ഝ', 'ఞ': 'ഞ', 'ట': 'ട', 'ఠ': 'ഠ', 'డ': 'ഡ', 'ఢ': 'ഢ',
      'ణ': 'ണ', 'త': 'ത', 'థ': 'ഥ', 'ద': 'ദ', 'ధ': 'ധ', 'న': 'ന', 'ప': 'പ',
      'ఫ': 'ഫ', 'బ': 'ബ', 'భ': 'ഭ', 'మ': 'മ', 'య': 'യ', 'ర': 'ര', 'ల': 'ല',
      'వ': 'വ', 'శ': 'ശ', 'ష': 'ഷ', 'స': 'സ', 'హ': 'ഹ', 'ళ': 'ള', 'క్ష': 'ക്ഷ', 'జ్ఞ': 'ജ്ഞ',
    },
  };

  Map<String, String> _generateBarahkhadi(String lang) {
    final Map<String, String> result = {};
    final consMap = teluguToLangMap[lang] ?? const {};
    final vowels = languageVowelSigns[lang] ?? const {'': ''};

    for (final b in _teluguBase) {
      vowels.forEach((vSign, matra) {
        final teluguLetter = b + vSign;
        final langLetter = (consMap[b] ?? '') + matra;
        result[teluguLetter] = langLetter;
      });
    }
    return result;
  }

  @override
  Widget build(BuildContext context) {
    // Hindi is the answer language (always shown in options) — hide it from
    // the drawer so users only pick scripts that look different from Hindi.
    final languages = teluguToLangMap.keys
        .where((k) => k != 'Hindi (हिन्दी)')
        .toList();
    final barahkhadiMap = _generateBarahkhadi(selectedLanguage);

    return Scaffold(
      appBar: AppBar(title: Text('Barahkhadi — $selectedLanguage')),
      drawer: Drawer(
        child: ListView(
          children: [
            DrawerHeader(
              decoration: const BoxDecoration(color: Colors.teal),
              child: const Center(
                  child: Text('भाषाएँ / Languages',
                      style: TextStyle(fontSize: 20, color: Colors.white)
                  )
              ),
            ),
            ...languages.map((lang) => ListTile(
              title: Text(lang),
              trailing: lang == selectedLanguage ? const Icon(Icons.check) : null,
              onTap: () {
                setState(() {
                  selectedLanguage = lang;
                });
                Navigator.pop(context);
              },
            )),
            ListTile(
              leading: const Icon(Icons.translate, color: Colors.deepPurple),
              title: const Text('Urdu (اردو)'),
              subtitle: const Text('Separate quiz — RTL script'),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const UrduQuizScreen()),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.language, color: Colors.indigo),
              title: const Text('Arabic (العربية)'),
              subtitle: const Text('Separate quiz — RTL script'),
              onTap: () {
                Navigator.pop(context);
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ArabicQuizScreen()),
                );
              },
            ),
            const Divider(),
            ListTile(
              leading: const Icon(Icons.analytics),
              title: const Text('Analytics Report'),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AnalyticsReportScreen()),
                );
              },
            ),
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: const Text('About'),
              onTap: () => showAboutDialog(
                context: context,
                applicationName: 'Barahkhadi Trainer',
                applicationVersion: '1.0',
                applicationIcon: const Icon(Icons.school, size: 40, color: Colors.teal),
                children: [
                  const SizedBox(height: 16),
                  const Text(
                    'नमस्कार 🙏',
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'यह ऐप मनोज पाली द्वारा भारतीय भाषाओं और लिपियों को आसानी से सीखने में मदद के लिए बनाया गया है — बच्चों और बड़ों, सभी के लिए।',
                    style: TextStyle(fontSize: 14, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    'अगर आपको यह ऐप उपयोगी लगा तो कृपया अपने परिवार और दोस्तों के साथ ज़रूर साझा करें। आपका एक छोटा-सा सहयोग किसी और को भारत की समृद्ध भाषाओं और लिपियों से जुड़ने में मदद कर सकता है। 🌱',
                    style: TextStyle(fontSize: 14, height: 1.4),
                  ),
                  const SizedBox(height: 20),
                  const Divider(),
                  const SizedBox(height: 8),
                  const Text(
                    'Developer',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Colors.teal),
                  ),
                  const SizedBox(height: 4),
                  const Text('Manoj Pali', style: TextStyle(fontSize: 16)),
                  const SizedBox(height: 12),
                  const Text(
                    '📞 Feedback के लिए:',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Colors.teal),
                  ),
                  const SizedBox(height: 4),
                  const SelectableText(
                    '+91 87702 76989',
                    style: TextStyle(fontSize: 16, color: Colors.black87),
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    '🔗 LinkedIn:',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Colors.teal),
                  ),
                  const SizedBox(height: 4),
                  const SelectableText(
                    'https://www.linkedin.com/in/manoj-pali-b459292b/',
                    style: TextStyle(fontSize: 13, color: Colors.blue),
                  ),
                  const SizedBox(height: 16),
                  const Divider(),
                  const SizedBox(height: 8),
                  const Text(
                    'Build Identity',
                    style: TextStyle(fontWeight: FontWeight.bold, color: Colors.teal),
                  ),
                  const SizedBox(height: 4),
                  Text('Build date: $kBuildDate',
                      style: const TextStyle(fontSize: 13)),
                  const SizedBox(height: 2),
                  SelectableText(
                    'Fingerprint: $kBuildFingerprint',
                    style: const TextStyle(
                      fontSize: 13,
                      fontFamily: 'monospace',
                      color: Colors.black87,
                    ),
                  ),
                  const SizedBox(height: 20),
                  const Center(
                    child: Text(
                      'बहुत-बहुत धन्यवाद! 🌟',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                    ),
                  ),
                  const SizedBox(height: 8),
                ],
              ),
            ),
          ],
        ),
      ),
      body: Column(
        children: [
          if (!LicenseManager.isLicensed && LicenseManager.isTrialActive)
            _trialBanner(context),
          Expanded(
            child: AnimatedSwitcher(
              duration: const Duration(milliseconds: 500),
              transitionBuilder: (Widget child, Animation<double> animation) {
                return FadeTransition(
                  opacity: animation,
                  child: SlideTransition(
                    position: Tween<Offset>(
                      begin: const Offset(0.0, 0.1),
                      end: Offset.zero,
                    ).animate(animation),
                    child: child,
                  ),
                );
              },
              child: QuizPage(
                key: ValueKey<String>(selectedLanguage),
                language: selectedLanguage,
                barahkhadiMap: barahkhadiMap,
                hindiBarahkhadiMap: _generateBarahkhadi('Hindi (हिन्दी)'),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _trialBanner(BuildContext context) {
    final remaining = LicenseManager.daysRemaining;
    final urgent = remaining <= 7;
    final bg = urgent ? Colors.red.shade50 : Colors.amber.shade50;
    final fg = urgent ? Colors.red.shade800 : Colors.amber.shade900;
    final iconColor = urgent ? Colors.red.shade700 : Colors.amber.shade800;
    return Material(
      color: bg,
      child: InkWell(
        onTap: () {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => LicenseScreen(
                onActivated: () {
                  Navigator.pop(context);
                  setState(() {});
                },
              ),
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          child: Row(
            children: [
              Icon(Icons.access_time, color: iconColor, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  remaining == 0
                      ? 'Trial आज ख़त्म हो रहा है — अभी subscribe कर लो'
                      : '$remaining दिन बाक़ी हैं — अभी subscribe कर लो',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    color: fg,
                  ),
                ),
              ),
              Text('Subscribe ›',
                  style: TextStyle(
                      color: fg,
                      fontWeight: FontWeight.bold,
                      fontSize: 14)),
            ],
          ),
        ),
      ),
    );
  }
}

class QuizPage extends StatefulWidget {
  final String language;
  final Map<String, String> barahkhadiMap;
  final Map<String, String> hindiBarahkhadiMap;
  const QuizPage({super.key, required this.language, required this.barahkhadiMap, required this.hindiBarahkhadiMap});

  @override
  State<QuizPage> createState() => _QuizPageState();
}

class _QuizPageState extends State<QuizPage> {
  final Random _rand = Random();
  late String _target;
  late String _answer;
  List<String> _options = [];
  int _score = 0, _total = 0;
  String _feedback = '';
  String? _selectedOption;
  bool _isCorrect = false;
  late ConfettiController _confettiController;
  late FlutterTts _flutterTts;
  int _currentLevel = 1;

  int _countMastered() {
    final statsBox = Hive.box('letterStats');
    int mastered = 0;
    for (final letter in widget.barahkhadiMap.keys) {
      final s = statsBox.get(letter, defaultValue: {'correct': 0, 'wrong': 0});
      if (((s['correct'] ?? 0) as int) - ((s['wrong'] ?? 0) as int) >= 3) {
        mastered++;
      }
    }
    return mastered;
  }

  @override
  void initState() {
    super.initState();
    _confettiController = ConfettiController(duration: const Duration(seconds: 2));
    _flutterTts = FlutterTts();
    _flutterTts.setLanguage("hi-IN"); // Hindi is used for universal pronunciation
    _flutterTts.setSpeechRate(0.4);
    _currentLevel = kLevelFor(_countMastered());
    _nextQuestion();
  }

  @override
  void dispose() {
    _confettiController.dispose();
    _flutterTts.stop();
    super.dispose();
  }

  Future<void> _speakTarget() async {
    String textToSpeak = widget.hindiBarahkhadiMap[_target] ?? _target;
    await _flutterTts.speak(textToSpeak);
  }

  // Helper: extract Telugu base and matra
  Map<String,String> _splitTeluguLetter(String letter) {
    final vowels = {'ా','ి','ీ','ు','ూ','ె','ే','ై','ొ','ో','ౌ'};
    String base = letter;
    String matra = '';
    vowels.forEach((v) {
      if (letter.endsWith(v)) {
        base = letter.replaceAll(v, '');
        matra = v;
      }
    });
    return {'base': base, 'matra': matra};
  }
  late DateTime _questionStartTime;
  void _nextQuestion() {
    _questionStartTime = DateTime.now();
    final allLetters = widget.barahkhadiMap.keys.toList();
    if (allLetters.isEmpty) return;

    var statsBox = Hive.box('letterStats');
    List<String> activeSet = [];
    
    // We sort letters to introduce simpler ones first. 
    // Base consonants have length 1, matras add to length. So sorting by length then alphabetically creates a natural curriculum.
    List<String> orderedLetters = List.from(allLetters);
    orderedLetters.sort((a, b) {
      if (a.length != b.length) return a.length.compareTo(b.length);
      return a.compareTo(b);
    });

    for (String letter in orderedLetters) {
      var stats = statsBox.get(letter, defaultValue: {'correct': 0, 'wrong': 0});
      int correct = (stats['correct'] ?? 0) as int;
      int wrong = (stats['wrong'] ?? 0) as int;
      int mastery = correct - wrong;
      
      // If not mastered (mastery < 3), add to active learning set
      if (mastery < 3) {
        activeSet.add(letter);
      }
      
      // Keep working memory small: 7 items max for primary level kids
      if (activeSet.length >= 7) {
        break;
      }
    }
    
    // If all mastered, review all
    if (activeSet.isEmpty) {
      activeSet = allLetters;
    }

    // Pick a target from activeSet weighted by wrong count
    List<String> weightedPool = [];
    for(String letter in activeSet) {
      var stats = statsBox.get(letter, defaultValue: {'correct': 0, 'wrong': 0});
      int wrongCount = (stats['wrong'] ?? 0) as int;
      int weight = 1 + wrongCount; 
      for(int i=0; i<weight; i++){
        weightedPool.add(letter);
      }
    }
    
    _target = weightedPool[_rand.nextInt(weightedPool.length)];
    // Answer + options always come from Hindi map; the displayed letter
    // (in build) comes from selected-language map. Same Telugu key drives both.
    _answer = widget.hindiBarahkhadiMap[_target]!;

    // Distractor Logic (Psychology based)
    final split = _splitTeluguLetter(_target);
    final targetBase = split['base']!;
    final targetMatra = split['matra']!;

    List<String> sameMatraOpts = [];
    List<String> sameBaseOpts = [];
    List<String> randomOpts = widget.hindiBarahkhadiMap.values.toList();

    for (var entry in widget.hindiBarahkhadiMap.entries) {
      if (entry.value == _answer) continue;

      var parts = _splitTeluguLetter(entry.key);
      if (parts['matra'] == targetMatra) {
        sameMatraOpts.add(entry.value);
      }
      if (parts['base'] == targetBase) {
        sameBaseOpts.add(entry.value);
      }
    }

    List<String> wrongOptions = [];
    
    // 1. One option with same matra, different base (tests consonant recognition)
    if (sameMatraOpts.isNotEmpty) {
      wrongOptions.add(sameMatraOpts[_rand.nextInt(sameMatraOpts.length)]);
    }
    
    // 2. One option with same base, different matra (tests vowel recognition)
    if (sameBaseOpts.isNotEmpty) {
      wrongOptions.add(sameBaseOpts[_rand.nextInt(sameBaseOpts.length)]);
    }

    // 3. Fill the rest randomly
    while (wrongOptions.length < 3 && randomOpts.isNotEmpty) {
      String r = randomOpts[_rand.nextInt(randomOpts.length)];
      if (r != _answer && !wrongOptions.contains(r)) {
        wrongOptions.add(r);
      }
    }

    final opts = ([_answer] + wrongOptions)..shuffle();

    setState(() {
      _options = opts;
      _feedback = '';
      _selectedOption = null;
    });
  }

  void _select(String opt) async {
    final isCorrect = opt == _answer;
    final responseTime = DateTime.now().difference(_questionStartTime).inMilliseconds / 1000.0;

    // Haptic Feedback
    if (isCorrect) {
      HapticFeedback.lightImpact();
    } else {
      HapticFeedback.heavyImpact();
      Future.delayed(const Duration(milliseconds: 150), () => HapticFeedback.heavyImpact());
    }

    // Update letter-level stats
    var statsBox = Hive.box('letterStats');
    var current = statsBox.get(_target, defaultValue: {'correct': 0, 'wrong': 0, 'avgTime': 0.0});
    int newCorrect = current['correct'] + (isCorrect ? 1 : 0);
    int newWrong = current['wrong'] + (!isCorrect ? 1 : 0);
    int totalAttempts = newCorrect + newWrong;
    double newAvgTime = ((current['avgTime'] * (totalAttempts - 1)) + responseTime) / totalAttempts;

    await statsBox.put(_target, {
      'correct': newCorrect,
      'wrong': newWrong,
      'avgTime': newAvgTime,
    });

    // Update gamification streak
    var gamBox = Hive.box('gamification');
    int streak = gamBox.get('streak', defaultValue: 0);
    streak = isCorrect ? streak + 1 : 0;
    await gamBox.put('streak', streak);

    // Play Confetti on milestones (every 5 streak)
    if (isCorrect && streak > 0 && streak % 5 == 0) {
      _confettiController.play();
    }

    // Detect a level-up: re-count mastered letters after this answer and
    // compare to the level we entered the question with.
    bool leveledUp = false;
    int newLevel = _currentLevel;
    if (isCorrect) {
      newLevel = kLevelFor(_countMastered());
      if (newLevel > _currentLevel) {
        leveledUp = true;
        _currentLevel = newLevel;
      }
    }

    // Pick a Duolingo-style phrase + speak it. On wrong answers, also speak
    // the correct letter so the user hears what it should have been.
    final phrase = isCorrect
        ? kCorrectPhrases[_rand.nextInt(kCorrectPhrases.length)]
        : kWrongPhrases[_rand.nextInt(kWrongPhrases.length)];
    if (leveledUp) {
      final levelName = kLevelNames[newLevel - 1];
      _flutterTts.speak('Level अप! Level $newLevel — $levelName! बहुत बढ़िया!');
      _confettiController.play();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('🎉 Level Up! Level $newLevel — $levelName',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          backgroundColor: Colors.amber.shade700,
          duration: const Duration(seconds: 3),
        ),
      );
    } else {
      _flutterTts.speak(isCorrect ? phrase : '$_answer। $phrase');
    }

    // Update UI
    setState(() {
      _total++;
      _selectedOption = opt;
      _isCorrect = isCorrect;
      _feedback = isCorrect ? '✅ $phrase' : '❌ $phrase  सही: $_answer';
      if (isCorrect) _score++;
    });

    Future.delayed(const Duration(milliseconds: 300), () {
      setState(() {
        _selectedOption = null;
      });
    });
    Future.delayed(const Duration(milliseconds: 700), _nextQuestion);
  }

  Widget _buildOptionButton(String opt) {
    Color bgColor = Colors.teal;
    if (_selectedOption != null) {
      if (_selectedOption == opt) {
        bgColor = _isCorrect ? Colors.green : Colors.red;
      } else if (!_isCorrect && opt == _answer) {
        bgColor = Colors.greenAccent.shade400;
      }
    }

    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _selectedOption == null ? () => _select(opt) : null,
          child: Center(
            child: Text(opt, style: const TextStyle(fontSize: 24, color: Colors.white)),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accuracy = _total == 0 ? 0.0 : (_score / _total * 100);

    // Calculate Mastery
    var statsBox = Hive.box('letterStats');
    int masteredCount = 0;
    for (String letter in widget.barahkhadiMap.keys) {
      var stats = statsBox.get(letter, defaultValue: {'correct': 0, 'wrong': 0});
      int correct = (stats['correct'] ?? 0) as int;
      int wrong = (stats['wrong'] ?? 0) as int;
      if (correct - wrong >= 3) {
        masteredCount++;
      }
    }
    int totalLetters = widget.barahkhadiMap.length;
    double progress = totalLetters == 0 ? 0 : masteredCount / totalLetters;
    final level = kLevelFor(masteredCount);
    final levelName = kLevelNames[level - 1];

    return Stack(
      alignment: Alignment.topCenter,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              // Level badge
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    colors: [Colors.amber.shade600, Colors.orange.shade400],
                  ),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(Icons.star, color: Colors.white, size: 20),
                    const SizedBox(width: 6),
                    Text('Level $level — $levelName',
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold)),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              // Progress Bar
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Mastery: $masteredCount / $totalLetters', style: TextStyle(color: Colors.teal.shade700, fontWeight: FontWeight.bold)),
                      Text('${(progress * 100).toStringAsFixed(1)}% Learned', style: TextStyle(color: Colors.teal.shade700, fontWeight: FontWeight.bold)),
                    ],
                  ),
                  const SizedBox(height: 4),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(10),
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 10,
                      backgroundColor: Colors.teal.shade100,
                      color: Colors.teal,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Card(
                elevation: 10,
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                color: Colors.teal.shade100.withOpacity(0.4),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
              child: Column(
                children: [
                  Text('आप सीख रहे हैं:', style: TextStyle(fontSize: 16, color: Colors.teal.shade700)),
                  Text(widget.language,
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: Colors.teal)),
                  const SizedBox(height: 12),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Text('यह कौन सा अक्षर है?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w500)),
                      IconButton(
                        icon: const Icon(Icons.volume_up, color: Colors.teal),
                        onPressed: _speakTarget,
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Container(
                    height: 150,
                    width: double.infinity,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 8, offset: Offset(2, 4))]),
                    child: TweenAnimationBuilder<double>(
                      key: ValueKey(_target), // Restart animation on new letter
                      tween: Tween<double>(begin: 0.0, end: 1.0),
                      duration: const Duration(milliseconds: 1200),
                      curve: Curves.easeInOut,
                      builder: (context, value, child) {
                        return ClipRect(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            widthFactor: value,
                            child: Opacity(
                              opacity: value.clamp(0.0, 1.0),
                              child: child,
                            ),
                          ),
                        );
                      },
                      child: Container(
                        alignment: Alignment.center,
                        width: double.infinity,
                        child: Text(
                          widget.barahkhadiMap[_target] ?? _target,
                          style: const TextStyle(fontSize: 100, fontWeight: FontWeight.bold, color: Colors.teal),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Expanded(
            child: GridView.count(
              crossAxisCount: 2,
              mainAxisSpacing: 12,
              crossAxisSpacing: 12,
              childAspectRatio: 2.6,
              children: _options.map(_buildOptionButton).toList(),
            ),
          ),
          const SizedBox(height: 8),
          Text(_feedback, style: const TextStyle(fontSize: 18)),
          const SizedBox(height: 8),
          Text('Score: $_score / $_total | Accuracy: ${accuracy.toStringAsFixed(1)}%'),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  icon: const Icon(Icons.skip_next),
                  label: const Text('Next'),
                  onPressed: _nextQuestion,
                ),
              ),
            ],
          ),
        ],
      ),
    ),
    ConfettiWidget(
      confettiController: _confettiController,
      blastDirectionality: BlastDirectionality.explosive, // radial explosion
      shouldLoop: false,
      colors: const [Colors.green, Colors.blue, Colors.pink, Colors.orange, Colors.purple],
    ),
  ],
);
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Urdu Quiz — separate screen.
// Urdu uses Perso-Arabic abjad (RTL, vowels as harkat), so the barahkhadi grid
// concept does not apply. We test single-letter recognition: show one Urdu
// letter, ask the user to pick the matching Hindi consonant.
// Several Urdu letters share the same Hindi sound (e.g. س/ث/ص → स) — for those
// any matching Hindi value is treated as correct.
// ─────────────────────────────────────────────────────────────────────────────

class UrduQuizScreen extends StatefulWidget {
  const UrduQuizScreen({super.key});
  @override
  State<UrduQuizScreen> createState() => _UrduQuizScreenState();
}

class _UrduQuizScreenState extends State<UrduQuizScreen> {
  static const Map<String, String> _urduToHindi = {
    'ا': 'अ', 'ب': 'ब', 'پ': 'प', 'ت': 'त', 'ٹ': 'ट',
    'ث': 'स', 'ج': 'ज', 'چ': 'च', 'ح': 'ह', 'خ': 'ख',
    'د': 'द', 'ڈ': 'ड', 'ذ': 'ज़', 'ر': 'र', 'ڑ': 'ड़',
    'ز': 'ज़', 'س': 'स', 'ش': 'श', 'ص': 'स', 'ض': 'ज़',
    'ط': 'त', 'ظ': 'ज़', 'ع': 'अ', 'غ': 'ग़', 'ف': 'फ',
    'ق': 'क़', 'ک': 'क', 'گ': 'ग', 'ل': 'ल', 'م': 'म',
    'ن': 'न', 'و': 'व', 'ہ': 'ह', 'ی': 'य', 'ے': 'ए',
  };

  final Random _rand = Random();
  late String _target;
  late String _answer;
  List<String> _options = [];
  int _score = 0, _total = 0;
  String _feedback = '';
  String? _selectedOption;
  bool _isCorrect = false;
  late FlutterTts _flutterTts;

  @override
  void initState() {
    super.initState();
    _flutterTts = FlutterTts();
    _flutterTts.setLanguage('hi-IN');
    _flutterTts.setSpeechRate(0.4);
    _nextQuestion();
  }

  @override
  void dispose() {
    _flutterTts.stop();
    super.dispose();
  }

  Future<void> _speakTarget() async {
    await _flutterTts.speak(_answer);
  }

  void _nextQuestion() {
    final allLetters = _urduToHindi.keys.toList();
    _target = allLetters[_rand.nextInt(allLetters.length)];
    _answer = _urduToHindi[_target]!;

    final pool = _urduToHindi.values.toSet().toList()..remove(_answer);
    pool.shuffle(_rand);
    final distractors = pool.take(3).toList();
    final opts = ([_answer] + distractors)..shuffle(_rand);

    setState(() {
      _options = opts;
      _feedback = '';
      _selectedOption = null;
    });
  }

  void _select(String opt) {
    final isCorrect = opt == _answer;
    final phrase = isCorrect
        ? kCorrectPhrases[_rand.nextInt(kCorrectPhrases.length)]
        : kWrongPhrases[_rand.nextInt(kWrongPhrases.length)];
    _flutterTts.speak(isCorrect ? phrase : '$_answer। $phrase');
    setState(() {
      _total++;
      _selectedOption = opt;
      _isCorrect = isCorrect;
      _feedback = isCorrect ? '✅ $phrase' : '❌ $phrase  सही: $_answer';
      if (isCorrect) _score++;
    });
    Future.delayed(const Duration(milliseconds: 800), () {
      if (mounted) _nextQuestion();
    });
  }

  Widget _buildOptionButton(String opt) {
    Color bgColor = Colors.teal;
    if (_selectedOption != null) {
      if (_selectedOption == opt) {
        bgColor = _isCorrect ? Colors.green : Colors.red;
      } else if (!_isCorrect && opt == _answer) {
        bgColor = Colors.greenAccent.shade400;
      }
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _selectedOption == null ? () => _select(opt) : null,
          child: Center(
            child: Text(opt, style: const TextStyle(fontSize: 28, color: Colors.white)),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accuracy = _total == 0 ? 0.0 : (_score / _total * 100);
    return Scaffold(
      appBar: AppBar(title: const Text('Urdu (اردو) — Hindi me pehchaano')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Card(
              elevation: 10,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              color: Colors.deepPurple.shade50,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Text('यह कौन सा अक्षर है?',
                            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                        IconButton(
                          icon: const Icon(Icons.volume_up, color: Colors.deepPurple),
                          onPressed: _speakTarget,
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Container(
                      height: 160,
                      width: double.infinity,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: const [
                          BoxShadow(color: Colors.black12, blurRadius: 8, offset: Offset(2, 4))
                        ],
                      ),
                      child: Directionality(
                        textDirection: TextDirection.rtl,
                        child: Text(
                          _target,
                          style: const TextStyle(
                            fontSize: 110,
                            fontWeight: FontWeight.bold,
                            color: Colors.deepPurple,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: GridView.count(
                crossAxisCount: 2,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 2.6,
                children: _options.map(_buildOptionButton).toList(),
              ),
            ),
            const SizedBox(height: 8),
            Text(_feedback, style: const TextStyle(fontSize: 18)),
            const SizedBox(height: 8),
            Text('Score: $_score / $_total | Accuracy: ${accuracy.toStringAsFixed(1)}%'),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.skip_next),
                    label: const Text('Next'),
                    onPressed: _nextQuestion,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Arabic Quiz — separate screen.
// Arabic uses 28 base letters (Persian/Urdu adds پ چ ٹ ڈ ڑ گ which are absent).
// Same RTL pattern: show Arabic letter, user picks Hindi consonant. No
// auto-speak — sound plays only when speaker icon is tapped.
// ─────────────────────────────────────────────────────────────────────────────

class ArabicQuizScreen extends StatefulWidget {
  const ArabicQuizScreen({super.key});
  @override
  State<ArabicQuizScreen> createState() => _ArabicQuizScreenState();
}

class _ArabicQuizScreenState extends State<ArabicQuizScreen> {
  static const Map<String, String> _arabicToHindi = {
    'ا': 'अ', 'ب': 'ब', 'ت': 'त', 'ث': 'स', 'ج': 'ज',
    'ح': 'ह', 'خ': 'ख', 'د': 'द', 'ذ': 'ज़', 'ر': 'र',
    'ز': 'ज़', 'س': 'स', 'ش': 'श', 'ص': 'स', 'ض': 'ज़',
    'ط': 'त', 'ظ': 'ज़', 'ع': 'अ', 'غ': 'ग़', 'ف': 'फ',
    'ق': 'क़', 'ك': 'क', 'ل': 'ल', 'م': 'म', 'ن': 'न',
    'ه': 'ह', 'و': 'व', 'ي': 'य',
  };

  final Random _rand = Random();
  late String _target;
  late String _answer;
  List<String> _options = [];
  int _score = 0, _total = 0;
  String _feedback = '';
  String? _selectedOption;
  bool _isCorrect = false;
  late FlutterTts _flutterTts;

  @override
  void initState() {
    super.initState();
    _flutterTts = FlutterTts();
    _flutterTts.setLanguage('hi-IN');
    _flutterTts.setSpeechRate(0.4);
    _nextQuestion();
  }

  @override
  void dispose() {
    _flutterTts.stop();
    super.dispose();
  }

  Future<void> _speakTarget() async {
    await _flutterTts.speak(_answer);
  }

  void _nextQuestion() {
    final allLetters = _arabicToHindi.keys.toList();
    _target = allLetters[_rand.nextInt(allLetters.length)];
    _answer = _arabicToHindi[_target]!;

    final pool = _arabicToHindi.values.toSet().toList()..remove(_answer);
    pool.shuffle(_rand);
    final distractors = pool.take(3).toList();
    final opts = ([_answer] + distractors)..shuffle(_rand);

    setState(() {
      _options = opts;
      _feedback = '';
      _selectedOption = null;
    });
  }

  void _select(String opt) {
    final isCorrect = opt == _answer;
    final phrase = isCorrect
        ? kCorrectPhrases[_rand.nextInt(kCorrectPhrases.length)]
        : kWrongPhrases[_rand.nextInt(kWrongPhrases.length)];
    _flutterTts.speak(isCorrect ? phrase : '$_answer। $phrase');
    setState(() {
      _total++;
      _selectedOption = opt;
      _isCorrect = isCorrect;
      _feedback = isCorrect ? '✅ $phrase' : '❌ $phrase  सही: $_answer';
      if (isCorrect) _score++;
    });
    Future.delayed(const Duration(milliseconds: 800), () {
      if (mounted) _nextQuestion();
    });
  }

  Widget _buildOptionButton(String opt) {
    Color bgColor = Colors.teal;
    if (_selectedOption != null) {
      if (_selectedOption == opt) {
        bgColor = _isCorrect ? Colors.green : Colors.red;
      } else if (!_isCorrect && opt == _answer) {
        bgColor = Colors.greenAccent.shade400;
      }
    }
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: _selectedOption == null ? () => _select(opt) : null,
          child: Center(
            child: Text(opt, style: const TextStyle(fontSize: 28, color: Colors.white)),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accuracy = _total == 0 ? 0.0 : (_score / _total * 100);
    return Scaffold(
      appBar: AppBar(title: const Text('Arabic (العربية) — Hindi me pehchaano')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Card(
              elevation: 10,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
              color: Colors.indigo.shade50,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 40, horizontal: 20),
                child: Column(
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Text('यह कौन सा अक्षर है?',
                            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                        IconButton(
                          icon: const Icon(Icons.volume_up, color: Colors.indigo),
                          onPressed: _speakTarget,
                        ),
                      ],
                    ),
                    const SizedBox(height: 20),
                    Container(
                      height: 160,
                      width: double.infinity,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(16),
                        boxShadow: const [
                          BoxShadow(color: Colors.black12, blurRadius: 8, offset: Offset(2, 4))
                        ],
                      ),
                      child: Directionality(
                        textDirection: TextDirection.rtl,
                        child: Text(
                          _target,
                          style: const TextStyle(
                            fontSize: 110,
                            fontWeight: FontWeight.bold,
                            color: Colors.indigo,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            Expanded(
              child: GridView.count(
                crossAxisCount: 2,
                mainAxisSpacing: 12,
                crossAxisSpacing: 12,
                childAspectRatio: 2.6,
                children: _options.map(_buildOptionButton).toList(),
              ),
            ),
            const SizedBox(height: 8),
            Text(_feedback, style: const TextStyle(fontSize: 18)),
            const SizedBox(height: 8),
            Text('Score: $_score / $_total | Accuracy: ${accuracy.toStringAsFixed(1)}%'),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    icon: const Icon(Icons.skip_next),
                    label: const Text('Next'),
                    onPressed: _nextQuestion,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Paywall / License Screen
// Shown after the trial expires. User pays via PhonePe QR, calls the developer
// with their Device ID, gets a license key, enters it here to unlock.
// ─────────────────────────────────────────────────────────────────────────────
class LicenseScreen extends StatefulWidget {
  final VoidCallback onActivated;
  const LicenseScreen({super.key, required this.onActivated});

  @override
  State<LicenseScreen> createState() => _LicenseScreenState();
}

class _LicenseScreenState extends State<LicenseScreen> {
  final _licenseController = TextEditingController();
  String _activationFeedback = '';
  bool _activationOk = false;

  @override
  void dispose() {
    _licenseController.dispose();
    super.dispose();
  }

  String _buildUpiUrl() {
    final params = {
      'pa': kDeveloperUpiId,
      'pn': kDeveloperName,
      'am': kSubscriptionAmount.toStringAsFixed(0),
      'cu': 'INR',
      'tn': 'Barahkhadi Subscription',
    };
    final query = params.entries
        .map((e) =>
            '${Uri.encodeComponent(e.key)}=${Uri.encodeComponent(e.value)}')
        .join('&');
    return 'upi://pay?$query';
  }

  Future<void> _callDeveloper() async {
    final uri = Uri(scheme: 'tel', path: kDeveloperPhone);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri);
    } else {
      _showCallFallback();
    }
  }

  void _showCallFallback() {
    showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Developer ko call karo'),
        content: const SelectableText(
          kDeveloperPhone,
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  Future<void> _activate() async {
    final input = _licenseController.text;
    if (input.trim().isEmpty) {
      setState(() {
        _activationFeedback = 'Pehle license key likhiye.';
        _activationOk = false;
      });
      return;
    }
    if (LicenseManager.validate(input)) {
      await LicenseManager.activate(input);
      setState(() {
        _activationFeedback = '✅ License activated! Welcome back.';
        _activationOk = true;
      });
      Future.delayed(const Duration(milliseconds: 1500), widget.onActivated);
    } else {
      setState(() {
        _activationFeedback = '❌ Galat license. Developer se sahi key prapt karein.';
        _activationOk = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Subscription Required'),
        backgroundColor: Colors.amber.shade700,
        foregroundColor: Colors.white,
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Trial expired banner
            Container(
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.amber.shade50,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.amber.shade300),
              ),
              child: Column(
                children: [
                  const Icon(Icons.lock_clock, size: 48, color: Colors.amber),
                  const SizedBox(height: 8),
                  const Text(
                    '$kTrialDays-Din Free Trial Khatam',
                    style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'Aapne yeh app $kTrialDays din free istemal kiya. Aage continue karne ke liye, kripya developer se subscription le aur license activate karein.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 14, height: 1.4),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),

            // Step 1 — PhonePe QR
            Text(
              'Step 1 — PhonePe / UPI se ₹${kSubscriptionAmount.toStringAsFixed(0)} bhejiye',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Colors.teal.shade800,
              ),
            ),
            const SizedBox(height: 12),
            Center(
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  boxShadow: const [
                    BoxShadow(color: Colors.black12, blurRadius: 8, offset: Offset(0, 4)),
                  ],
                ),
                child: QrImageView(
                  data: _buildUpiUrl(),
                  version: QrVersions.auto,
                  size: 220,
                  backgroundColor: Colors.white,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: SelectableText(
                kDeveloperUpiId,
                style: TextStyle(
                  fontSize: 16,
                  color: Colors.teal.shade700,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
            const SizedBox(height: 24),

            // Step 2 — Call developer
            Text(
              'Step 2 — Developer ko call karke license maango',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Colors.teal.shade800,
              ),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _callDeveloper,
              icon: const Icon(Icons.phone),
              label: const Text('Call $kDeveloperPhone'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.green.shade600,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
            const SizedBox(height: 8),
            Text(
              'Aapka Device ID developer ko bataye:',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade700),
            ),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: Colors.grey.shade300),
              ),
              child: SelectableText(
                LicenseManager.deviceId,
                style: const TextStyle(fontSize: 14, fontFamily: 'monospace'),
              ),
            ),
            const SizedBox(height: 24),

            // Step 3 — Enter license
            Text(
              'Step 3 — License key yahan likhiye',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Colors.teal.shade800,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _licenseController,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                hintText: 'XXXX-XXXX-XXXX',
                prefixIcon: Icon(Icons.vpn_key),
              ),
              textCapitalization: TextCapitalization.characters,
              style: const TextStyle(fontSize: 16, fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: _activate,
              icon: const Icon(Icons.lock_open),
              label: const Text('Activate License'),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.teal,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 14),
                textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
              ),
            ),
            if (_activationFeedback.isNotEmpty) ...[
              const SizedBox(height: 12),
              Center(
                child: Text(
                  _activationFeedback,
                  style: TextStyle(
                    color: _activationOk ? Colors.green.shade700 : Colors.red.shade700,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                  textAlign: TextAlign.center,
                ),
              ),
            ],

            const SizedBox(height: 32),
            const Divider(),
            const SizedBox(height: 12),
            const Text(
              'Aapka subscription developer ko app continue develop karne aur naye updates launch karne me madad karta hai. Bahut-bahut shukriya! 🙏',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.black54, height: 1.4),
            ),
            const SizedBox(height: 8),
            Text(
              '— $kDeveloperName',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 13, color: Colors.grey.shade700, fontStyle: FontStyle.italic),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// Splash screen — first thing kids see on launch. Multi-script letters
// bounce in, title scales up with an elastic curve, confetti pops, and the
// app speaks a friendly Hindi welcome. Auto-advances to AppGate in ~4s, or
// on tap (so adults can skip).
// ─────────────────────────────────────────────────────────────────────────────
class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});
  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen>
    with TickerProviderStateMixin {
  late ConfettiController _confetti;
  late AnimationController _titleController;
  late FlutterTts _tts;
  bool _navigated = false;

  // (script letter, ARGB color) — one 'ka' from each major Indian script
  // plus Arabic, in playful colors.
  static const List<(String, int)> _letters = [
    ('क', 0xFFE53935), // Hindi red
    ('క', 0xFFFB8C00), // Telugu orange
    ('ক', 0xFF43A047), // Bengali green
    ('ਕ', 0xFF1E88E5), // Punjabi blue
    ('ક', 0xFF8E24AA), // Gujarati purple
    ('ക', 0xFFD81B60), // Malayalam pink
    ('ಕ', 0xFF00ACC1), // Kannada cyan
    ('க', 0xFF3949AB), // Tamil indigo
    ('ك', 0xFF00897B), // Arabic teal
  ];

  @override
  void initState() {
    super.initState();
    _confetti = ConfettiController(duration: const Duration(seconds: 2));
    _titleController = AnimationController(
      duration: const Duration(milliseconds: 1500),
      vsync: this,
    )..forward();

    _tts = FlutterTts();
    _tts.setLanguage('hi-IN');
    _tts.setSpeechRate(0.45);

    Future.delayed(const Duration(milliseconds: 700), () {
      if (mounted) _tts.speak('स्वागत है! चलो सीखते हैं!');
    });
    Future.delayed(const Duration(milliseconds: 1800), () {
      if (mounted) _confetti.play();
    });
    Future.delayed(const Duration(milliseconds: 4000), _goToApp);
  }

  void _goToApp() {
    if (_navigated || !mounted) return;
    _navigated = true;
    Navigator.of(context).pushReplacement(
      PageRouteBuilder(
        transitionDuration: const Duration(milliseconds: 500),
        pageBuilder: (_, __, ___) => const AppGate(),
        transitionsBuilder: (_, animation, __, child) =>
            FadeTransition(opacity: animation, child: child),
      ),
    );
  }

  @override
  void dispose() {
    _confetti.dispose();
    _titleController.dispose();
    _tts.stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.of(context).size;
    return GestureDetector(
      onTap: _goToApp,
      child: Scaffold(
        backgroundColor: Colors.teal.shade50,
        body: Stack(
          alignment: Alignment.center,
          children: [
            // Bouncing letters falling from the top
            for (var i = 0; i < _letters.length; i++)
              _bouncyLetter(i, size),

            // Center hero — logo + title + tagline
            ScaleTransition(
              scale: CurvedAnimation(
                parent: _titleController,
                curve: Curves.elasticOut,
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: Colors.teal,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.teal.withOpacity(0.5),
                          blurRadius: 24,
                          spreadRadius: 6,
                        ),
                      ],
                    ),
                    child: const Icon(Icons.school,
                        size: 80, color: Colors.white),
                  ),
                  const SizedBox(height: 24),
                  const Text(
                    'Barahkhadi Trainer',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.bold,
                      color: Colors.teal,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'चलो, सीखते हैं! 🌟',
                    style: TextStyle(
                      fontSize: 22,
                      color: Colors.deepOrange,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),

            // "Tap to continue" hint, fades in last
            Positioned(
              bottom: 36,
              child: FadeTransition(
                opacity: CurvedAnimation(
                  parent: _titleController,
                  curve: const Interval(0.7, 1.0),
                ),
                child: Text(
                  'Tap to continue',
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.teal.shade400,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),

            // Confetti from top center
            Align(
              alignment: Alignment.topCenter,
              child: ConfettiWidget(
                confettiController: _confetti,
                blastDirection: pi / 2,
                maxBlastForce: 10,
                minBlastForce: 4,
                emissionFrequency: 0.06,
                numberOfParticles: 30,
                gravity: 0.3,
                colors: const [
                  Colors.red,
                  Colors.green,
                  Colors.blue,
                  Colors.orange,
                  Colors.purple,
                  Colors.pink,
                  Colors.amber,
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _bouncyLetter(int i, Size size) {
    final letter = _letters[i];
    final delay = i * 150;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: -1.5, end: 0.0),
      duration: Duration(milliseconds: 1200 + delay),
      curve: Curves.bounceOut,
      builder: (context, value, _) {
        final spacing = (size.width - 60) / (_letters.length - 1);
        final x = 30.0 + i * spacing;
        return Positioned(
          left: x - 24,
          top: size.height * 0.12 + value * size.height * 0.4,
          child: Text(
            letter.$1,
            style: TextStyle(
              fontSize: 42,
              fontWeight: FontWeight.bold,
              color: Color(letter.$2),
            ),
          ),
        );
      },
    );
  }
}
