import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:zestssh/services/sign_in_code.dart';

/// Signs [idToken] in at the stand-in server [base] the way this app does
/// since the server's cut-over (30 November 2026): the browser's sign-in
/// carries the link's challenge and gets a one-time code, which the app
/// trades with its verifier for the session (`/auth/session/redeem`). A
/// sign-in without a challenge is answered 426 app-update-required from that
/// day. [extra]: more of what the sign-in sends.
///
/// Answers the server's last response: the sign-in's own when it refused
/// (its status and body as they were), else the redeem's, whose body has the
/// `session_token` and the `user` as the sign-in used to answer.
Future<http.Response> contractSignIn(http.Client client, String base, String idToken,
    {Map<String, Object?> extra = const {}}) async {
  final code = SignInCode.make();
  final signIn = await client.post(Uri.parse('$base/auth/session'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'id_token': idToken, 'challenge': code.challenge, ...extra}));
  if (signIn.statusCode != 200) return signIn;
  final got = (jsonDecode(signIn.body) as Map<String, dynamic>)['code'] as String;
  return client.post(Uri.parse('$base/auth/session/redeem'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'code': got, 'verifier': code.verifier}));
}
