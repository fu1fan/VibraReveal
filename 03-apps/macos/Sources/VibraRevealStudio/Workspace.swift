import SwiftUI
import AppKit

struct StudioWorkspace: View {
    @ObservedObject var model: StudioModel
    @State private var columns: NavigationSplitViewVisibility = .all
    @State private var showInspector = true
    @State private var showAnalysis = true
    @State private var assetExpanded = true
    @State private var expandedChart: String?
    @State private var analysisHeight=220.0
    @State private var analysisDragHeight:Double?
    @State private var inspectorWidth=285.0
    @State private var inspectorDragWidth:Double?
    var offline: Bool { model.workspaceMode == "离线" }
    var body: some View {
        inspectedWorkspace
            .navigationTitle(model.projectName)
            .navigationSubtitle(model.archive == nil ? "VibraReveal Studio" : model.saveState)
            .background(WindowState(title:model.projectName,edited:model.dirty,url:model.projectURL))
            .toolbar {
                ToolbarItemGroup(placement:.navigation) {
                    Button { model.openPanel() } label: { Label("打开",systemImage:"folder") }.help("导入录像或打开工程 ⌘O").disabled(model.busy || model.captureActive)
                    Button { model.saveProject() } label: { Label("保存",systemImage:"square.and.arrow.down") }.help("保存工程 ⌘S").disabled(model.archive == nil || model.busy || model.captureActive)
                }
                ToolbarItem(placement:.principal) {
                    Picker("工作模式",selection:$model.workspaceMode) {
                        Text("离线分析").tag("离线"); Text("设备采集").tag("采集")
                    }.pickerStyle(.segmented).labelsHidden().fixedSize(horizontal:true,vertical:false).disabled(model.busy || model.captureActive)
                }
                if #available(macOS 26.0, *) { ToolbarSpacer(.fixed,placement:.primaryAction) }
                ToolbarItemGroup(placement:.primaryAction) {
                    if model.busy {
                        Button("取消",systemImage:"xmark") { model.cancel() }.disabled(!model.canCancelOperation)
                    } else if offline, model.archive != nil {
                        Button(model.processTitle,systemImage:"waveform.path") { model.process() }
                    }
                    if offline, model.archive != nil {
                        Menu {
                            Button("当前画面 PNG…") { model.exportPNG() }
                            if model.currentResult != nil {
                                Button("放大视频…") { model.exportMovie() }
                                Button("分析报告 PDF…") { model.exportReport() }
                                Button("测点数据 CSV…") { model.exportCSV() }
                            }
                        } label: { Label("导出",systemImage:"square.and.arrow.up") }.disabled(model.busy || model.captureActive)
                    }
                }
                if #available(macOS 26.0, *) { ToolbarSpacer(.fixed,placement:.primaryAction) }
                ToolbarItemGroup(placement:.primaryAction) {
                    if offline, model.currentMeasurement != nil {
                        Button { showAnalysis.toggle() } label: { Label("分析图",systemImage:"chart.xyaxis.line") }.help("显示或隐藏分析图")
                    }
                    if offline, model.archive != nil {
                        Button { showInspector.toggle() } label: { Label("检查器",systemImage:"sidebar.right") }.help("显示或隐藏检查器 ⌘⌥I").keyboardShortcut("i",modifiers:[.command,.option])
                    }
                }
            }
            .onChange(of:model.workspaceMode) { _ in model.pause(); model.addingPoint=false }
            .onChange(of:model.settings) { _ in model.settingsChanged() }
            .onChange(of:model.selectedResult) { _ in showAnalysis=true }
            .alert("操作未完成",isPresented:Binding(get:{model.error != nil},set:{if !$0 { model.error=nil }})) {
                Button("确定",role:.cancel) { model.error=nil }
            } message: { Text(model.error ?? "") }
    }
    @ViewBuilder var inspectedWorkspace: some View {
        if #available(macOS 14.0, *) {
            navigation.inspector(isPresented:Binding(get:{showInspector && offline && model.archive != nil},set:{showInspector=$0})) {
                AnalysisInspector(model:model)
                    .overlay(alignment:.leading) {
                        Capsule().fill(.secondary.opacity(0.35)).frame(width:3,height:28)
                            .frame(width:12).contentShape(Rectangle())
                            .gesture(DragGesture().onChanged { event in
                                if inspectorDragWidth == nil { inspectorDragWidth=inspectorWidth }
                                inspectorWidth=max(250,min(370,(inspectorDragWidth ?? 285)-event.translation.width))
                            }.onEnded { _ in inspectorDragWidth=nil })
                            .help("拖动调整检查器宽度").accessibilityLabel("调整检查器宽度")
                    }.inspectorColumnWidth(inspectorWidth)
            }
        } else {
            HSplitView {
                navigation
                if showInspector && offline && model.archive != nil { AnalysisInspector(model:model).frame(minWidth:250,idealWidth:285,maxWidth:370) }
            }
        }
    }
    var navigation: some View {
        NavigationSplitView(columnVisibility:$columns) {
            sidebar.disabled(model.busy || model.captureActive).navigationSplitViewColumnWidth(min:160,ideal:205,max:300)
        } detail: {
            VStack(spacing:0) {
                if !offline { CaptureWorkspace(capture:model.capture,open:{ model.open($0) }).disabled(model.busy) }
                else if model.archive == nil { offlineEmpty }
                else {
                    assetHeader
                    if model.resultIsStale {
                        HStack(spacing:8) {
                            Image(systemName:"arrow.triangle.2.circlepath").foregroundStyle(.orange)
                            Text("参数已修改，待重新处理").fontWeight(.medium)
                            Text("画面与曲线仍为所选结果").foregroundStyle(.secondary)
                            Spacer()
                        }.font(.callout).padding(.horizontal,14).padding(.vertical,8)
                    }
                    GeometryReader { geometry in
                        let visible=showAnalysis && model.currentMeasurement != nil
                        let height=visible ? min(analysisHeight,max(170,geometry.size.height-280)):0
                        VStack(spacing:0) {
                            VStack(spacing:0) {
                                HStack(spacing:2) {
                                    if model.viewMode != "放大" { VideoCanvas(model:model,result:false) }
                                    if model.viewMode != "原始" { VideoCanvas(model:model,result:true) }
                                }.frame(minHeight:150,maxHeight:.infinity)
                                TimelineView(model:model)
                            }.frame(maxWidth:.infinity,maxHeight:.infinity)
                            if visible {
                                Capsule().fill(.secondary.opacity(0.35)).frame(width:30,height:3)
                                    .frame(maxWidth:.infinity).frame(height:10).contentShape(Rectangle())
                                    .gesture(DragGesture().onChanged { event in
                                        if analysisDragHeight == nil { analysisDragHeight=height }
                                        analysisHeight=max(170,min(geometry.size.height-280,(analysisDragHeight ?? height)-event.translation.height))
                                    }.onEnded { _ in analysisDragHeight=nil })
                                    .help("拖动调整分析区高度").accessibilityLabel("调整分析区高度")
                                AnalysisPlots(model:model,expanded:$expandedChart).frame(height:height)
                            }
                        }
                    }
                }
                if model.busy {
                    HStack(spacing:10) { ProgressView(value:model.progress).frame(width:110);Text(model.status).lineLimit(1);Spacer() }
                        .font(.callout).padding(10)
                } else if offline, model.archive != nil {
                    HStack { Text(model.phaseLabel);Spacer();Text(model.status).lineLimit(1) }
                        .font(.caption).foregroundStyle(.secondary).padding(.horizontal,12).padding(.vertical,6)
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
        }.navigationSplitViewStyle(.balanced)
    }
    var sidebar: some View {
        List {
            Section("工程") {
                VStack(alignment:.leading,spacing:5) {
                    Label(model.projectName,systemImage:"square.stack.3d.up")
                    Text(model.saveState).font(.caption).foregroundStyle(.secondary)
                }.padding(.vertical,4)
            }
            if let archive=model.archive {
                Section("素材与分析") {
                    DisclosureGroup(isExpanded:$assetExpanded) {
                        Label("当前参数 · \(model.phaseLabel)",systemImage:"slider.horizontal.3").font(.callout)
                        ForEach(Array(model.results.enumerated()),id:\.element.result.id) { index,store in
                            Button {
                                model.selectedResult=store.result.id;model.viewMode="对比";model.workspaceMode="离线";model.seek(model.frameIndex)
                            } label: {
                                HStack(alignment:.top,spacing:6) {
                                    Image(systemName:store.result.id == model.selectedResult ? "checkmark.circle.fill":"waveform.path")
                                    VStack(alignment:.leading,spacing:4) {
                                        Text("结果 \(index+1)")
                                        Text("\(store.result.settings.lowHz,specifier:"%.1f")–\(store.result.settings.highHz,specifier:"%.1f") Hz · ×\(store.result.settings.gain,specifier:"%.1f")")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                }.padding(.vertical,3)
                            }.buttonStyle(.plain)
                        }
                    } label: {
                        VStack(alignment:.leading,spacing:5) {
                            Label(archive.url.lastPathComponent,systemImage:"film").lineLimit(2)
                            Text("\(archive.count) 帧 · 已校验").font(.caption).foregroundStyle(.secondary)
                        }
                    }.disclosureGroupStyle(.automatic)
                }
            }
            Section("设备") {
                CameraSidebarRow(capture:model.capture,selected:!offline) { model.workspaceMode="采集" }
                    .listRowInsets(EdgeInsets(top:2,leading:0,bottom:2,trailing:0))
            }
        }.listStyle(.sidebar)
    }
    var assetHeader: some View {
        HStack(alignment:.center,spacing:12) {
            if let archive=model.archive {
                VStack(alignment:.leading,spacing:3) {
                    Text(archive.url.lastPathComponent).font(.headline).lineLimit(1)
                    Text("\(archive.info.width) × \(archive.info.height) · \(model.provenance.formatLabel(bits:archive.info.bits)) · \(archive.info.fps,specifier:"%.2f") fps")
                        .font(.caption).foregroundStyle(.secondary)
                    if let experiment = model.provenance.experimentName, !experiment.isEmpty {
                        Text(experiment).font(.caption).lineLimit(1)
                    }
                    if let note = model.provenance.conditionNote, !note.isEmpty {
                        Text(note).font(.caption).lineLimit(1).help(note)
                    }
                    if let exposure = model.provenance.exposureLines {
                        Text("录制起始曝光 \(exposure) 行").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength:4)
            if model.currentResult != nil {
                Picker("画面",selection:$model.viewMode) { Text("原始").tag("原始");Text("放大").tag("放大");Text("对比").tag("对比") }
                    .pickerStyle(.segmented).labelsHidden().frame(width:172)
            }
        }.padding(.horizontal,14).padding(.vertical,10)
    }
    var offlineEmpty: some View {
        VStack(spacing:15) {
            Image(systemName:"waveform.path").font(.system(size:44,weight:.light)).foregroundStyle(.secondary)
            Text("开始运动分析").font(.title2.weight(.semibold))
            Text("导入录像，或继续已有工程").foregroundStyle(.secondary)
            Button("导入录像或打开工程…") { model.openPanel() }.buttonStyle(.borderedProminent).controlSize(.large).disabled(model.busy || model.captureActive)
            Text("支持 .vri、视频文件与 .vrproject").font(.caption).foregroundStyle(.secondary)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }

}

private struct CameraSidebarRow:View {
    @ObservedObject var capture:CaptureModel
    let selected:Bool
    let open:()->Void
    var statusColor:Color {
        switch capture.connectionStatus {
        case .monitoring,.paused:return .green
        case .recording:return .red
        case .connecting,.stopping,.interrupted,.unavailable:return .orange
        default:return .secondary
        }
    }
    var body:some View {
        Button(action:open) {
            HStack(spacing:10) {
                Image(systemName:"cable.connector").font(.title3)
                    .foregroundStyle(capture.presence == .present ? Color.accentColor:Color.secondary)
                VStack(alignment:.leading,spacing:4) {
                    Text("USB 相机").foregroundStyle(.primary)
                    Text(capture.connectionStatus.title).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength:4)
                Circle().fill(statusColor).frame(width:7,height:7).accessibilityHidden(true)
            }.padding(.horizontal,10).padding(.vertical,9)
                .frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                .background(selected ? Color.accentColor.opacity(0.14):Color.clear,in:RoundedRectangle(cornerRadius:8))
        }.buttonStyle(.plain).frame(maxWidth:.infinity,alignment:.leading)
            .accessibilityElement(children:.ignore)
            .accessibilityLabel("USB 相机，\(capture.connectionStatus.title)")
            .help("打开设备采集 · \(capture.connectionStatus.title)")
    }
}

/// Use the actual document window's standard edited marker and represented URL.
private struct WindowState: NSViewRepresentable {
    let title: String, edited: Bool, url: URL?
    func makeNSView(context:Context)->NSView { NSView() }
    func updateNSView(_ view:NSView,context:Context) {
        DispatchQueue.main.async {
            guard let window=view.window else { return }
            if window.isDocumentEdited != edited { window.isDocumentEdited=edited }
            if window.representedURL != url { window.representedURL=url }
        }
    }
}
