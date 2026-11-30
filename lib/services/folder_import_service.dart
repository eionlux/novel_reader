import 'dart:io';

import 'package:flutter/services.dart';

/// 安卓「从本地文件夹导入」：系统目录授权 + 原生递归扫描。
/// 桌面端仍走 file_selector 的 getDirectoryPath，不需要这个服务。
class FolderImportService {
  static const MethodChannel _channel = MethodChannel(
    'com.danqing.novel_reader/folder_import',
  );

  /// 弹出系统目录选择器，返回 SAF 树 URI；用户取消返回 null
  static Future<String?> pickFolder() {
    return _channel.invokeMethod<String>('pickFolder');
  }

  /// 递归扫描整棵目录，把支持的电子书复制到缓存，返回本地路径
  static Future<FolderScanResult> scan(String treeUri) async {
    final raw = await _channel.invokeMethod<Map<dynamic, dynamic>>(
      'scanFolder',
      {'uri': treeUri},
    );
    final paths = <String>[];
    final list = raw?['paths'];
    if (list is List) {
      for (final item in list) {
        if (item is String && item.isNotEmpty) paths.add(item);
      }
    }
    final matched = raw?['matched'];
    return FolderScanResult(
      paths: paths,
      matched: matched is int ? matched : paths.length,
    );
  }

  /// 导入完成后清掉本次的缓存副本
  static Future<void> cleanup(Iterable<String> paths) async {
    if (paths.isEmpty) return;
    try {
      final first = File(paths.first);
      final dir = first.parent;
      if (dir.path.contains('folder_import')) {
        await dir.delete(recursive: true);
      }
    } catch (_) {
      // 清缓存失败不影响书库
    }
  }
}

class FolderScanResult {
  const FolderScanResult({required this.paths, required this.matched});

  /// 已复制到本地的文件路径
  final List<String> paths;

  /// 目录里命中的电子书总数（可能有个别读取失败）
  final int matched;
}
