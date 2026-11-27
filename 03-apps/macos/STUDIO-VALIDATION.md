# Native Studio validation — 2026-11-03

This is a development checkpoint, not completion of the full macOS product requirements.

## Reproducible artifact and logs

- App: `/tmp/vr-native-20261103-0240/VibraReveal Studio.app`
- Baseline, original files, initial git status/diff, exact changes/artifact manifest: `/tmp/vr-native-20261103-0240/`
- Final tests: `/tmp/vr-native-20261103-0240/final-tests.log`
- Packaging and signature: `/tmp/vr-native-20261103-0240/package.log`
- UI-produced project: `/tmp/vr-native-20261103-0240/fixtures-final/ui-acceptance.vrproject`
- UI-produced CSV/MOV: `fixtures-final/ui-points.csv`, `fixtures-final/ui-result.mov` in that directory.
- Algorithm/export test artifacts: `fixtures-final/moving.vri`, `result.mov`, `frame.png`, `report.pdf`.
- PDF rendered for visual inspection: `/tmp/vr-native-20261103-0240/report-preview.png`.

The app uses native SwiftUI and MetalKit, not an embedded web preview. The approved HTML preview was not modified.

## Automated checks

38 XCTest tests executed, 0 failures, 1 skipped (existing board-produced compressed fixture not supplied):

- 13 transport/archive/wire tests: 5 new archive tests, 1 new VRC1 wire test, 7 existing transport tests.
- 4 new Studio core tests, including real Metal multi-point response, gain-independent measurement, known quadrature cross-phase, cancellation during filtering and scratch cleanup, project save/reopen/re-save, CSV escaping, system-decoded MOV frame count, video reimport to compressed VRI, PNG and PDF readability.
- 21 existing Metal backend tests passed on the host GPU. The initial sandbox run could not enumerate Metal and failed; it was not counted as successful GPU validation.

The input fixture is synthetic moving texture at 8 Hz and 120 fps, not a physical camera capture. The long cancellation fixture is explicitly synthetic, 12,000 frames / 100 seconds.

A first export check counted compressed samples (124 rather than 120). The exporter now declares source rate, disables reordering and declares the end time; the acceptance test decodes image frames and verifies all 120 output frames. This is evidence about the corrected output, not proof that the first file displayed 124 frames.

## Native UI acceptance performed through CUA

The Mac was initially locked. CUA later succeeded in launching the app; no UI success was claimed while locked.

1. Opened compressed `moving.vri` in the actual system file panel. UI showed 120 frames, 64 × 48 RAW8, 120 fps and verified integrity. Metal rendered the decoded data.
2. Examined light appearance, switched the application's own appearance to dark, and examined the dark native workspace.
3. Enabled ROI, added P1 at its center, moved ROI from `(0,0)` to `(3,1)` by dragging. Coordinate fields changed accordingly; RAW remained full-frame.
4. Added P2 by clicking the actual video canvas; UI showed source coordinates `(22,15)`.
5. Incremented gain to 21. Executed real offline Metal processing; 120 frames completed and the actual waveform/spectrum and synchronized original/result views appeared.
6. Played synchronized views, used Right Arrow for one-frame stepping, and clicked the spectrum. Frequency fields changed to approximately 18.1–22.1 Hz. Preview request coalescing was reported separately; no display-FPS claim is made.
7. Saved `.vrproject`, reopened it, and confirmed ROI `(3,1,32,24)`, two measurement points, gain, band, result history and playhead 119 were restored.
8. Exported CSV via native panel. Disk read-back found exactly 240 data rows, P1 and P2, with rad-labelled columns. Exported a MOV through the native menu and saw completed status.
9. Imported the 12,000-frame synthetic archive, started processing and pressed ⌘. UI reported cancellation with no result publication. The runtime cache contained only the earlier successful result, no active offline scratch.
10. Resized the window smaller; panels remained usable and inspector scrolling remained available.
11. Entered an invalid frequency band; processing rejected it while retaining the prior result. Restored valid parameters. Quitting presented an unsaved-changes prompt; after discarding only the test workspace, the process exited and its private cache was removed.
12. Rebuilt and relaunched after fixing import/reopen dirty-state handling and excessive native-slider tick marks. Reopened the saved project and confirmed no false unsaved marker.

Full VoiceOver navigation, all keyboard focus cases, close-window behavior during every I/O phase, native video-import flow and every export panel remain broader QA work; automated library checks cover video import and all export file formats.

## Deployment and physical boundary

- `vtool` reports app minimum macOS 13.0. The isolated static libusb rebuild also reports 13.0 object deployment targets. `otool -L` shows no Homebrew runtime library dependency. Ad-hoc code signature verified.
- Actual execution was on the current host (macOS 27.2), not a macOS 13 machine. Old-system runtime compatibility, Developer ID signing and notarization are not verified.
- A read-only IORegistry check found Rockchip vendor `0x2207`. No USB image session was started, no camera settings or active capture were changed, no board deployment occurred.
- Board-side VRC1 services, persistent independent USB management endpoints, retry deduplication, control/file integration and no-network end-to-end device acceptance remain unimplemented/unverified. See `STUDIO.md` for the complete remaining scope.

## UI review and current Apple design — 2026-11-03

Environment: macOS 27.2 (26B118), Xcode 27.2 (27B52), macOS SDK 27.2. The final executable's `LC_BUILD_VERSION` is **minos 13.0 / sdk 27.2**. The earlier executable incorrectly recorded sdk 13.0; the build now compiles with the installed SDK and supplies its actual version to the linker. This is not a deployment-target increase or a post-build metadata patch. Standard navigation, inspector, toolbar groups, segmented controls and system materials render the current OS appearance. No system accessibility settings were changed.

Implementation uses `NavigationSplitView`, macOS 14+ native `inspector` (macOS 13 split-view fallback), macOS 26+ `ToolbarSpacer`, system Forms and a Metal content canvas. The standard divider did not respond reliably in native testing, so explicit unobtrusive drag handles adjust the native inspector's width and the analysis area's height. Numeric fields bridge to AppKit's editing delegate so a toolbar/menu action commits the active draft synchronously.

All screenshots below are captures of the running native app, not HTML or generated mockups. Evidence root: `/tmp/vr-native-20261103-0240/ui-evidence/`. The source fixture is synthetic RAW texture in a real compressed `.vri`; signals and magnified pixels are computed by the actual Metal pipeline. This is host UI evidence, not camera or physical measurement acceptance.

| Review item | Native verification |
| --- | --- |
| 1. Mode/state separation | Empty, ready, processing, result, changed parameters and cancellation observed. Capture page hides offline inspector, playback, processing/export controls and charts, including after opening a result-bearing project (`02-capture.png`, `12-capture-with-project.png`). Capture is explicitly unavailable; no connected-device claim. |
| 2. Honest empty state | Primary import/open action; no frame counter, frequency axes or empty large analysis panels (`01-empty-dark.png`). Imported file displays 120 actual frames and 120.00 fps. |
| 3. Toolbar and asset context | Project actions, mode picker, processing/export and panel controls grouped using system toolbar APIs. Playback below video. Actual filename, dimensions, RAW depth and sample rate shown. |
| 4. Project/results/save state | Expanded asset contains its parameter draft and result history. New/unsaved, modified and saved window/sidebar states observed. Saved project reopened with ROI, two points, interval, six results and playhead restored. Saving indicator exists; the small fixture saved too quickly for a stable intermediate screenshot. |
| 5. Inspector priority and units | Gain/band/ROI/points precede collapsible advanced analysis. Scientific meaning retained in help and rad-labelled plots. Native light/dark forms inspected. |
| 6. Exact input and result snapshots | Typed 32.5 and clicked Process without leaving the field: generated result recorded exactly 32.5. Reset returned 20.0 and showed pending reprocess, while old result retained 32.5. Focused lower-band field followed a graph drag to 4.78 Hz; processing used that band without restoring the obsolete draft. (`11-reset-stale.png`). |
| 7. ROI and point identity | Drag moved ROI to (3,2,32,24), numeric fields updated. One placement tool added P2 at (26,18). P1 cyan/P2 orange remained consistent in input/result overlays, inspector and selected curves. Selection tested through chart legend and inspector. |
| 8. Timeline/playback | Handles set inclusive source frames 15–99; inspector matched. Waveform click sought source frame 45, then 48. Play, next/previous frame and Left/Right keyboard actions exercised. Outside the generated interval, result canvas now explicitly says it is the original frame. |
| 9. Flexible panels | Sidebar dragged from 204.5 to 184 points. Inspector handle changed divider position 1072→1012 points; analysis handle moved its boundary by 100 pixels. Sidebar/inspector/analysis hidden and restored; spectrum expanded to one plot (`04-expanded-spectrum.png`, `05-video-focused.png`). |
| 10. Real charts and linkage | P1/P2 raw phase and spectra come from saved analysis reports. Axes have rad/s/Hz units, sparse ticks in narrow views, weak grid and draggable frequency bounds. Native pointer readout visibly showed 0.783 s / −1.1907 rad independently of the 0.400 s playhead (`09-final-light.png`, `10-final-dark.png`). |
| 11. Appearance/window size | Both light and dark native appearance inspected, including a roughly 1024×672-point window; content and controls remain accessible and inspector scrolls. Final screenshots: `09-final-light.png`, `13-delivery-dark.png`. No custom navigation background blocks current system material. |

Additional native checks:

- Started the 12,000-frame fixture, observed processing state and active Cancel button, then cancelled. UI returned to ready with “任务已取消，未发布结果”; no result appeared (`08-cancelled.png`).
- Final app exported `fixtures-final/ui-final-points.csv` through the system save panel. Read-back: 170 rows, P1/P2, source frames 15–99, source sample-grid times 0.125–0.825 s. Existing `frame/time_s` remain relative to the processed clip; new `source_frame/source_time_s` refer to the source sample grid. These are not wall-clock capture timestamps; exact capture timestamps remain in the RAW archive.
- Final targeted regression: **7 StudioCore tests, 0 failures**, including actual Metal multipoint/gain behavior, project round-trip, cancellation, media exports, parameter snapshot semantics, interval clamping and CSV source-origin preservation. Log: `/tmp/vr-native-20261103-0240/ui-tests.log`. `git diff --check` and ad-hoc signature verification passed. The earlier full backend/transport test evidence remains above; it was not misrepresented as a new full-suite rerun.

Remaining verification boundaries: macOS 13 runtime, full VoiceOver and every keyboard-focus path, reduced-transparency/high-contrast combinations, all window sizes/locales and long-duration performance remain broader QA. Physical USB acquisition/control/download and board-side service integration remain unfinished as already documented. This UI review does not claim completion of the whole platform roadmap.

## 2026-11-03/04 工具栏、检查器与性能修复

基线：`/tmp/vr-native-20261103-0240/before-ui-performance`，保留修改前所有Studio源文件、文档、git状态/diff。原版可对照二进制为任务目录`performance/Before.app`；交付仍为`VibraReveal Studio.app`。本轮没有改算法、原始数据、工程归档或系统全局偏好。

### 根因和改动

1. 模式Picker固定198pt，导致两端空白；改为labelsHidden + fixedSize的原生固有尺寸，截图约150pt，保留系统Liquid Glass。
2. 检查器只有一个grouped Form；当前SDK/OS下scrollIndicators(.hidden)单独使用仍显示厚槽。添加位于Form内部的NSView探针，只设置其enclosingScrollView的overlay/隐藏scroller策略。没有遍历整个窗口，没有影响左侧或系统文件面板。
3. 原版frameIndex/两个像素数组/displayID都在工程ObservableObject发布，触发全工作区更新；sample捕获SwiftUICore查找、AttributeGraph更新和图表Canvas路径。拆出PreviewState，只有VideoCanvas、TimelineView和独立PlotPlayhead观察它。频谱和波形主体不随播放刷新；短数组绘图不再按画布宽度重复采样同一元素。原始测点数组、导出和算法精度不变。
4. Metal updateNSView原来每次都needsDisplay；现在只有新帧上传成功才触发。MTKView仍按需绘制，尺寸由MetalKit管理，纹理只在源宽高变化时分配。已有后台解码和latest-request合并保留；没有加入GPU等待或读回。
5. 窗口documentEdited/representedURL仅变化时设置；播放Timer加入common模式，避免默认模式在拖动/滚动跟踪期间停摆。

### 实测与边界

macOS27.2、SDK27.2、deployment13.0；两版均相同SwiftPM **debug** 配置。素材为已有64×48 RAW8、120帧、120fps压缩归档，结果6、两测点、同步对比、双图、0.25×，窗口1024×672pt，检查器滚到底部。预热后，从末帧重新播放至末帧三次。通过`ps -o time=`读取整个应用进程累计CPU；无sample同时运行于这组三轮计数。

|指标|旧版|新版|
|---|---:|---:|
|三次完整回放累计CPU|12.96s（4.72→17.68）|5.72s（9.28→15.00）|
|相对此场景CPU成本|100%|44.1%|

这是一次配对场景测量，约降低55.9%；包含CUA可访问性观察和少量轮间空闲，旧版AX响应较慢，交互时间不完全等长。它是进程CPU成本，**不是FPS、主线程长帧百分位、持续缩放加速比或物理相机性能**。样本小，不做普适速度承诺。另有30秒sample及每秒CPU原始日志：`performance/before-playback.txt`、`after-playback.txt`和同名`-cpu.tsv`。早期`before-resize`因窗口几何发生外部变化而不构成有效缩放对照，排除结论。

|原生检查|结果/证据|
|---|---|
|紧凑模式条|1024pt与2048pt窗口完整显示，系统原生材质；after-compact-toolbar.png、after-wide.png|
|右侧滚动|厚槽和常驻指示器消失；滚动到底可见结果，滚回顶可见增益；after-inspector-bottom.png|
|键盘焦点|Tab从入点到出点，数值99获得焦点且自动可见；没有改全局滚动偏好|
|播放+分栏拖动|检查器分隔位置739→699→739pt，期间当前帧9→28→46，播放继续；无错误或工程修改标志|
|窗口尺寸|原生Window菜单Zoom/Top Left已实际切换1024×672与2048×1062pt；画面、工具栏、检查器均更新|
|明暗、模式与参数|浅/深色检查；离线/采集空状态切换；33.5增益显示待重新处理，恢复32.5回到已保存/结果可用；P2图例切换更新曲线与画布身份|
|持续外框拖动/窗口移动|CUA尝试未可靠产生可验证的外框尺寸变化；不能宣布用户所述拖动卡顿已完全解决，需后续真实连续拖动复核|
|构建|本轮build.log成功，codesign严格验证；git diff --check通过。后端未修改，本轮未重新运行之前7项Metal单测|

交付截图`performance/delivery-dark.png`，浅色`after-light.png`，完整AX证据`delivery-ax.txt`。完整VoiceOver、实物触控板惯性滚动、其他macOS版本及大尺寸长录像下持续resize仍未覆盖。没有通过取消材质/drawingGroup/提高最低系统来掩盖问题。

## 2026-11-04 USB 控制/采集增量

桌面设备采集与曝光控制已实现，生产路径为独立USB Bulk控制和图像接口。Release底层真机三段采集及自动测试见 [本轮验证](../../08-docs/validation/macos-usb-control-2026-11-04.md)。本节不追溯改变前述UI/性能证据；原生最终验收由主代理追加。

最终Release包已由主代理原生验证USB连接、曝光200/400行回读、600帧采集、4646帧手动停止（长测包）、最终补版600帧与63帧快速停止、重连、非法曝光拒绝、导入期间采集互锁及回放。所有录像独立CRC/END重读通过；不同包hash与未覆盖的物理异常边界详见本轮验证报告。宿主Release回归27项0失败1缺fixture跳过。

## 2026-11-04 功能审阅修复与独立监看增量

曝光安全转换、源文件导出保护、事务性打开、显式离线时间重采样、USB 独立监看/实时因果放大/录像分流及 UI 可达性修复见 [实现与底层验证](../../08-docs/validation/macos-repair-implementation-2026-11-04.md)。宿主 Release 回归 66 项、0 失败、2 条条件跳过；另启用物理 USB 专项通过，最终预热公式定向回归 3 项通过。此统计不替代真实原生操作。

冻结评审包及最终包的分项操作、截图和性能边界由主代理维护在 [独立原生复验](../../08-docs/validation/macos-repair-native-2026-11-04.md)。前文滚动条/性能结论属于其注明的历史包，不能直接推断当前包或所有系统设置。
