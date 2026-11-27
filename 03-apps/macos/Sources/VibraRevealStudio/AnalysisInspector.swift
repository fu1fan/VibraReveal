import SwiftUI
import AppKit
import VibraRevealBackend

struct AnalysisInspector: View {
    @ObservedObject var model: StudioModel
    @State private var advanced=false
    private var analysisFPS: Double? {
        model.archive.map { model.settings.analysisFPS(in:$0) }
    }
    var body: some View {
        InspectorScrollContainer {
            VStack(alignment:.leading,spacing:16) {
            InspectorSection {
                HStack { Text("相位增益");Spacer();Button("重置") { model.settings.gain=20 }.buttonStyle(.link).help("恢复默认增益 ×20.0") }
                HStack {
                    Slider(value:$model.settings.gain,in:0...200).accessibilityLabel("相位增益")
                    CommittedNumberField(name:"增益",value:Binding(get:{Double(model.settings.gain)},set:{model.settings.gain=Float($0)}),digits:1,range:0...200)
                        .multilineTextAlignment(.trailing).monospacedDigit().frame(width:58)
                    Text("×").foregroundStyle(.secondary)
                }.help("显示放大的增益；测点信号仍来自原始输入。")
                HStack(alignment:.bottom) {
                    number("下限 Hz",value:$model.settings.lowHz,validation:{ $0>0 && $0<model.settings.highHz ? nil:"须大于 0 且小于上限" })
                    number("上限 Hz",value:$model.settings.highHz,validation:{ $0>model.settings.lowHz && $0<(analysisFPS ?? 0)/2 ? nil:"须大于下限且小于采样率的一半" })
                }
                if let fps=analysisFPS {
                    Text("有效频带 0 < f < \(fps/2,specifier:"%.2f") Hz").font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                HStack { Text("相位放大");Spacer();Image(systemName:"info.circle").help("离线完整片段零相位滤波。相位代理的单位为 rad，未经标定不能解释为物理位移。") }

            }
            InspectorSection {
                Toggle("启用 ROI",isOn:Binding(get:{model.settings.roi != nil},set:{ enabled in
                    model.setROI(enabled ? Region(x:0,y:0,width:max(2,Int(model.size.width)/2),height:max(2,Int(model.size.height)/2)):nil)
                }))
                if let roi=model.settings.roi {
                    HStack { roiField("X",value:roi.x,key:"x");roiField("Y",value:roi.y,key:"y") }
                    HStack { roiField("宽",value:roi.width,key:"w");roiField("高",value:roi.height,key:"h") }
                    Label("拖动画布内的区域",systemImage:"hand.draw").font(.caption).foregroundStyle(.secondary)
                }
            } header: { Text("处理区域 · px") }
            InspectorSection {
                Button {
                    model.addingPoint.toggle();if model.addingPoint { model.viewMode="原始" }
                } label: { Label(model.addingPoint ? "取消放置":"添加测点",systemImage:model.addingPoint ? "xmark":"plus.circle") }
                    .disabled(model.settings.points.count>=32 && !model.addingPoint)
                    .help("在原始画面上点击放置测点，最多 32 个")
                Button(model.settings.roi == nil ? "在画面中心新增":"在 ROI 中心新增") {
                    let region=model.settings.roi ?? Region(x:0,y:0,width:Int(model.size.width),height:Int(model.size.height))
                    model.addPoint(x:region.x+region.width/2,y:region.y+region.height/2)
                    model.viewMode="原始"
                }.disabled(model.settings.points.count>=32)
                    .help("无需点击画布；创建后用下方 X、Y 输入精确位置")
                if model.addingPoint { Text("在画面点击放置").foregroundStyle(.tint).font(.callout) }
                ForEach($model.settings.points) { $point in
                    VStack(spacing:7) {
                        HStack(spacing:7) {
                            Button { model.selectedPoint=point.id } label: {
                                Image(systemName:point.id == model.selectedPoint ? "largecircle.fill.circle":"circle.fill").foregroundStyle(model.pointColor(point.id))
                            }.buttonStyle(.plain).accessibilityLabel("选择测点 \(point.name)").help("选择 \(point.name)")
                            TextField("测点名称",text:$point.name).labelsHidden().accessibilityLabel("测点名称")
                            Button { model.settings.points.removeAll { $0.id == point.id } } label: { Image(systemName:"minus.circle") }.buttonStyle(.borderless).accessibilityLabel("删除测点 \(point.name)").help("删除测点")
                        }
                        HStack { integer("X",value:$point.x,range:0...max(0,Int(model.size.width)-1));integer("Y",value:$point.y,range:0...max(0,Int(model.size.height)-1)) }
                        if let roi=model.settings.roi,point.x<roi.x || point.y<roi.y || point.x-roi.x>=roi.width || point.y-roi.y>=roi.height {
                            Text("测点在处理 ROI 外，请调整坐标或 ROI").font(.caption).foregroundStyle(.orange)
                        }
                    }.padding(.vertical,3)
                }
                if model.settings.points.isEmpty { Text("测点用于提取局部相位和频谱").font(.caption).foregroundStyle(.secondary) }
            } header: { Text("测点 · rad") }
            if let archive=model.archive {
                let quality = model.settings.selectedQuality(in:archive)
                InspectorSection("选区采样时间质量") {
                    Text(quality.summary).font(.caption).textSelection(.enabled)
                    if quality.nominalOutliers>0 {
                        Text("\(quality.nominalOutliers) 个帧间隔超出标称时基容差").font(.caption).foregroundStyle(.orange)
                    }
                    if quality.sequenceGaps > 0 {
                        Text("选区内缺少 \(quality.sequenceGaps) 帧").font(.caption).foregroundStyle(.orange)
                    }
                    Toggle("派生分析重采样",isOn:Binding(get:{model.settings.resampleTimebase == true},set:{model.settings.resampleTimebase=$0}))
                        .disabled(!quality.supportsLinearResampling && model.settings.resampleTimebase != true)
                    Text("线性时间重采样仅用于派生分析，原 RAW 与时间戳不变。V4L2 时间戳不等同曝光时刻认证。")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            InspectorSection("处理区间 · 帧") {
                HStack {
                    integer("入点",value:Binding(get:{model.settings.startFrame},set:{model.setInterval(start:$0)}),range:0...max(0,model.settings.endFrame ?? 0))
                    integer("出点",value:Binding(get:{model.settings.endFrame ?? 0},set:{model.setInterval(end:$0)}),range:max(0,model.settings.startFrame)...max(model.settings.startFrame,(model.archive?.count ?? 1)-1))
                }
                Text("帧号从 0 开始，包含入点和出点").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("高级分析",isExpanded:$advanced) {
                Stepper("金字塔尺度 \(model.settings.levels)",value:$model.settings.levels,in:1...8)
                Text("完整片段 · 零相位").font(.caption).foregroundStyle(.secondary)
                if let report=model.currentResult?.result.report,report.measurements.count>1 {
                    Picker("参考点",selection:$model.settings.referencePoint) {
                        Text("选择参考点").tag(Optional<UUID>.none)
                        ForEach(report.measurements) { item in Text(item.point.name).tag(Optional(item.id)) }
                    }
                    Button("计算相对相位") { model.relativePhase() }.disabled(model.settings.referencePoint == nil || model.resultIsStale)
                    if !model.relativePhaseText.isEmpty { Text(model.relativePhaseText).font(.caption).textSelection(.enabled) }
                }
            }
            if let result=model.currentResult {
                InspectorSection("所选结果") {
                    Text("\(result.result.settings.lowHz,specifier:"%.1f")–\(result.result.settings.highHz,specifier:"%.1f") Hz · ×\(result.result.settings.gain,specifier:"%.1f")")
                    Text("\(result.result.report.frameCount) 帧 · 零相位").foregroundStyle(.secondary)
                    Text(result.result.timebase == nil ? "原始时间基准":"派生线性时间重采样").foregroundStyle(.secondary)
                    if model.resultIsStale { Text("参数已修改，待重新处理").foregroundStyle(.orange) }
                }.font(.callout)
            }
            }.padding(14).frame(maxWidth:.infinity,alignment:.leading)
        }.disabled(model.busy).textFieldStyle(.roundedBorder)
    }
    func number(_ name:String,value:Binding<Double>,validation:((Double)->String?)?=nil)->some View {
        VStack(alignment:.leading,spacing:5) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            CommittedNumberField(name:name,value:value,validation:validation)
        }
    }
    func integer(_ name:String,value:Binding<Int>,range:ClosedRange<Int>? = nil)->some View {
        HStack(spacing:5) { Text(name).font(.caption).foregroundStyle(.secondary);CommittedNumberField(name:name,value:Binding(get:{Double(value.wrappedValue)},set:{ if $0 >= Double(Int.min),$0 < Double(Int.max) { value.wrappedValue=Int($0) } }),digits:0,range:range.map { Double($0.lowerBound)...Double($0.upperBound) }) }
    }
    func roiField(_ name:String,value:Int,key:String)->some View {
        integer(name,value:Binding(get:{value},set:{ v in
            guard let r=model.settings.roi else { return }
            let width=Int(model.size.width),height=Int(model.size.height)
            let x=key == "x" ? max(0,min(width-r.width,v)):r.x
            let y=key == "y" ? max(0,min(height-r.height,v)):r.y
            model.setROI(Region(x:x,y:y,width:key == "w" ? max(2,min(width-x,v)):r.width,height:key == "h" ? max(2,min(height-y,v)):r.height))
        }))
    }
}

