// Remote screens: how many keys a screen's views took, for its connection
// log when the session ends. Numbers only, never which keys.

/// How many keys a screen's keyboard took, for its connection log when the
/// session ends: numbers only, never which keys. Shared by the views of the
/// session.
class ScreenKeyCounts {
  /// Key presses that reached the picture.
  int pressed = 0;

  /// Of those, the ones with no character and no named key (nothing to send).
  int unsendable = 0;

  /// Key presses sent to the remote.
  int sent = 0;

  /// Characters typed on the remote from this computer's text input (an
  /// input method's, text suggestions', injected Unicode), not from keys.
  int typedAsText = 0;

  bool get any => pressed > 0 || typedAsText > 0;

  /// The connection log's line.
  String get line => 'screen: Keys: $pressed pressed on the picture, $unsendable with no character or key to send, '
      '$sent sent; $typedAsText characters typed from text input';
}
