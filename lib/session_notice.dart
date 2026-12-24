import 'package:mvp/ws_client.dart';

/// Snackbar copy for a translation that stopped. English
/// only, and no "session": the listeners are not Korean speakers, and that word
/// tells them nothing.
const String kTranslationEndedMessage =
    'Translation has ended. Tap Start to begin again.';
const String kConnectionLostMessage =
    'Connection lost. Tap Start to try again.';

/// Picks the snackbar text for WsClient's onPermanentFailure error.
String permanentFailureMessage(Object error) =>
    error is WsSessionOver ? kTranslationEndedMessage : kConnectionLostMessage;
