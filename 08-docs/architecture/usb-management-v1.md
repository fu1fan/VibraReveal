# USB Bulk 设备管理 VRC1 v1

图像、控制与录像下载分别使用 `ff/56/02`、`ff/56/03`、`ff/56/04`。每个接口都有独立 Bulk IN/OUT。正式运行无 SSH/Wi-Fi/ADB 依赖。

## 报文与协商

32 字节小端头：magic `VRC1`(0,4)、version=1(4,2)、kind request1/response2(6,2)、operation(8,4)、status(12,4)、requestID(16,8)、payload length(24,4)、payload CRC32(28,4)。头和 payload 使用分开的 USB Bulk transfer，避免 32 字节头接收缓冲区被大 USB 包溢出。请求 status=0、ID>0；板端 payload 上限4096，Mac全局内存上限256KiB。每个控制 lane 串行请求。有效非零 status 是操作拒绝，保留 lane；传输失败、CRC/版本/操作/序号失配使 lane 失效。

Hello 提交 minimumVersion、maximumVersion、clientID，返回 version、设备进程 session UUID、operations、maxChunkBytes。设备 ID 单调递增，缓存最近一次完整请求/响应以支持精确重放；相同 ID 不同请求或倒退被拒绝。新客户端仅可在 idle 取得所有权，成功 Hello 重置序号高水位。所有后续命令带 session。当前客户端不自动重试未知是否执行成功的命令，重连后查询状态。

|Operation|输入|成功返回|
|---|---|---|
|1 Hello|版本区间、clientID|协商能力|
|2 Status|session|状态、格式、采样率、计数、真实曝光能力|
|3 Exposure|session、exposure整数|V4L2 S_CTRL 后 G_CTRL 回读状态|
|10 Arm|session、captureID、frames(0手动)|armed 状态|
|11 Stop|session、captureID|停止意图已接收状态；不代表归档已完成|
|20 录像目录（文件接口）|session、cursor，首次取 0|items、nextCursor；每页最多 32 个条目|
|21 录像分块（文件接口）|session、fileID、offset、length|原文件字节，自 offset 0 连续读取，每块最多 128 KiB|
|22 录像摘要（文件接口）|session、fileID|读完后返回本次传输的 sha256|

Mac 先在控制接口协商，再用同一 clientID 在文件接口握手并核对设备 session。仅在协商到 `recordings.list` 后显示下载入口。`recordings.pages` 和 `recordings.digest` 分别启用分页与传完取摘要。文件接口有自己的请求序号、重放缓存和工作线程。目录刷新使旧 fileID 失效。服务默认列出触屏程序存放在 `/userdata/vibrareveal` 的已发布 .vri，可用 vr-stream 的 `--storage` 对齐自定义保存位置。下载前后服务检查文件身份和修改时间，Mac 对收到的字节计算 SHA-256，并重读验证归档后发布。

曝光 min/max/step/default/value 来自 QUERYCTRL/G_CTRL。单位 sensorLines 与 OV9281 driver 寄存器行数语义一致，不擅自显示微秒。允许 idle 或 capturing 设置曝光，armed/draining 拒绝；写入前验证范围/步长，写入后回读。桌面在录像及收尾时锁定曝光；监看中修改成功会重置实时滤波并重新预热。

## 生命周期

`idle → armed → capturing → draining → idle`。Arm 仅准备状态；图像 VRSTART1 到达后才打开 camera producer，避免接收端未准备导致 ring 满。有限帧结束或 Stop 停止 producer，已产生帧继续发送，合法 END 后等待 Mac VRDONE01。设备 camera 析构完成后才再次 idle。源流 END/VRDONE 与 Mac 文件订阅完成是不同边界：CLI 整段接收路径在压缩、校验、发布后确认；桌面监看可以无文件持续接收，独立录像订阅在自己的截止帧排空、写入归档 END、全片校验和发布，不要求结束 USB 源流。同进程可连续采集，不需每次重新枚举。

Mac 将 Stop 意图与图像握手通过线程安全门闩串联，防止 Stop 在 Arm 之前被拒绝且随后无限采集。Arm 后图像打开失败时 best-effort Stop；板端握手前取消使该会话退出，由现有 daemon 清理并重新枚举，恢复 idle，不要求人工 ADB 重启。异常断连/超时同样由 daemon 恢复，不伪造 END。此恢复路径尚需专项物理拔插验收。

记录、算法与显示独立：桌面 Arm(frames=0) 建立连续监看，无录像订阅时不落盘；有限/手动录像边界在 Mac 订阅层实现，停止录像不发送 USB Stop。RAW8/10/12/16全字节及stride padding进入既有无损归档；显示可替换旧帧，不影响记录队列。实时算法使用独立有界 FIFO 与源时间戳，不消费显示抽帧；算法过载暂停放大并报告跳帧，不悄悄改采样率。记录队列溢出失败，禁止静默丢帧。归档 END/CRC/时序验证与传输结束确认分别报告，已发布录像不得误称仅有 partial。

局限：当前设备格式由采集配置及传感器实际帧率提供；尚无通用格式/分辨率参数协商 UI。当前设备发现按已知 VID/PID+接口，未实现多台同型号 USB 相机的序列号选择。新文件接口已用 Linux FIFO 验证报文与分块流程；复合 USB 的真实端点枚举、并行带宽和长时恢复仍需板卡验收。
