import 'package:google_sign_in/google_sign_in.dart';

/// The OAuth client of type "Web application" (public, not a secret). Android
/// sign-in also needs an "Android" client in the same Google Cloud project
/// with this app's package name and signing SHA-1.
const googleClientId = String.fromEnvironment(
  'GOOGLE_CLIENT_ID',
  defaultValue: '644632951361-eqiq2dni7i24hbi1spknuihaps4o7iae.apps.googleusercontent.com',
);

/// Sign-in failure with a message fit for the UI.
class AuthException implements Exception {
  const AuthException(this.message);
  final String message;

  @override
  String toString() => message;
}

class GoogleUser {
  const GoogleUser({required this.email, required this.idToken});
  final String email;

  /// Short-lived proof of identity; only our own server can act on it.
  final String idToken;
}

/// Google sign-in. Tests replace this with a fake.
class GoogleAuth {
  Future<void>? _ready;

  Future<void> _init() async {
    try {
      await (_ready ??= GoogleSignIn.instance.initialize(serverClientId: googleClientId));
    } catch (_) {
      _ready = null; // allow another try
      rethrow;
    }
  }

  /// Shows Google's account sheet. Throws [AuthException] if it doesn't complete.
  Future<GoogleUser> signIn() async {
    try {
      await _init();
      final account = await GoogleSignIn.instance.authenticate();
      final token = account.authentication.idToken;
      if (token == null) throw const AuthException('Google returned no identity token.');
      return GoogleUser(email: account.email, idToken: token);
    } on GoogleSignInException catch (e) {
      // Android also reports a wrong SHA-1 or client ID as "canceled", so the
      // description is kept: it is the only clue to a setup mistake.
      final detail = e.description;
      throw AuthException(
        'Google sign-in did not complete.${detail == null || detail.isEmpty ? '' : ' ($detail)'}',
      );
    }
  }

  Future<void> signOut() async {
    await _init();
    await GoogleSignIn.instance.signOut();
  }
}
