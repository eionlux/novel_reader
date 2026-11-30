import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:novel_reader/services/reader_settings.dart';
import 'package:novel_reader/ui/reader_sheets.dart';

/// 几何探针：给端到端性能场景提供「快调面板字号滑杆」的真实坐标。
/// 不参与断言，只打印滑块矩形，便于在 1080x780 窗口里合成拖动。
void main() {
  testWidgets('quick options slider geometry', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1080, 780));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final settings = ReaderSettings();
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showQuickOptionsSheet(
                  ctx,
                  initial: settings,
                  onChanged: (_) {},
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final slider = tester.getRect(find.byType(Slider));
    // ignore: avoid_print
    print('QUICK_OPTIONS_SLIDER=$slider');
    final switches = tester
        .widgetList<SwitchListTile>(find.byType(SwitchListTile))
        .length;
    // ignore: avoid_print
    print('QUICK_OPTIONS_SWITCH_COUNT=$switches');
  });
}
