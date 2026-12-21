import 'dart:async';

import 'package:flutter/material.dart';

import '../services/app_settings.dart';
import '../services/cloud_account_service.dart';
import '../services/library_service.dart';
import '../services/nutstore_service.dart';
import '../services/reader_settings.dart';
import 'app_theme.dart';
import 'glass/glass_probe.dart';
import 'reader_sheets.dart';
import 'strings.dart';

/// 设置：账户、通用设置、阅读偏好、云同步（坚果云 WebDAV）
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final LibraryService _lib = LibraryService.instance;
  final AppSettings _settings = AppSettings.instance;
  final NutstoreService _drive = NutstoreService.instance;
  final CloudAccountService _cloud = CloudAccountService.instance;
  ReaderSettings _readerSettings = ReaderSettings();

  /// 当前展开的二级分类；null 表示停留在一级菜单。
  String? _section;

  @override
  void initState() {
    super.initState();
    _settings.addListener(_onChanged);
    _drive.addListener(_onChanged);
    _cloud.addListener(_onChanged);
    unawaited(_loadReaderSettings());
  }

  Future<void> _loadReaderSettings() async {
    final settings = await ReaderSettings.load();
    if (mounted) setState(() => _readerSettings = settings);
  }

  Future<void> _saveReaderSettings(ReaderSettings next) async {
    if (mounted) setState(() => _readerSettings = next);
    await next.save();
  }

  Future<void> _openReaderSettings() async {
    final settings = await ReaderSettings.load();
    if (!mounted) return;
    setState(() => _readerSettings = settings);
    await showReaderSettingsSheet(
      context,
      initial: settings,
      onChanged: (next) {
        _readerSettings = next;
        unawaited(next.save());
      },
    );
    if (mounted) setState(() {});
  }

  Future<void> _pickReaderFlipStyle() async {
    final value = await _pickOption(L.t('翻页动画'), {
      for (final f in readerFlipStyles) f.id: f.name,
    }, _readerSettings.flipStyle);
    if (value != null) {
      await _saveReaderSettings(_readerSettings.copyWith(flipStyle: value));
    }
  }

  Future<void> _pickReaderTapZone() async {
    final value = await _pickOption(L.t('点击翻页'), {
      'leftPrev': '左侧上一页 / 右侧下一页',
      'rightPrev': '右侧上一页 / 左侧下一页',
    }, _readerSettings.tapZone);
    if (value != null) {
      await _saveReaderSettings(_readerSettings.copyWith(tapZone: value));
    }
  }

  Future<void> _resetReaderSettings() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('恢复默认阅读设置', style: TextStyle(fontSize: 16)),
        content: Text('阅读主题、字号、行距、翻页方式和阅读界面选项都会恢复默认，不会影响书库与阅读进度。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(L.t('取消')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.accent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('恢复'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _saveReaderSettings(ReaderSettings());
    _snack('阅读设置已恢复默认');
  }

  @override
  void dispose() {
    _settings.removeListener(_onChanged);
    _drive.removeListener(_onChanged);
    _cloud.removeListener(_onChanged);
    super.dispose();
  }

  void _onChanged() {
    if (mounted) setState(() {});
  }

  void _snack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..clearSnackBars()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          duration: Duration(milliseconds: 2000),
        ),
      );
  }

  /// 换机后 Dock 玻璃里的图标若是上下颠倒，多半是这台设备的 GPU 采样方向和
  /// 自动探针的判断不一致；长按版本行可以手工指定，选完立即生效。
  Future<void> _showGlassDirection() async {
    const options = [
      (bits: 0, label: '正常', hint: '图标文字正立'),
      (bits: 2, label: '上下颠倒', hint: '图标文字倒置，最常见'),
      (bits: 1, label: '左右镜像', hint: '图标文字左右反了'),
      (bits: 3, label: '双向镜像', hint: '左右和上下都反'),
    ];
    final picked = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('玻璃折射方向'),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text(
              'Dock 玻璃罩住的图标和文字如果方向不对，在这里手动选一项。',
              style: TextStyle(fontSize: 12.5, color: AppTheme.secondaryText),
            ),
          ),
          for (final option in options)
            SimpleDialogOption(
              onPressed: () => Navigator.of(ctx).pop(option.bits),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        option.label,
                        style: const TextStyle(fontSize: 15),
                      ),
                    ),
                    Text(
                      option.hint,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: AppTheme.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    GlassProbe.apply(picked);
    AppSettings.instance.glassFlip = picked;
    await AppSettings.instance.save();
    if (mounted) {
      setState(() {});
      _snack('已设为「${options.firstWhere((o) => o.bits == picked).label}」，返回首页查看');
    }
  }

  Future<void> _pickOrientation() async {
    final value = await _pickOption(L.t('屏幕方向'), {
      'system': L.t('跟随系统'),
      'portrait': L.t('竖屏'),
      'landscape': L.t('横屏'),
    }, _settings.orientation);
    if (value != null) await _settings.setOrientation(value);
  }

  Future<void> _pickLanguage() async {
    final value = await _pickOption(L.t('语言'), {
      'zh': L.t('中文'),
      'en': L.t('英文'),
    }, _settings.language);
    if (value != null) await _settings.setLanguage(value);
  }

  Future<String?> _pickOption(
    String title,
    Map<String, String> options,
    String current,
  ) {
    return showModalBottomSheet<String>(
      context: context,
      backgroundColor: AppTheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 16, 20, 6),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: AppTheme.primaryText,
                  ),
                ),
              ),
            ),
            for (final entry in options.entries)
              ListTile(
                dense: true,
                title: Text(
                  entry.value,
                  style: TextStyle(fontSize: 14, color: AppTheme.primaryText),
                ),
                trailing: entry.key == current
                    ? Icon(Icons.check, size: 19, color: AppTheme.accent)
                    : null,
                onTap: () => Navigator.of(ctx).pop(entry.key),
              ),
            SizedBox(height: 6),
          ],
        ),
      ),
    );
  }

  Future<void> _cleanInvalid() async {
    final count = await _lib.cleanupInvalid();
    _snack(count == 0 ? '没有发现无效图书' : '已清理 $count 本无效图书（文件已不存在）');
  }

  Future<void> _cleanDuplicates() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text(L.t('清理重复图书'), style: TextStyle(fontSize: 16)),
        content: Text(
          '同书名、同大小的重复书籍会只保留一本（优先保留在书架、阅读进度更深的那本），其余从索引移除，原始文件不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(L.t('取消')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.accent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text(L.t('确定')),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final count = await _lib.cleanupDuplicates();
    _snack(count == 0 ? '没有发现重复图书' : '已清理 $count 本重复图书');
  }

  /// 坚果云连接：邮箱 + 应用密码 + 同步目录。
  Future<void> _connectNutstore() async {
    final email = TextEditingController(text: _drive.accountLabel);
    final password = TextEditingController(text: _drive.credentialPassword);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('连接坚果云', style: TextStyle(fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '在坚果云网页版「账户信息 → 安全选项 → 添加应用密码」生成一个专用密码，'
              '填到这里即可。登录密码不能用于 WebDAV。',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.5,
                color: AppTheme.secondaryText,
              ),
            ),
            SizedBox(height: 14),
            TextField(
              controller: email,
              keyboardType: TextInputType.emailAddress,
              decoration: InputDecoration(labelText: '坚果云账号（邮箱）'),
            ),
            SizedBox(height: 8),
            TextField(
              controller: password,
              obscureText: true,
              decoration: InputDecoration(labelText: '应用密码'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(L.t('取消')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.accent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('连接'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      email.dispose();
      password.dispose();
      return;
    }
    final error = await _drive.connect(
      email: email.text,
      password: password.text,
    );
    email.dispose();
    password.dispose();
    if (!mounted) return;
    if (error != null) {
      _snack(error);
      return;
    }
    await _afterMounted();
  }

  /// 本机已经存了账号和应用密码，直接重连，不再弹输入框。
  Future<void> _retrySavedNutstore() async {
    final error = await _drive.connect(
      email: _drive.credentialEmail,
      password: _drive.credentialPassword,
    );
    if (!mounted) return;
    if (error != null) {
      _snack(error);
      return;
    }
    await _afterMounted();
  }

  Future<void> _afterMounted() async {
    // 用户挂载后就是要“自动同步到首页书籍”，这里把自动同步一并打开。
    if (!_settings.autoSync) {
      _settings.autoSync = true;
      await _settings.save();
    }
    if (!mounted) return;
    _snack('已挂载坚果云，正在同步书库');
    await _drive.syncNow();
    if (!mounted) return;
    _snack(_drive.lastError ?? '同步完成，书库已更新');
  }

  Future<void> _unmountDrive() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('断开坚果云', style: TextStyle(fontSize: 16)),
        content: Text(
          '断开后本机书库与阅读进度保留；坚果云里的书籍、封面和 index.json 都不会删除，随时可以重新填写账号挂载。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(L.t('取消')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('断开'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _drive.unmount();
    if (!mounted) return;
    _snack('已断开坚果云，云端的文件没有删除');
  }

  Future<void> _syncDriveNow() async {
    if (!_drive.connected) {
      _snack(L.t('需要先在设置里连接坚果云'));
      return;
    }
    final block = _cloud.cloudBlockReason;
    if (block != null) {
      _snack(block);
      return;
    }
    await _drive.syncNow();
    if (!mounted) return;
    _snack(_drive.lastError ?? '同步完成，书库已更新');
  }

  @override
  Widget build(BuildContext context) {
    final section = _section;
    return Scaffold(
      backgroundColor: AppTheme.canvas,
      appBar: AppBar(
        titleSpacing: section == null ? 22 : 0,
        leading: section == null
            ? null
            : BackButton(onPressed: () => setState(() => _section = null)),
        title: Text(
          section == null ? L.t('设置') : _sectionTitle(section),
          style: TextStyle(
            fontSize: 19,
            fontWeight: FontWeight.w700,
            color: AppTheme.primaryText,
          ),
        ),
      ),
      body: section == null ? _firstLevel() : _sectionBody(section),
    );
  }

  String _sectionTitle(String section) => switch (section) {
    'account' => L.t('账号与会员'),
    'general' => L.t('通用设置'),
    'reading' => L.t('阅读设置'),
    'appearance' => L.t('外观'),
    _ => L.t('设置'),
  };

  /// 一级菜单：只列分类，点进去才显示该分类下的具体设置。
  Widget _firstLevel() {
    return ListView(
      padding: EdgeInsets.fromLTRB(22, 8, 22, 112),
      children: [
        _groupCard([
          _sectionTile(
            Icons.person_outline,
            L.t('账号与会员'),
            '登录、会员与云同步权益',
            'account',
          ),
          _divider(),
          _sectionTile(
            Icons.tune,
            L.t('通用设置'),
            '方向、语言、清理、字体排版与坚果云',
            'general',
          ),
          _divider(),
          _sectionTile(
            Icons.menu_book_outlined,
            L.t('阅读设置'),
            '阅读主题、翻页与界面选项',
            'reading',
          ),
          _divider(),
          _sectionTile(
            Icons.palette_outlined,
            L.t('外观'),
            '软件配色方案',
            'appearance',
          ),
        ]),
      ],
    );
  }

  Widget _sectionTile(
    IconData icon,
    String title,
    String subtitle,
    String section,
  ) {
    return ListTile(
      contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      leading: Icon(
        icon,
        size: 22,
        color: AppTheme.primaryText.withValues(alpha: 0.7),
      ),
      title: Text(
        title,
        style: TextStyle(fontSize: 15, color: AppTheme.primaryText),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(fontSize: 11.5, color: AppTheme.secondaryText),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: Icon(
        Icons.chevron_right,
        size: 20,
        color: AppTheme.secondaryText,
      ),
      onTap: () => setState(() => _section = section),
    );
  }

  /// 二级菜单：某个分类下的全部设置项。
  Widget _sectionBody(String section) {
    final List<Widget> children;
    switch (section) {
      case 'account':
        children = [_cloudAccountCard()];
      case 'general':
        children = [
          _groupCard([
            _valueTile(
              icon: Icons.screen_rotation_outlined,
              title: L.t('屏幕方向'),
              value: _settings.orientation == 'system'
                  ? L.t('跟随系统')
                  : _settings.orientation == 'portrait'
                  ? L.t('竖屏')
                  : L.t('横屏'),
              onTap: _pickOrientation,
            ),
            _divider(),
            _valueTile(
              icon: Icons.language_outlined,
              title: L.t('语言'),
              value: _settings.isEnglish ? 'English' : '中文',
              onTap: _pickLanguage,
            ),
            _divider(),
            _tile(
              icon: Icons.auto_delete_outlined,
              title: L.t('清理无效图书'),
              subtitle: '移除文件已不存在的记录',
              onTap: _cleanInvalid,
            ),
            _divider(),
            _tile(
              icon: Icons.content_copy_outlined,
              title: L.t('清理重复图书'),
              subtitle: '同书名同大小只保留一本',
              onTap: _cleanDuplicates,
            ),
            _divider(),
            _tile(
              icon: Icons.text_fields_outlined,
              title: L.t('字体与排版'),
              subtitle: '主题、字体、字号、行距、边距',
              onTap: _openReaderSettings,
            ),
            _divider(),
            _driveCard(),
            _divider(),
            _tile(
              icon: Icons.info_outline,
              title: L.t('WeBook'),
              subtitle:
                  'v1.15.0 · 双端阅读器 · 账号 + 会员 · 坚果云 WebDAV 同步 · 阅读进度跨设备同步',
              onTap: null,
              // 长按：换机后玻璃折射方向不对时的兜底开关。
              onLongPress: _showGlassDirection,
            ),
          ]),
        ];
      case 'reading':
        children = [
          _groupCard([
            _readerThemeBlock(),
            _divider(),
            _valueTile(
              icon: Icons.animation_outlined,
              title: L.t('翻页动画'),
              value: flipStyleName(_readerSettings.flipStyle),
              onTap: _pickReaderFlipStyle,
            ),
            _divider(),
            _valueTile(
              icon: Icons.touch_app_outlined,
              title: L.t('点击翻页'),
              value: _readerSettings.tapZone == 'rightPrev' ? '右翻左进' : '左翻右进',
              onTap: _pickReaderTapZone,
            ),
            _divider(),
            _readerSwitchTile(
              icon: Icons.view_agenda_outlined,
              title: L.t('底部阅读状态栏'),
              subtitle: '显示时间、电量、书名和进度',
              value: _readerSettings.showStatusBar,
              onChanged: (v) => _saveReaderSettings(
                _readerSettings.copyWith(showStatusBar: v),
              ),
            ),
            _divider(),
            _readerSwitchTile(
              icon: Icons.format_align_justify,
              title: L.t('正文两端对齐'),
              subtitle: '让段落左右两侧更整齐',
              value: _readerSettings.textAlign == 'justify',
              onChanged: (v) => _saveReaderSettings(
                _readerSettings.copyWith(textAlign: v ? 'justify' : 'left'),
              ),
            ),
            _divider(),
            _tile(
              icon: Icons.restart_alt,
              title: L.t('恢复默认阅读设置'),
              subtitle: '主题、字号、翻页方式和阅读界面复位',
              onTap: _resetReaderSettings,
            ),
          ]),
        ];
      case 'appearance':
        children = [_themeCard()];
      default:
        children = const [];
    }
    return ListView(
      padding: EdgeInsets.fromLTRB(22, 8, 22, 112),
      children: children,
    );
  }

  Widget _readerThemeBlock() {
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.menu_book_outlined,
                size: 22,
                color: AppTheme.primaryText.withValues(alpha: 0.7),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      L.t('阅读主题'),
                      style: TextStyle(
                        fontSize: 14.5,
                        color: AppTheme.primaryText,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text(
                      '只改变阅读页的背景，不跟随软件配色',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppTheme.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: 12),
          for (final group in readerSkinGroups) ...[
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 7),
              child: Row(
                children: [
                  Container(
                    width: 2.5,
                    height: 13,
                    decoration: BoxDecoration(
                      color: AppTheme.accent.withValues(alpha: 0.75),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  SizedBox(width: 7),
                  Text(
                    group.name,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: AppTheme.primaryText.withValues(alpha: 0.9),
                    ),
                  ),
                  SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      group.description,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: AppTheme.secondaryText.withValues(alpha: 0.7),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final skin in skinsInGroup(group.id))
                  _readerSkinChoice(skin),
              ],
            ),
            SizedBox(height: 10),
          ],
        ],
      ),
    );
  }

  Widget _readerSkinChoice(ReaderSkin skin) {
    final selected = _readerSettings.skinId == skin.id;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: () =>
            _saveReaderSettings(_readerSettings.copyWith(skinId: skin.id)),
        child: AnimatedContainer(
          duration: Duration(milliseconds: 170),
          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: skin.background,
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected ? AppTheme.accent : AppTheme.divider,
              width: selected ? 1.5 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: skin.accent,
                  shape: BoxShape.circle,
                ),
              ),
              SizedBox(width: 6),
              Text(
                skin.name,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                  color: skin.foreground,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _readerSwitchTile({
    required IconData icon,
    required String title,
    required String subtitle,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    return Padding(
      padding: EdgeInsets.fromLTRB(14, 8, 10, 8),
      child: Row(
        children: [
          Icon(
            icon,
            size: 22,
            color: AppTheme.primaryText.withValues(alpha: 0.7),
          ),
          SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(fontSize: 14.5, color: AppTheme.primaryText),
                ),
                SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 11, color: AppTheme.secondaryText),
                ),
              ],
            ),
          ),
          Switch(
            value: value,
            onChanged: onChanged,
            activeThumbColor: AppTheme.accent,
            activeTrackColor: AppTheme.accent.withValues(alpha: 0.28),
            inactiveThumbColor: AppTheme.secondaryText,
            inactiveTrackColor: AppTheme.divider.withValues(alpha: 0.6),
          ),
        ],
      ),
    );
  }

  Widget _groupCard(List<Widget> children) {
    return Container(
      padding: EdgeInsets.symmetric(vertical: 4),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.divider.withValues(alpha: 0.6)),
      ),
      child: Material(
        color: Colors.transparent,
        child: Column(children: children),
      ),
    );
  }

  Widget _divider() {
    return Divider(
      height: 1,
      indent: 16,
      endIndent: 16,
      color: AppTheme.divider.withValues(alpha: 0.7),
    );
  }

  Widget _themeCard() {
    return Container(
      padding: EdgeInsets.fromLTRB(16, 14, 16, 16),
      decoration: BoxDecoration(
        color: AppTheme.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.divider.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.palette_outlined,
                size: 22,
                color: AppTheme.primaryText.withValues(alpha: 0.7),
              ),
              SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      L.t('配色方案'),
                      style: TextStyle(
                        fontSize: 14.5,
                        color: AppTheme.primaryText,
                      ),
                    ),
                    SizedBox(height: 3),
                    Text(
                      '只改变软件界面，阅读页内的工具与排版不受影响',
                      style: TextStyle(
                        fontSize: 11,
                        color: AppTheme.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _paletteChoice(AppPalette.mono, L.t('黑白'), [
                  Color(0xFF141416),
                  Color(0xFFF4F4F4),
                  Color(0xFFFFFFFF),
                ]),
              ),
              SizedBox(width: 10),
              Expanded(
                child: _paletteChoice(AppPalette.night, L.t('夜间'), [
                  Color(0xFF0F1113),
                  Color(0xFF1B1E21),
                  Color(0xFFC9A86A),
                ]),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _paletteChoice(
    AppPalette palette,
    String label,
    List<Color> swatches,
  ) {
    final selected = AppTheme.palette == palette;
    return GestureDetector(
      onTap: () async {
        AppTheme.palette = palette;
        await _settings.setPalette(palette.name);
        if (mounted) setState(() {});
      },
      child: AnimatedContainer(
        duration: Duration(milliseconds: 180),
        padding: EdgeInsets.symmetric(vertical: 10, horizontal: 8),
        decoration: BoxDecoration(
          color: selected
              ? AppTheme.accent.withValues(alpha: 0.08)
              : AppTheme.subtleCanvas,
          borderRadius: BorderRadius.circular(11),
          border: Border.all(
            color: selected ? AppTheme.accent : AppTheme.divider,
            width: selected ? 1.4 : 1,
          ),
        ),
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var i = 0; i < swatches.length; i++) ...[
                  if (i > 0) SizedBox(width: 4),
                  Container(
                    width: 14,
                    height: 14,
                    decoration: BoxDecoration(
                      color: swatches[i],
                      shape: BoxShape.circle,
                      border: Border.all(color: AppTheme.divider, width: 0.6),
                    ),
                  ),
                ],
              ],
            ),
            SizedBox(height: 7),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                color: selected ? AppTheme.accent : AppTheme.primaryText,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _cloudAccountCard() {
    final configured = _cloud.configured;
    final ready = _cloud.ready;
    final signed = _cloud.signedIn;
    final member = _cloud.isMember;
    final statusText = !configured
        ? '服务不可用'
        : !ready
        ? '连接失败'
        : !signed
        ? '未登录'
        : member
        ? '会员'
        : '未开通会员';
    final statusColor = member ? Colors.green.shade700 : AppTheme.secondaryText;
    final description = (!configured || !ready)
        ? '登录服务暂时不可用，请稍后重试。'
        : !signed
        ? '登录后激活会员，即可使用坚果云备份、同步书库与阅读进度。'
        : '账号：${_cloud.email}\n会员：${_cloud.membershipLabel}'
              '${_cloud.checkedAtText.isEmpty ? '' : '（校验于 ${_cloud.checkedAtText}）'}'
              '${member ? '' : '\n使用会员卡密激活后，可刷新状态启用云同步。'}'
              '${_cloud.lastError == null ? '' : '\n${_cloud.lastError}'}';
    return Container(
      padding: EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.subtleCanvas,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                radius: 26,
                backgroundColor: AppTheme.accent.withValues(
                  alpha: member ? 0.14 : 0.07,
                ),
                child: Icon(
                  member
                      ? Icons.workspace_premium_outlined
                      : Icons.person_outline,
                  size: 28,
                  color: AppTheme.accent,
                ),
              ),
              SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'WeBook 账号',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.w600,
                              color: AppTheme.primaryText,
                            ),
                          ),
                        ),
                        Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            statusText,
                            style: TextStyle(
                              fontSize: 10.5,
                              color: statusColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                    SizedBox(height: 5),
                    Text(
                      description,
                      style: TextStyle(
                        fontSize: 11.5,
                        height: 1.5,
                        color: AppTheme.secondaryText,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!signed)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent,
                  ),
                  onPressed: !_cloud.ready || _cloud.busy
                      ? null
                      : _cloudAuthSheet,
                  icon: Icon(Icons.login, size: 16),
                  label: Text('登录 / 注册'),
                )
              else ...[
                if (member && !_cloud.isPermanentMember)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: AppTheme.accent,
                    ),
                    onPressed: _cloud.busy ? null : _activateMembershipCard,
                    icon: Icon(Icons.credit_card_outlined, size: 16),
                    label: Text('续期卡密'),
                  )
                else if (!member)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: AppTheme.accent,
                    ),
                    onPressed: _cloud.busy ? null : _activateMembershipCard,
                    icon: Icon(Icons.credit_card_outlined, size: 16),
                    label: Text('激活会员卡'),
                  ),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.accent,
                  ),
                  onPressed: _cloud.busy
                      ? null
                      : () async {
                          await _cloud.refreshMembership();
                          if (!mounted) return;
                          _snack(
                            _cloud.lastError ??
                                '会员状态已更新：${_cloud.membershipLabel}',
                          );
                        },
                  child: Text('刷新状态'),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                  ),
                  onPressed: _cloud.busy ? null : _cloudLogout,
                  child: Text('退出登录'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _activateMembershipCard() async {
    final cardCode = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('会员卡密', style: TextStyle(fontSize: 16)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '输入会员卡密激活或续期。有效期会接在当前会员到期时间之后。',
              style: TextStyle(
                fontSize: 11.5,
                height: 1.5,
                color: AppTheme.secondaryText,
              ),
            ),
            SizedBox(height: 14),
            TextField(
              controller: cardCode,
              textCapitalization: TextCapitalization.characters,
              autocorrect: false,
              decoration: InputDecoration(
                labelText: '会员卡密',
                hintText: 'WB-XXXXXXXXXXXXXXXXXXXX',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(L.t('取消')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.accent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('激活'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      cardCode.dispose();
      return;
    }

    final value = cardCode.text;
    cardCode.dispose();
    final error = await _cloud.redeemMembershipCard(value);
    if (!mounted) return;
    _snack(error ?? '卡密激活成功：${_cloud.membershipLabel}');
    if (error == null && _drive.connected && _settings.autoSync) {
      unawaited(_drive.syncNow());
    }
  }

  Future<void> _cloudAuthSheet() async {
    final email = TextEditingController();
    final password = TextEditingController();
    var signUp = false;
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppTheme.surface,
          title: Text('WeBook 账号', style: TextStyle(fontSize: 16)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                signUp
                    ? '注册新账号。项目关闭邮箱确认后，注册即登录；否则需要先到邮箱点确认链接。'
                    : '登录后输入会员卡密，即可激活坚果云同步权益。',
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.5,
                  color: AppTheme.secondaryText,
                ),
              ),
              SizedBox(height: 14),
              TextField(
                controller: email,
                keyboardType: TextInputType.emailAddress,
                decoration: InputDecoration(labelText: '邮箱'),
              ),
              SizedBox(height: 8),
              TextField(
                controller: password,
                obscureText: true,
                decoration: InputDecoration(labelText: '密码（至少 6 位）'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(null),
              child: Text(L.t('取消')),
            ),
            TextButton(
              onPressed: () => setDialogState(() => signUp = !signUp),
              child: Text(signUp ? '改用登录' : '没有账号？注册'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: AppTheme.accent),
              onPressed: () =>
                  Navigator.of(ctx).pop(signUp ? 'signUp' : 'signIn'),
              child: Text(signUp ? '注册' : '登录'),
            ),
          ],
        ),
      ),
    );
    if (action == null) {
      email.dispose();
      password.dispose();
      return;
    }
    final mail = email.text.trim();
    final pwd = password.text;
    email.dispose();
    password.dispose();
    if (!mounted) return;
    final error = action == 'signUp'
        ? await _cloud.signUp(mail, pwd)
        : await _cloud.signIn(mail, pwd);
    if (!mounted) return;
    if (error != null) {
      _snack(error);
      return;
    }
    _snack(
      action == 'signUp' ? '注册成功，已登录：${_cloud.email}' : '登录成功：${_cloud.email}',
    );
    if (_cloud.isMember && _drive.connected && _settings.autoSync) {
      unawaited(_drive.syncNow());
    }
  }

  Future<void> _cloudLogout() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppTheme.surface,
        title: Text('退出 WeBook 账号', style: TextStyle(fontSize: 16)),
        content: Text(
          '退出后会员权益保留在云端；本机坚果云挂载配置与书库不会删除，但云同步会暂停，重新登录会员后恢复。',
          style: TextStyle(fontSize: 12.5, height: 1.5),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: Text(L.t('取消')),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppTheme.accent),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: Text('退出'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await _cloud.signOut();
    if (mounted) _snack('已退出 WeBook 账号，云同步已暂停');
  }

  Widget _driveCard() {
    final connected = _drive.connected;
    final saved = _drive.hasCredentials;
    final busy = _drive.syncing;
    final block = _cloud.cloudBlockReason;
    final statusColor = block != null
        ? Colors.orange.shade800
        : connected
        ? (busy ? Colors.orange.shade800 : Colors.green.shade700)
        : saved
        ? Colors.orange.shade800
        : AppTheme.secondaryText;
    final statusText = !_cloud.configured || !_cloud.ready
        ? '服务不可用'
        : !_cloud.signedIn
        ? '需要登录'
        : !_cloud.isMember
        ? '会员暂停'
        : connected
        ? (busy ? '同步中' : '已连接')
        : saved
        ? (_drive.temporarilyBlocked ? '等待重连' : '待连接')
        : '未连接';
    final lastSync = _drive.lastSyncAt;
    final lastSyncText = lastSync == null
        ? '尚未同步'
        : '${lastSync.month}-${lastSync.day} '
              '${lastSync.hour.toString().padLeft(2, '0')}:'
              '${lastSync.minute.toString().padLeft(2, '0')}';
    return Container(
      padding: EdgeInsets.fromLTRB(16, 14, 16, 14),
      color: Colors.transparent,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.cloud_outlined, size: 22, color: AppTheme.accent),
              SizedBox(width: 10),
              Text(
                '坚果云网盘',
                style: TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primaryText,
                ),
              ),
              SizedBox(width: 8),
              Container(
                padding: EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  statusText,
                  style: TextStyle(fontSize: 10.5, color: statusColor),
                ),
              ),
            ],
          ),
          SizedBox(height: 8),
          Text(
            !connected
                ? (saved
                      ? '账号：${_drive.credentialEmail}\n'
                            '账号和应用密码已保存在本机，不用重新输入。'
                            '${_drive.temporarilyBlocked ? "坚果云正在限流，App 会稍后自动重连。" : "点「重新连接」即可恢复同步。"}'
                            '${_drive.lastError == null ? '' : '\n注意：${_drive.lastError}'}'
                      : '坚果云免费账户也有 1GB 空间，支持 WebDAV。填邮箱和「应用密码」即可挂载，不需要任何服务器：'
                            '书籍放 books、封面放 covers、书架索引 index.json 都存在同步目录里。')
                : '账号：${_drive.accountLabel}\n同步目录：${_drive.displayPath}\n'
                      '书籍 books · 封面 covers · 索引 index.json · 上次同步 $lastSyncText'
                      '${_drive.lastError == null ? '' : '\n注意：${_drive.lastError}'}',
            style: TextStyle(
              fontSize: 11.5,
              height: 1.55,
              color: AppTheme.secondaryText,
            ),
          ),
          if (block != null) ...[
            SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Text(
                '$block。开通会员后会自动恢复同步，本地书库与云端文件都不会受影响。',
                style: TextStyle(
                  fontSize: 11,
                  height: 1.5,
                  color: Colors.orange.shade900,
                ),
              ),
            ),
          ],
          SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (!connected && saved) ...[
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent,
                  ),
                  onPressed: (busy || block != null) ? null : _retrySavedNutstore,
                  icon: Icon(Icons.refresh, size: 16),
                  label: Text('重新连接'),
                ),
                TextButton(
                  onPressed: busy ? null : _connectNutstore,
                  child: Text('重新填写'),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                  ),
                  onPressed: busy ? null : _unmountDrive,
                  child: Text('断开连接'),
                ),
              ] else if (!connected)
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    backgroundColor: AppTheme.accent,
                  ),
                  onPressed: (busy || block != null) ? null : _connectNutstore,
                  icon: Icon(Icons.login, size: 16),
                  label: Text('连接坚果云'),
                )
              else ...[
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: AppTheme.accent,
                  ),
                  onPressed: (busy || block != null) ? null : _syncDriveNow,
                  icon: busy
                      ? SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: AppTheme.accent,
                          ),
                        )
                      : Icon(Icons.sync, size: 16),
                  label: Text('立即同步'),
                ),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                  ),
                  onPressed: busy ? null : _unmountDrive,
                  child: Text('断开连接'),
                ),
              ],
            ],
          ),
          Material(
            color: Colors.transparent,
            child: SwitchListTile(
              contentPadding: EdgeInsets.zero,
              activeThumbColor: AppTheme.accent,
              dense: true,
              title: Text(
                L.t('自动同步'),
                style: TextStyle(fontSize: 13, color: AppTheme.primaryText),
              ),
              subtitle: Text(
                '开启后：启动时拉取云端索引，本地增删与阅读进度自动写回 index.json；云端书籍打开时按需下载',
                style: TextStyle(fontSize: 10.5, color: AppTheme.secondaryText),
              ),
              value: _settings.autoSync,
              onChanged: block != null
                  ? null
                  : (v) async {
                      _settings.autoSync = v;
                      await _settings.save();
                    },
            ),
          ),
        ],
      ),
    );
  }

  Widget _tile({
    required IconData icon,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
    VoidCallback? onLongPress,
  }) {
    return ListTile(
      onLongPress: onLongPress,
      contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      leading: Icon(
        icon,
        size: 22,
        color: AppTheme.primaryText.withValues(alpha: 0.7),
      ),
      title: Text(
        title,
        style: TextStyle(fontSize: 14.5, color: AppTheme.primaryText),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(fontSize: 11.5, color: AppTheme.secondaryText),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      trailing: onTap == null
          ? null
          : Icon(Icons.chevron_right, size: 20, color: AppTheme.secondaryText),
      onTap: onTap,
    );
  }

  Widget _valueTile({
    required IconData icon,
    required String title,
    required String value,
    required VoidCallback onTap,
  }) {
    return ListTile(
      contentPadding: EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      leading: Icon(
        icon,
        size: 22,
        color: AppTheme.primaryText.withValues(alpha: 0.7),
      ),
      title: Text(
        title,
        style: TextStyle(fontSize: 14.5, color: AppTheme.primaryText),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            value,
            style: TextStyle(fontSize: 12.5, color: AppTheme.secondaryText),
          ),
          SizedBox(width: 4),
          Icon(Icons.chevron_right, size: 20, color: AppTheme.secondaryText),
        ],
      ),
      onTap: onTap,
    );
  }
}







