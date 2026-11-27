# Mac USB 采集与无损归档实机验证（2026-11-04）

## 结论与边界

Release `vr-receive` 完成真实 RK3588 / OV9281 USB Bulk 接收、Bitshuffle + LZ4 压缩归档和全片复核。板卡重启后再次完成短录制，原生 SwiftUI 应用成功导入并播放。

这是命令行采集链路与桌面离线回放验收，**不代表正式桌面 USB 采集/控制界面已完成**。使用 USB ADB 仅作开发测试编排（检查状态、启动有限帧会话和恢复服务），图像通过 `ff/56/02` 自定义 Bulk 接口传输，没有通过 ADB/网络搬运相机帧，没有使用 Wi-Fi/SSH。未来用户正常操作仍需正式 USB 控制协议，不能以 ADB 测试脚本替代产品功能。

## 环境与结果

Mac 枚举 Rockchip `2207:0012`，USB 链路为 5 Gbit/s。板端原有 `S91vrstream` 服务运行，未运行 `vr-touch`；真实相机配置 1280×800、RAW10、stride 2560、标称 120 fps，exposure=800、vertical_blanking=110。

| 项目 | 首轮 Release | 用户重启后 Release |
| --- | --- | --- |
| 帧数 | 3,600 | 600 |
| 序号 | 0–3,599，连续 | 0–599，连续 |
| 采集时间戳推算 FPS | 120.6222 | 120.6201 |
| 序号缺口 / 发送队列丢帧 | 0 / 0 | 0 / 0 |
| 未压缩 payload | 7,372,800,000 B | 1,228,800,000 B |
| 文件大小（含头与 END） | 1,426,213,406 B | 123,327,112 B |
| payload 空间节省 | 80.6597% | 89.9675% |
| codec | 全部 codec 1 | 全部 codec 1 |
| 完整性 | 解压长度、CRC、连续序号/时间、END 通过；独立重读通过 | 同左 |
| 帧间隔范围 | 8.173–8.403 ms | 8.221–8.354 ms |

压缩率随画面内容/曝光变化，不能据此保证固定容量。接收程序总耗时分别约 34.20 s / 5.52 s，包含压缩排空和完整重读，不是纯 USB 线速或屏幕延迟指标。上述时间戳检查验证单调性；没有声称通过离线算法更严格的等间隔采样约束或物理位移标定。

## 暴露的问题

- 沙箱内不能打开已经枚举的 Bulk 接口；获得宿主硬件访问后正常握手。旧错误文案提到 Wi-Fi，仅为遗留提示，不是本次工作流要求。
- Debug 接收器在 120 fps 压缩写盘时队列满，写出 147 帧后保留 `.partial`，没有 END、没有发布为成功录像。对应部分帧 CRC/完整录像不能混淆；该运行明确失败。
- 同源 Release 构建重新测试通过。不能把 Release 成绩套用于目前 Debug GUI 包；正式应用采集集成仍需 Release 长时、并发显示/算法及热稳定测试。
- 原生回放画面明显过曝，本次没有擅改曝光；链路完整不等于场景适合微振动测量。

## 原生回放与状态恢复

用实际系统打开面板导入 `camera-reboot-600.vri`，全片校验完成，界面显示 RAW10、1280×800、120 fps、600 帧及无损压缩归档。实际播放从 1/600 前进到 143/600，随后暂停；[截图](macos-usb-capture-2026-11-04/native-replay.png)。原先验收工程已保存，未覆盖其文件。

每次有限采集脚本退出后自动恢复板端原有 `S91vrstream` 服务；末次读回 exposure=800、vertical_blanking=110，服务进程存在。没有部署新板端软件或修改持久启动配置。Mac 应用保留真实录像供查看，处于暂停。

## 证据与素材

- [首轮接收](macos-usb-capture-2026-11-04/release-receive.json)、[归档统计](macos-usb-capture-2026-11-04/archive-report.json)、[全片重读](macos-usb-capture-2026-11-04/revalidate.json)。
- [重启后接收](macos-usb-capture-2026-11-04/reboot-receive.json)、[归档统计](macos-usb-capture-2026-11-04/reboot-archive-report.json)、[全片重读](macos-usb-capture-2026-11-04/reboot-revalidate.json)。
- [Debug 失败](macos-usb-capture-2026-11-04/receive.stderr)、[未完成前缀统计](macos-usb-capture-2026-11-04/debug-partial.json)、[板端结束及恢复](macos-usb-capture-2026-11-04/board-reboot-final.txt)、[产物哈希](macos-usb-capture-2026-11-04/hashes.txt)。
- 大文件未加入仓库：`/tmp/vr-capture-20261104/camera-release-3600.vri` 与 `camera-reboot-600.vri`。失败录像保留 `camera-3600.vri.partial`。临时目录中的素材可能被系统清理。
