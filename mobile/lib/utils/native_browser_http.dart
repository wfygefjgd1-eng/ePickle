import 'dart:io';
import 'package:dio/dio.dart';
import 'package:pointycastle/export.dart'
    show CBCBlockCipher, AESEngine, ParametersWithIV, KeyParameter;
import 'package:webview_windows/webview_windows.dart';
import 'http_client.dart';
import 'request_scope.dart';
import 'dart:async';

import 'package:flutter/services.dart';

class NativeBrowserHttpResponse {
  const NativeBrowserHttpResponse({
    required this.statusCode,
    required this.body,
    required this.finalUrl,
    required this.cookies,
  });

  final int statusCode;
  final String body;
  final String finalUrl;
  final Map<String, String> cookies;
}

/// Native HTTP fallback (URLSession on iOS, HttpURLConnection on Android)
/// for sites that reject Dart HttpClient's TLS stack.
/// Keeps native redirect/cookie session used by subsequent fallback requests.
class NativeBrowserHttp {
  NativeBrowserHttp._();

  static const _channel = MethodChannel('epickle/browser_http');

  /// WKWebView renders are memory-heavy: bound concurrency with a small slot
  /// pool (FIFO) instead of a global mutex that silently dropped concurrent
  /// fallbacks for other feeds.
  static const _maxConcurrentRenders = 2;
  static int _activeRenders = 0;
  static final _renderWaiters = <Completer<bool>>[];

  static Future<bool> _acquireRenderSlot(Duration budget) async {
    if (_activeRenders < _maxConcurrentRenders) {
      _activeRenders++;
      return true;
    }
    final gate = Completer<bool>();
    _renderWaiters.add(gate);
    final timer = Timer(budget, () {
      if (_renderWaiters.remove(gate)) gate.complete(false);
    });
    try {
      return await gate.future;
    } finally {
      timer.cancel();
    }
  }

  static void _releaseRenderSlot() {
    if (_renderWaiters.isNotEmpty) {
      // Transfer the occupied slot directly, avoiding a race with a new caller.
      _renderWaiters.removeAt(0).complete(true);
    } else {
      _activeRenders--;
    }
  }

  static Future<NativeBrowserHttpResponse?> get(
    String url, {
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    try {
      if (Platform.isWindows) {
        return null; // render() supplies the browser fallback.
      }
      if (RequestScope.currentCancelled || timeout <= Duration.zero) {
        return null;
      }
      final raw = await _channel
          .invokeMapMethod<String, dynamic>('get', {
            'url': url,
            'headers': headers,
            'timeoutMs': timeout.inMilliseconds,
          })
          .timeout(timeout + const Duration(seconds: 2));
      if (raw == null || RequestScope.currentCancelled) return null;
      return _parse(url, raw);
    } on TimeoutException {
      return null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static Future<NativeBrowserHttpResponse?> _windowsPage(
    String url,
    Map<String, String> headers,
    Duration timeout,
  ) async {
    final browser = WebviewController();
    try {
      await browser.initialize().timeout(timeout);
      await browser.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      final agent = headers['User-Agent'] ?? headers['user-agent'];
      if (agent != null) await browser.setUserAgent(agent);
      final loaded = browser.loadingState.firstWhere(
        (state) => state == LoadingState.navigationCompleted,
      );
      await browser.loadUrl(url);
      await loaded.timeout(timeout);
      // Match WKWebView's post-navigation window for async player setup.
      await Future<void>.delayed(const Duration(milliseconds: 800));
      final page = await browser.executeScript(
        '[location.href, document.documentElement.outerHTML, document.cookie]',
      );
      if (page is! List || page.length != 3) return null;
      final cookies = <String, String>{};
      for (final pair in (page[2] as String).split(';')) {
        final i = pair.indexOf('=');
        if (i > 0) cookies[pair.substring(0, i).trim()] = pair.substring(i + 1);
      }
      return NativeBrowserHttpResponse(
        statusCode: 200,
        body: page[1],
        finalUrl: page[0],
        cookies: cookies,
      );
    } catch (_) {
      return null;
    } finally {
      unawaited(browser.dispose().catchError((Object _) {}));
    }
  }

  /// Uses the app's real WebView engine when a page needs JavaScript or a
  /// browser challenge before its final DOM becomes available.
  static Future<NativeBrowserHttpResponse?> render(
    String url, {
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    if (RequestScope.currentCancelled || timeout <= Duration.zero) return null;
    final watch = Stopwatch()..start();
    if (!await _acquireRenderSlot(timeout)) return null;
    try {
      final remaining = timeout - watch.elapsed;
      if (RequestScope.currentCancelled || remaining.inMilliseconds < 1) {
        return null;
      }
      if (Platform.isWindows) {
        return await _windowsPage(url, headers, timeout).timeout(timeout);
      }
      // Dart-side deadline on top of the native timeout: a wedged WKWebView
      // must never hold one of the two render slots forever. The late native
      // reply (if any) is dropped by the platform channel.
      final raw = await _channel
          .invokeMapMethod<String, dynamic>('renderGet', {
            'url': url,
            'headers': headers,
            'timeoutMs': remaining.inMilliseconds,
          })
          .timeout(remaining + const Duration(seconds: 2));
      if (raw == null || RequestScope.currentCancelled) return null;
      return _parse(url, raw);
    } on TimeoutException {
      return null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    } finally {
      _releaseRenderSlot();
    }
  }

  static Dio? _winBytesDio;

  /// Native GET returning raw binary bytes (URLSession), for image/CDN hosts
  /// that reject Dart HttpClient's TLS stack. Same cookie/session as `get`.
  /// When [aesKeyHex]/[aesIvHex] are given the native side decrypts the body
  /// (AES-128-CBC, no padding) before returning — used by HuangGuo media
  /// whose "images" are ciphertext until decrypted with the site's keys.
  static Future<Uint8List?> getBytes(
    String url, {
    required Map<String, String> headers,
    required Duration timeout,
    String? aesKeyHex,
    String? aesIvHex,
  }) async {
    if (Platform.isWindows) {
      if (RequestScope.currentCancelled || timeout <= Duration.zero) {
        return null;
      }
      final client = _winBytesDio ??= AppHttpClient.create();
      try {
        final response = await client
            .get<List<int>>(
              url,
              options: Options(
                headers: headers,
                responseType: ResponseType.bytes,
                sendTimeout: timeout,
                receiveTimeout: timeout,
              ),
            )
            .timeout(timeout);
        final data = Uint8List.fromList(response.data ?? const []);
        if (aesKeyHex == null || aesIvHex == null || data.isEmpty) return data;
        // Match the iOS loader's ASCII parameters and no-padding mode.
        final cipher = CBCBlockCipher(AESEngine())
          ..init(
            false,
            ParametersWithIV(
              KeyParameter(Uint8List.fromList(aesKeyHex.codeUnits)),
              Uint8List.fromList(aesIvHex.codeUnits),
            ),
          );
        if (data.length % cipher.blockSize != 0) return null;
        final output = Uint8List(data.length);
        for (int i = 0; i < data.length; i += cipher.blockSize) {
          cipher.processBlock(data, i, output, i);
        }
        return output;
      } catch (_) {
        return null;
      }
    }
    try {
      if (RequestScope.currentCancelled || timeout <= Duration.zero) {
        return null;
      }
      final raw = await _channel
          .invokeMethod<Uint8List>('getBytes', {
            'url': url,
            'headers': headers,
            'timeoutMs': timeout.inMilliseconds,
            if (aesKeyHex != null) 'aesKeyHex': aesKeyHex,
            if (aesIvHex != null) 'aesIvHex': aesIvHex,
          })
          .timeout(timeout + const Duration(seconds: 2));
      return RequestScope.currentCancelled ? null : raw;
    } on TimeoutException {
      return null;
    } on PlatformException {
      // Platform errors can contain signed URLs or request data.
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  static NativeBrowserHttpResponse _parse(
    String url,
    Map<String, dynamic> raw,
  ) {
    final cookieMap = <String, String>{};
    final cookies = raw['cookies'];
    if (cookies is Map) {
      for (final entry in cookies.entries) {
        cookieMap[entry.key.toString()] = entry.value.toString();
      }
    }
    return NativeBrowserHttpResponse(
      statusCode: raw['statusCode'] is num
          ? (raw['statusCode'] as num).toInt()
          : int.tryParse('${raw['statusCode']}') ?? 0,
      body: raw['body']?.toString() ?? '',
      finalUrl: raw['finalUrl']?.toString() ?? url,
      cookies: cookieMap,
    );
  }
}
