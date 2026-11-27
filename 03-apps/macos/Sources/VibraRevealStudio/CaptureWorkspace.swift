import SwiftUI
import VibraRevealBackend
import VibraRevealTransport

struct CaptureWorkspace:View {
    @ObservedObject var capture:CaptureModel
    let open:(URL)->Void
    @State private var selectedRecordingID: String?
    var body:some View {
        HSplitView {
            VStack(spacing:10) {
                HStack {
                    Label(capture.phaseTitle,systemImage:capture.recording ? "record.circle":"video")
                    Spacer()
                    if let d=capture.device {Text("\(d.width) × \(d.height) · RAW\(d.bits)").foregroundStyle(.secondary)}
                }.font(.callout).padding(.horizontal,14).padding(.top,12)
                Picker("显示",selection:$capture.viewMode) {Text("原始").tag("原始");Text("放大 ROI").tag("放大");Text("同步对比 ROI").tag("对比")}
                    .pickerStyle(.segmented).fixedSize().onChange(of:capture.viewMode){_ in capture.changeView()}
                CaptureLiveCanvas(capture:capture,display:capture.display)
                HStack(spacing:14) {
                    Text("源接收 \(capture.received) 帧").monospacedDigit()
                    Text(capture.received>1 ? String(format:"时间戳 %.2f fps",capture.measuredFPS):"等待源时间戳").monospacedDigit()
                    Text("显示≤30 Hz · 跳过 \(capture.previewSkipped)").foregroundStyle(.secondary)
                    Spacer()
                }.font(.caption).padding(.horizontal,14)
                if let quality=capture.timing.recent {
                    Text("最近约 1 秒帧间隔 \(quality.minimumInterval*1000,specifier:"%.2f")–\(quality.maximumInterval*1000,specifier:"%.2f") ms · RMS 抖动 \(quality.rmsJitter*1000,specifier:"%.2f") ms · 监看累计偏离标称间隔 >1%：\(capture.timing.outlierCount)")
                        .font(.caption).foregroundStyle(quality.nominalOutliers>0 ? Color.orange:.secondary)
                }
                if capture.viewMode != "原始" {
                    Text("\(capture.analysis.message) · 算法 \(capture.analysis.processingFPS,specifier:"%.1f") fps / 网格 \(capture.analysis.fps,specifier:"%.2f") Hz · 已处理 \(capture.analysis.processed) · 算法跳过 \(capture.analysis.dropped) · 主机队列/处理延迟 \(capture.analysis.latency*1000,specifier:"%.1f") ms")
                        .font(.caption).foregroundStyle(capture.analysis.ready ? Color.secondary:.orange).padding(.horizontal,14)
                }
                Text(capture.message).font(.callout).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,14).padding(.bottom,10)
            }.frame(minWidth:360,maxWidth:.infinity,maxHeight:.infinity)
            InspectorScrollContainer {
                VStack(alignment:.leading,spacing:16) {
                InspectorSection("USB 监看") {
                    if capture.monitoring {Button("暂停监看"){capture.pauseMonitoring()}}
                    else if capture.phase=="paused" {Button(capture.device == nil ? "开始监看":"恢复监看"){capture.startMonitoring()}}
                    else {
                        Button("连接并监看"){capture.connect()}.disabled(capture.active || capture.presence == .absent)
                        Button("连接并查看板端录像"){capture.connect(monitorAfterConnecting:false)}.disabled(capture.active || capture.presence == .absent)
                    }
                    if capture.ready {Button("断开连接"){capture.disconnect()}}
                    Text(capture.phaseTitle).foregroundStyle(.secondary)
                    Text("未录像时不保存视频文件").font(.caption).foregroundStyle(.secondary)
                }
                if let d=capture.device {
                    InspectorSection("曝光 · 传感器行数") {
                        CommittedNumberField(name:"曝光行数",value:$capture.exposureDraft,digits:0,range:Double(d.exposure.minimum)...Double(d.exposure.maximum),validation:{value in
                            guard let n=Int(exactly:value),(n-d.exposure.minimum)%max(1,d.exposure.step)==0 else{return "曝光不符合设备步长"};return nil
                        })
                        Slider(value:$capture.exposureDraft,in:Double(d.exposure.minimum)...Double(d.exposure.maximum),step:Double(max(1,d.exposure.step)))
                        Text("范围 \(d.exposure.minimum)–\(d.exposure.maximum) · 回读 \(d.exposure.value) 行").font(.caption).monospacedDigit()
                        Button("应用曝光并回读"){capture.applyExposure()}.disabled(!capture.ready)
                        if capture.recording {Text("录像中锁定曝光；停止录像后仍可监看调整").font(.caption)}
                    }.disabled(capture.recording || capture.finalizing || capture.configuring)
                    InspectorSection("实时因果放大") {
                        if capture.viewMode != "原始",capture.analysis.appliedSettings != capture.liveSettings {Text("参数已修改，应用后重新预热").foregroundStyle(.orange).font(.caption)}
                        if capture.viewMode != "原始" {
                            let applied=capture.analysis.appliedSettings
                            Text("生效：\(applied.lowHz,specifier:"%.2f")–\(applied.highHz,specifier:"%.2f") Hz · ×\(applied.gain,specifier:"%.1f") · ROI \(applied.roi.width)×\(applied.roi.height)").font(.caption).foregroundStyle(.secondary)
                        }
                        row("增益 ×",value:Binding(get:{Double(capture.liveSettings.gain)},set:{capture.liveSettings.gain=Float($0)}),range:0...200)
                        HStack{row("下限 Hz",value:$capture.liveSettings.lowHz);row("上限 Hz",value:$capture.liveSettings.highHz)}
                        HStack{roiField("X","x");roiField("Y","y")}
                        HStack{roiField("宽","w");roiField("高","h")}
                        Button("应用参数并重新预热"){capture.applyRealtime()}.disabled(!capture.monitoring)
                        Text("仅 ROI 参与实时计算；对比使用同一插值时间网格。处理不足时暂停放大，原始监看与录像继续。").font(.caption).foregroundStyle(.secondary)
                    }
                }
                InspectorSection("独立录像") {
                    TextField("实验名",text:$capture.experimentName).disabled(capture.recording || capture.finalizing)
                    TextField("工况备注",text:$capture.conditionNote).disabled(capture.recording || capture.finalizing)
                    Picker("长度",selection:$capture.frameLimit){Text("手动停止").tag(0);Text("600 帧").tag(600);Text("3600 帧").tag(3600)}.disabled(capture.recording || capture.finalizing)
                    if capture.recording {Button("停止录像 · 继续监看",role:.destructive){capture.stopRecording()}}
                    else {Button(capture.finalizing ? "正在校验归档…":"开始无损录像…"){capture.chooseRecording()}.buttonStyle(.borderedProminent).disabled(!capture.monitoring || capture.configuring || capture.finalizing)}
                    Text("录像 \(capture.recorded) 帧 · 队列 \(Double(capture.queueBytes)/1048576,specifier:"%.1f") MiB").font(.caption).monospacedDigit()
                    if capture.recording {
                        if let rate=capture.writeMiBPerSecond {Text("写盘 \(rate,specifier:"%.1f") MiB/s").font(.caption)}
                        if let free=capture.freeDiskBytes,let seconds=capture.remainingSeconds {
                            Text("磁盘可用 \(ByteCountFormatter.string(fromByteCount:Int64(clamping:free),countStyle:.file)) · 按未压缩速率可录约 \(Int(seconds)) 秒")
                                .font(.caption).foregroundStyle(seconds<10 ? Color.orange:.secondary)
                        }
                    }
                    if let result=capture.result {
                        Text("已保存 \(result.frames) 帧 · \(Double(result.fileBytes)/1048576,specifier:"%.1f") MiB")
                        Text("压缩帧 \(result.codec1Frames) · 不可压缩回退 \(result.codec0Frames) · 节省 \(result.payloadSavings*100,specifier:"%.1f")%").font(.caption).foregroundStyle(.secondary)
                    }
                    if capture.savedURL != nil {Button("停止监看并回放录像"){capture.openRecording(open)}.disabled(capture.recording || capture.finalizing)}
                }
                if capture.supportsRecordings {
                    InspectorSection("板端录像库") {
                        Button("刷新录像目录"){capture.refreshLibrary()}.disabled(capture.fileBusy)
                        if !capture.library.isEmpty {
                            Picker("录像",selection:$selectedRecordingID) {
                                Text("选择录像").tag(nil as String?)
                                ForEach(capture.library){item in
                                    Text("\(item.name) · \(ByteCountFormatter.string(fromByteCount:Int64(clamping:item.size),countStyle:.file))").tag(Optional(item.id))
                                }
                            }
                            if let item=capture.library.first(where:{$0.id==selectedRecordingID}) {
                                Button("下载并校验…"){capture.download(item)}.disabled(capture.fileBusy)
                            }
                        }
                        if let fraction=capture.fileProgress {ProgressView(value:fraction)}
                        if capture.fileBusy {Button("取消传输"){capture.cancelFileOperation()}}
                        if !capture.fileMessage.isEmpty {Text(capture.fileMessage).font(.caption).textSelection(.enabled)}
                        if capture.downloadedURL != nil {
                            Button("打开已下载录像"){capture.openDownloaded(open)}.disabled(capture.recording || capture.finalizing || capture.fileBusy)
                        }
                    }
                } else if capture.ready {
                    Text("当前设备固件未提供板端录像下载").font(.caption).foregroundStyle(.secondary)
                }
                if let error=capture.errorText {InspectorSection("需要处理"){Text(error).foregroundStyle(.red).textSelection(.enabled)}}
                }.padding(14)
            }.frame(minWidth:260,idealWidth:300,maxWidth:370)
        }
    }
    func row(_ title:String,value:Binding<Double>,range:ClosedRange<Double>?=nil)->some View {
        VStack(alignment:.leading){Text(title).font(.caption);CommittedNumberField(name:title,value:value,range:range)}
    }
    func roiField(_ title:String,_ key:String)->some View {
        let r=capture.liveSettings.roi
        let value=key=="x" ? r.x:key=="y" ? r.y:key=="w" ? r.width:r.height
        return VStack(alignment:.leading){Text(title).font(.caption);CommittedNumberField(name:"实时 ROI \(title)",value:Binding(get:{Double(value)},set:{number in
            guard let n=Int(exactly:number) else{return}
            capture.liveSettings.roi=Region(x:key=="x" ? n:r.x,y:key=="y" ? n:r.y,width:key=="w" ? n:r.width,height:key=="h" ? n:r.height)
        }),digits:0,range:0...65535)}
    }
}

private struct CaptureLiveCanvas:View {
    @ObservedObject var capture:CaptureModel
    @ObservedObject var display:CaptureDisplayState
    var body:some View {
                GeometryReader { geometry in
                    ZStack {
                        Color.black
                        if capture.viewMode=="原始",let d=capture.device,!display.pixels.isEmpty {
                            let scale=min(geometry.size.width/Double(d.width),geometry.size.height/Double(d.height)),r=capture.liveSettings.roi
                            MetalImage(pixels:display.pixels,width:d.width,height:d.height,identity:display.identity).aspectRatio(CGFloat(d.width)/CGFloat(d.height),contentMode:.fit)
                            Rectangle().stroke(.cyan,lineWidth:1.5).frame(width:Double(r.width)*scale,height:Double(r.height)*scale)
                                .position(x:(geometry.size.width-Double(d.width)*scale)/2+(Double(r.x)+Double(r.width)/2)*scale,y:(geometry.size.height-Double(d.height)*scale)/2+(Double(r.y)+Double(r.height)/2)*scale)
                                .gesture(DragGesture().onEnded {event in
                                    guard scale>0 else{return}
                                    capture.liveSettings.roi=Region(x:max(0,min(d.width-r.width,r.x+Int(event.translation.width/scale))),y:max(0,min(d.height-r.height,r.y+Int(event.translation.height/scale))),width:r.width,height:r.height)
                                    capture.applyRealtime()
                                }).help("拖动处理 ROI；录像始终保存原始全幅")
                        }else if capture.viewMode != "原始",!display.analysis.magnified.isEmpty {
                            HStack(spacing:8) {
                                if capture.viewMode=="对比" {liveImage(display.analysis.original,label:"同一派生时间网格 · 原始 ROI")}
                                liveImage(display.analysis.magnified,label:"实时因果放大 ROI")
                            }
                            if display.analysis.suspended {
                                VStack(alignment:.leading,spacing:4) {
                                    Label("放大画面已冻结",systemImage:"pause.circle.fill").font(.headline)
                                    Text("最后有效画面：源时间 \(display.analysis.timestamp,specifier:"%.3f") 秒").font(.caption)
                                    Text(display.analysis.message).font(.caption)
                                }.padding(10).background(.black.opacity(0.85)).foregroundStyle(.white)
                            }
                        }else{
                            VStack(spacing:12){Image(systemName:"video").font(.system(size:40));Text(capture.active ? display.analysis.message:"连接 USB 后即可监看，无需录制")}.foregroundStyle(.white.opacity(0.8)).padding()
                        }
                    }
                }
    }
    func liveImage(_ pixels:[Float],label:String)->some View {
        VStack(spacing:4){MetalImage(pixels:pixels,width:display.analysis.width,height:display.analysis.height,identity:display.identity).aspectRatio(CGFloat(max(1,display.analysis.width))/CGFloat(max(1,display.analysis.height)),contentMode:.fit);Text(label).font(.caption).foregroundStyle(.white)}
    }
}
