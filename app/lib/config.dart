// Build-time configuration. The defaults target `supabase start` as seen from
// the Android emulator; release builds go through scripts/release.sh, which
// passes the real values and refuses to build without them.
import 'package:flutter/foundation.dart';

class Config {
  static const supabaseUrl = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'http://10.0.2.2:54321',
  );
  static const supabaseAnonKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_ACJWlzQHlZjBrEguHvfOxg_3BJgxAaH',
  );

  /// The name supabase_flutter files the signed-in session under: it is taken
  /// from the server's address (see main.dart, carrySessionOver).
  static String sessionKey(String url) => 'sb-${Uri.parse(url).host.split('.').first}-auth-token';

  /// Where the QR on a tag points. Printed stickers can't be changed, so this
  /// defaults to the production domain in every build; local testing overrides
  /// it with --dart-define=SCAN_BASE_URL=http://127.0.0.1:8093.
  static const scanBaseUrl = String.fromEnvironment(
    'SCAN_BASE_URL',
    defaultValue: 'https://connect.drivelink.tech',
  );

  /// e.g. https://connect.drivelink.tech/t/EE5WRD6P. The short path keeps the
  /// QR sparse enough to scan through a windshield; the host rewrites /t/* to
  /// the scan page (web/vercel.json, web/serve.py).
  static String tagUrl(String code) => '$scanBaseUrl/t/$code';

  /// What a car's connect QR holds. The code rides in the fragment, so a normal
  /// camera app opens a help page (web/v.html) without telling a server the code.
  static String v2vUrl(String code) => '$scanBaseUrl/v#$code';

  /// Live trip link. The secret rides in the fragment, which browsers never
  /// send to the server, so it stays out of hosting logs.
  static String tripUrl(String token) => '$scanBaseUrl/trip#$token';

  /// Firebase Cloud Messaging, for alerts that reach a closed app. Values come
  /// from the Firebase console (Project settings > Your apps > Android); with
  /// none set the app runs as before, on realtime only.
  ///   --dart-define=FIREBASE_API_KEY=... --dart-define=FIREBASE_APP_ID=...
  ///   --dart-define=FIREBASE_SENDER_ID=... --dart-define=FIREBASE_PROJECT_ID=...
  /// Where an authorised traffic-violation report goes (a webhook that accepts a multipart POST).
  /// Empty means this build offers no reporting. Keep the real address out of the repository:
  ///   --dart-define=VIOLATION_WEBHOOK_URL=https://...
  static const violationWebhookUrl = String.fromEnvironment('VIOLATION_WEBHOOK_URL');

  /// Optional secret the reporting service checks (sent as the `X-Api-Key` header), so only this app can post:
  ///   --dart-define=VIOLATION_WEBHOOK_KEY=...
  static const violationWebhookKey = String.fromEnvironment('VIOLATION_WEBHOOK_KEY');

  static const firebaseApiKey = String.fromEnvironment('FIREBASE_API_KEY');
  static const firebaseAppId = String.fromEnvironment('FIREBASE_APP_ID');
  static const firebaseSenderId = String.fromEnvironment('FIREBASE_SENDER_ID');
  static const firebaseProjectId = String.fromEnvironment('FIREBASE_PROJECT_ID');

  static bool get pushConfigured =>
      !kIsWeb && firebaseApiKey.isNotEmpty && firebaseAppId.isNotEmpty && firebaseSenderId.isNotEmpty && firebaseProjectId.isNotEmpty;

  /// Where "Protect a friend's car" sends people.
  static const appUrl = String.fromEnvironment('APP_URL', defaultValue: 'https://connect.drivelink.tech/get');

  /// Passes car-to-car messages between phones too far apart for Bluetooth
  /// (relay/). Several, with commas between, are all used at once, so one can fail.
  /// Empty means Bluetooth only.
  static const _v2vRelays = String.fromEnvironment('V2V_RELAY_URL');
  static List<String> get v2vRelayUrls => [for (final u in _v2vRelays.split(',')) if (u.trim().isNotEmpty) u.trim()];

  /// True when the build has a Google Maps key (android/local.properties, maps.key).
  static const googleMaps = bool.fromEnvironment('GOOGLE_MAPS');

  static const privacyUrl = '$scanBaseUrl/privacy';

  /// Experiments that are not ready for the public: road scan, violation
  /// reports, Witness mode, messages by sound, damage estimates and the RC check
  /// (which runs on made-up data until a provider is connected).
  ///   CONNECT_LABS=true flutter build apk --dart-define=LABS=true
  static const labs = bool.fromEnvironment('LABS');
}
