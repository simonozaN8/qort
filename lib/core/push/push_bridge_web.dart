import 'dart:convert';
import 'dart:js_interop';

// Įgyvendinta web/push/push.js.
@JS('qortPush.state')
external JSPromise<JSString> _state();
@JS('qortPush.subscribe')
external JSPromise<JSString?> _subscribe(JSString keyUrl);
@JS('qortPush.subscription')
external JSPromise<JSString?> _subscription();
@JS('qortPush.unsubscribe')
external JSPromise<JSAny?> _unsubscribe();

Map<String, dynamic>? _decode(JSString? s) =>
    s == null ? null : jsonDecode(s.toDart) as Map<String, dynamic>;

Future<String> state() async => (await _state().toDart).toDart;
Future<Map<String, dynamic>?> subscribe(String keyUrl) async =>
    _decode(await _subscribe(keyUrl.toJS).toDart);
Future<Map<String, dynamic>?> subscription() async =>
    _decode(await _subscription().toDart);
Future<void> unsubscribe() async => _unsubscribe().toDart;
