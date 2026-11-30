# 丹青阅读：阅读页 / UI 动画卡顿诊断与优化报告

- 版本：1.8.6+14（Flutter 3.44.9 / Dart 3.12.2）
- 平台：Windows 桌面（profile 构建），默认窗口 1080×780
- 数据：`build/perf_runs/*.jsonl`（FrameTiming，build/raster/total）
- 结论日期：2026-11-25

> 口径：无测量不结论；每个 ACCEPT 都有同合同 A/B。

## 一、结论

这次实际命中的只有三条机制，其余候选要么被反证、要么证据不足：

| # | 机制 | 裁决 | 端到端效果 |
|---|------|------|-----------|
| D1 | `paper` 翻页风格对整页做逐帧 `Transform.rotate`，每帧强制重栅格 | **ACCEPT** | 翻页 raster p95 11.0→1.1ms，超 16.7ms 的帧 9→0 |
| D2 | 设置变更（字号/边距）导致页数变化，误触发整页翻页动画 | **ACCEPT** | 与 D3 合并计入下方 |
| D3 | 字号/行高/边距滑杆每 tick 都改字号，而「新字号第一次整章排版」要 20–32ms | **ACCEPT** | 字号拖动超预算帧 175→2（见下表） |

三条叠加后，用户实际选择的 `paper` 风格下：

| 场景 | 指标 | 优化前 | 优化后 |
|------|------|--------|--------|
| 翻页 40 次 / 300ms | raster p95 | 11.0–13.7ms | **1.1ms** |
| | raster >16.7ms 帧数 | 9–15 | **0** |
| | total >33ms 帧数 | 5–8 | **0** |
| 字号滑杆连续拖动 8 轮 | build p50 / p95 | 10.0 / 26.7ms | **0.7 / 1.1ms** |
| | raster p50 / p95 | 14.0 / 22.2ms | **0.6 / 1.1ms** |
| | total >33ms 帧数 | 175（约 44%） | **2** |

## 二、关键证据

### 2.1 新字号的第一次排版才是真凶（不是「排版慢」）

在真实 app 内（不是 flutter test 环境）对 `paginate()` 逐字号冷启动测量，629 字章节：

```
18.0px 20.6ms   18.5px 20.7ms   19.0px 0.2ms(缓存)
19.5px 21.5ms   20.0px 23.2ms   20.5px 31.9ms
21.0px 28.8ms   21.5px 21.7ms   22.0px 0.5ms(缓存)
...
25.5px 24.1ms   26.0px 24.4ms
同一字号重复排版：0.15 / 0.18 / 0.16 / 0.15 / 0.16ms
```

即：**每个新字号第一次排版约 20–32ms，同字号复排只要 0.15–0.5ms**。滑杆每 tick 换一个字号，所以每 tick 都在付这 20ms。

这也解释了为什么 `test/perf/pagination_benchmark_test.dart` 里 1732 字只有 0.84ms：基准测试每组都先热身 3 次，量到的是「同字号复排」，不能代表滑杆拖动。真实决策以 `tool/perf` 的端到端数据为准。

### 2.2 翻页动画的两个独立成本

- `Transform.rotate`：整页旋转让每帧都要重新栅格化。A/B（40 次/300ms）：
  - 基线 raster p95 11.0ms、9 帧超预算；
  - 去掉旋转（D1b）raster p95 0.8ms、0 帧超预算；
  - 只去掉新页 Opacity、保留旋转（D1c）raster p95 12.9ms、10 帧超预算 → **无效**。
  - `RepaintBoundary` 包裹新旧页（D1a）反而更差（p95 12.9ms、15 帧），已否决。
- 设置变更误触发动画：`pageId` 含 `n${_pages.length}`，改字号/边距导致页数变化 → 每次都从 0 播一遍整页动画。字号拖动时这是第二层重复成本。

### 2.3 被反证的候选

- `LibraryService.refresh()` 广播：14 次只刷新 build max 2.2ms，不是卡顿源。
- 保存整库 JSON：本工作负载仅 2 本书、1.1KB 索引，不构成瓶颈。
- 底部导航 `BackdropFilter`：切换 12 次 raster p95 3.1ms；抽屉拖动 p95 4.0ms，无掉帧。
- 开屏字体预热（D2）：首开 build 65.9→43.7ms，但 total 114.8→109.9ms，raster 反而 30.3→32.3ms；收益不足，已回退。

## 三、已实施改动

1. `lib/ui/page_flip.dart`
   - `paper` 风格去掉逐帧 `Transform.rotate`（保留横移 + 双淡入淡出），这是可见视觉变化：纸片不再有 3.4° 倾斜。
   - 新增 `animate` 参数：只有用户主动翻页/跳章才播放动画；`didUpdateWidget` 在 `animate=false` 时直接切页。
2. `lib/ui/reader_page.dart`
   - `_markFlip()`：在 `_nextPage/_prevPage/_goChapter` 标记「这次是用户翻页」。
   - `_handleSettingsChanged()`：字号/行高/边距/字体的改动去抖 160ms，手势停顿或面板关闭时一次提交；皮肤、翻页风格等仍即时生效。
   - 提交时按当前字符偏移重新定位页，避免改字号后跳页。
3. `lib/ui/reader_sheets.dart`
   - 两套设置面板的滑杆 `onChangeEnd`、字号 +/- 按钮都会立即提交，点按不会等 160ms。
4. `test/page_flip_test.dart`
   - 4 个语义 oracle：翻转期间新旧页共存、结束只剩新页；`none` 立即切换；同 pageId 不重播；`animate=false` 立即切页。
   - 已做 mutant 敏感性检查：删掉 `!widget.animate` 分支后该用例会失败。

## 四、复跑方式

```powershell
# 构建性能入口（profile）
flutter build windows --profile -t tool/perf/app_perf_main.dart

# 翻页基线：40 次、间隔 300ms
$env:PERF_FLIPS='40'; $env:PERF_INTERVAL_MS='300'
.\tool\perf\run_perf.ps1 -SkipBuild -Scenarios @('flip_paper')

# 字号拖动
.\tool\perf\run_perf.ps1 -SkipBuild -Scenarios @('font_drag')

# 逐段统计
dart run tool\perf\analyze_frames.dart build\perf_runs\flip_paper.jsonl
```

每个场景使用 `build/perf_runs/appdata_<scenario>` 作为隔离 APPDATA，不写真实书库索引。

## 五、尚未验证 / 风险

- **Android 真机未验证**：本次全部数据来自 Windows profile；中低端 Android 的栅格能力更弱，`backdrop blur` 与 `paper` 动画需要真机复测。
- `paper` 去掉倾斜是视觉取舍；若必须保留倾斜，可考虑「低分辨率页面快照 + 旋转」或「动画期间降采样」，但都要重新做 A/B 与画质验收。
- 首开阅读页仍是 ~110–122ms（build ~68ms + raster ~32ms），本次没有可落地的修复；已确认同进程二次打开只剩 3.9ms，属字体加载/首路由一次性成本。
- 长章节（10k/30k 字）的端到端翻页未测；分页微基准显示 30k 字单次排版 27ms，但那是热身后的数据，冷启动成本需按 2.1 的口径重测。
- `blur`（单帧 raster 52.8ms）和 `curl`（首帧 108ms）风格未优化；用户当前使用 `paper`，未纳入本次交付。
