import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// 音量键翻页桥：阅读页进入时挂上回调并通知原生拦截音量键，
/// 离开阅读页立刻关掉，其它页面音量键仍是正常调音量。
/// 约定：音量上 = 上一页，音量下 = 下一页。
class VolumePaging {
  VolumePaging._();

  static const MethodChannel _channel = MethodChannel(
    'com.danqing.novel_reader/volume_paging',
  );

  static VoidCallback? _onPrev;
  static VoidCallback? _onNext;
  static bool _handlerInstalled = false;
  static bool _enabled = false;

  static bool get _supported => !kIsWeb && Platform.isAndroid;

  /// 挂上翻页回调并让原生开始拦截音量键。
  static Future<void> enable({
    required VoidCallback onPrev,
    required VoidCallback onNext,
  }) async {
    if (!_supported) return;
    _onPrev = onPrev;
    _onNext = onNext;
    if (!_handlerInstalled) {
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'volumeKey') {
          final dir = call.arguments as String?;
          if (dir == 'up') {
            _onPrev?.call();
          } else if (dir == 'down') {
            _onNext?.call();
          }
        }
      });
      _handlerInstalled = true;
    }
    if (_enabled) return;
    _enabled = true;
    try {
      await _channel.invokeMethod('setEnabled', true);
    } catch (_) {}
  }

  /// 摘掉回调并恢复系统音量行为。
  static Future<void> disable() async {
    _onPrev = null;
    _onNext = null;
    if (!_supported || !_enabled) return;
    _enabled = false;
    try {
      await _channel.invokeMethod('setEnabled', false);
    } catch (_) {}
  }
}
