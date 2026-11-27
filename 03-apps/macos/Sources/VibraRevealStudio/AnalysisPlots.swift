import SwiftUI
import VibraRevealStudioCore

struct AnalysisPlots: View {
    @ObservedObject var model:StudioModel
    @Binding var expanded:String?
    @State private var overlayFiltered = true
    @State private var showPSD = false
    var body: some View {
        if let measurement=model.currentMeasurement,let result=model.currentResult,let archive=model.archive {
            let resampled=result.result.timebase != nil
            let plotFPS=result.result.report.sampleRate
            let nyquist=model.settings.analysisFPS(in:archive)/2
            VStack(spacing:4) {
                HStack(spacing:10) {
                    Picker("测点",selection:Binding(get:{measurement.id},set:{model.selectedPoint=$0})) {
                        ForEach(result.result.report.measurements) { item in Text(item.point.name).tag(item.id) }
                    }.fixedSize()
                    Toggle("叠加滤后（虚线）",isOn:$overlayFiltered).fixedSize()
                    Picker("频谱",selection:$showPSD) {
                        Text("幅度").tag(false); Text("PSD").tag(true)
                    }.pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    if model.resultIsStale { Text("旧参数结果").font(.caption).foregroundStyle(.orange) }
                }.padding(.horizontal,14).padding(.top,8)
                let band = result.result.report.lowHz...result.result.report.highHz
                let peak = measurement.spectrum.peakFrequency(in:band).map { String(format:"%.3g Hz",$0) } ?? "无"
                let fullPeak = measurement.spectrum.peakFrequencyHz.map { String(format:"%.3g Hz",$0) } ?? "无"
                Text("输入全谱主峰 \(fullPeak) · 结果频带 \(band.lowerBound,specifier:"%.2f")–\(band.upperBound,specifier:"%.2f") Hz · 输入带内主峰 \(peak) · 观察分辨率 Δf = \(measurement.spectrum.observationResolutionHz,specifier:"%.3g") Hz")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if resampled { Text("派生时间；画面按源帧索引对照").font(.caption).foregroundStyle(.secondary).padding(.horizontal,14) }
                HStack(spacing:16) {
                    if expanded != "spectrum" {
                        InteractivePlot(title:"\(measurement.point.name) · \(resampled ? "派生输入局部相位":"输入局部相位")",xUnit:resampled ? "派生时间 / s":"时间 / s",yUnit:"相位 / rad",
                            values:measurement.input,filtered:overlayFiltered ? measurement.filtered:nil,valueUnit:"rad",dataID:"\(result.result.id)-\(measurement.id)-wave",xStart:resampled ? 0:Double(result.result.settings.startFrame)/plotFPS,
                            xEnd:Double((resampled ? 0:result.result.settings.startFrame)+measurement.input.count-1)/plotFPS,
                            color:model.pointColor(measurement.id),band:nil,preview:model.preview,fps:plotFPS,frameOrigin:resampled ? result.result.settings.startFrame:0,
                            onSelect:{ guard !model.busy else{return};model.pause();model.seek((resampled ? result.result.settings.startFrame:0)+Int(($0*plotFPS).rounded())) },onBand:nil,
                            expanded:expanded == "wave",toggle:{ expanded=expanded == "wave" ? nil:"wave" })
                    }
                    if expanded != "wave" {
                        InteractivePlot(title:"\(measurement.point.name) · 输入频谱",xUnit:"频率 / Hz",yUnit:showPSD ? "功率谱密度 / rad²/Hz":"幅度 / rad",
                            values:showPSD ? measurement.spectrum.powerSpectralDensity:measurement.spectrum.amplitude,
                            filtered:overlayFiltered ? (showPSD ? measurement.filteredSpectrum.powerSpectralDensity:measurement.filteredSpectrum.amplitude):nil,
                            valueUnit:showPSD ? "rad²/Hz":"rad",dataID:"\(result.result.id)-\(measurement.id)-spectrum-\(showPSD)",xStart:0,xEnd:measurement.spectrum.frequencyHz.last ?? archive.info.fps/2,
                            color:model.pointColor(measurement.id),band:model.settings.lowHz...max(model.settings.lowHz,model.settings.highHz),preview:nil,fps:plotFPS,frameOrigin:0,
                            onSelect:{ frequency in
                                guard !model.busy else{return}
                                guard nyquist > 0 else {return}
                                let half=min(2,nyquist/10)
                                let step=min(0.01,nyquist/100)
                                model.settings.lowHz=max(step,min(nyquist-2*step,frequency-half))
                                model.settings.highHz=max(model.settings.lowHz+step,min(nyquist-step,frequency+half))
                            },onBand:{ lower,value in
                                guard !model.busy else{return}
                                guard nyquist > 0 else {return}
                                let step=min(0.01,nyquist/100)
                                if lower { model.settings.lowHz=max(step,min(model.settings.highHz-step,value)) }
                                else { model.settings.highHz=min(nyquist-step,max(model.settings.lowHz+step,value)) }
                            },expanded:expanded == "spectrum",toggle:{ expanded=expanded == "spectrum" ? nil:"spectrum" })
                    }
                }.padding(.horizontal,14).padding(.bottom,10)
            }.disabled(model.busy)
        }
    }
}

private struct InteractivePlot: View {
    let title:String,xUnit:String,yUnit:String
    let values:[Double], filtered:[Double]?
    let valueUnit:String
    let dataID:String
    let xStart:Double,xEnd:Double,color:Color,band:ClosedRange<Double>?
    let preview:PreviewState?
    let fps:Double
    let frameOrigin:Int
    let onSelect:(Double)->Void
    let onBand:((Bool,Double)->Void)?
    let expanded:Bool,toggle:()->Void
    @State private var hover:CGPoint?
    @State private var keyboardIndex:Int?
    @StateObject private var drawing=PlotDrawingCache()
    @StateObject private var filteredDrawing=PlotDrawingCache()
    @State private var dragBoundary:Bool?
    private let left=48.0,right=12.0
    var body:some View {
        VStack(alignment:.leading,spacing:4) {
            HStack {
                Text(title).font(.callout.weight(.medium));Spacer()
                Button(action:toggle) { Image(systemName:expanded ? "arrow.down.right.and.arrow.up.left":"arrow.up.left.and.arrow.down.right") }.buttonStyle(.borderless).help(expanded ? "恢复双图":"放大此图")
            }
            HStack { Text(yUnit);Spacer();Text(band.map { String(format:"选频 %.2f–%.2f Hz",$0.lowerBound,$0.upperBound) } ?? "点击曲线定位画面") }.font(.caption).foregroundStyle(.secondary)
            GeometryReader { geometry in
                Canvas { context,size in
                    let rect=CGRect(x:left,y:9,width:max(1,size.width-left-right),height:max(1,size.height-32))
                    drawing.prepare(values:values,identity:dataID,columns:max(1,Int(rect.width)))
                    if let filtered { filteredDrawing.prepare(values:filtered,identity:dataID,columns:max(1,Int(rect.width))) }
                    let minY = band == nil ? min(drawing.minimum,filtered == nil ? drawing.minimum:filteredDrawing.minimum) : 0
                    let maxY = max(drawing.maximum,filtered == nil ? drawing.maximum:filteredDrawing.maximum)
                    let span = max(Double.leastNormalMagnitude,maxY-minY)
                    let spanX=max(1e-8,xEnd-xStart)
                    func position(_ x:Double)->Double { rect.minX+rect.width*(x-xStart)/spanX }
                    var grid=Path()
                    let ticks=rect.width < 280 ? 2:4
                    for i in 0...ticks {
                        let y=rect.minY+rect.height*Double(i)/Double(ticks)
                        grid.move(to:CGPoint(x:rect.minX,y:y));grid.addLine(to:CGPoint(x:rect.maxX,y:y))
                        let x=rect.minX+rect.width*Double(i)/Double(ticks)
                        context.draw(Text(String(format:"%.2f",xStart+spanX*Double(i)/Double(ticks))).font(.system(size:10,design:.monospaced)).foregroundColor(.secondary),at:CGPoint(x:max(24,min(size.width-24,x)),y:rect.maxY+14))
                    }
                    context.stroke(grid,with:.color(.secondary.opacity(0.16)),lineWidth:0.5)
                    if let band {
                        let start=position(band.lowerBound),end=position(band.upperBound)
                        context.fill(Path(CGRect(x:start,y:rect.minY,width:end-start,height:rect.height)),with:.color(.accentColor.opacity(0.12)))
                        for x in [start,end] {
                            var edge=Path();edge.move(to:CGPoint(x:x,y:rect.minY));edge.addLine(to:CGPoint(x:x,y:rect.maxY))
                            context.stroke(edge,with:.color(.accentColor),lineWidth:1)
                            context.fill(Path(roundedRect:CGRect(x:x-3,y:rect.minY,width:6,height:14),cornerRadius:2),with:.color(.accentColor))
                        }
                    }
                    func curve(_ samples:[Double], indices:[Int]) -> Path {
                        var path=Path()
                        guard samples.count > 1 else { return path }
                        for (step,i) in indices.enumerated() {
                            let point=CGPoint(x:rect.minX+rect.width*Double(i)/Double(samples.count-1),y:rect.maxY-rect.height*((samples[i]-minY)/span))
                            if step == 0 { path.move(to:point) } else { path.addLine(to:point) }
                        }
                        return path
                    }
                    context.stroke(curve(values,indices:drawing.indices),with:.color(color),lineWidth:1.25)
                    if let filtered {
                        context.stroke(curve(filtered,indices:filteredDrawing.indices),with:.color(.primary),
                                       style:StrokeStyle(lineWidth:1.25,dash:[4,3]))
                    }
                    for (value,y) in [(maxY,rect.minY),(minY,rect.maxY)] {
                        context.draw(Text(String(format:"%.3g",value)).font(.system(size:10,design:.monospaced)).foregroundColor(.secondary),at:CGPoint(x:22,y:y))
                    }
                    if let hover,!values.isEmpty {
                        let fraction=max(0,min(1,(hover.x-rect.minX)/rect.width)),i=min(values.count-1,Int((fraction*Double(values.count-1)).rounded()))
                        let x=rect.minX+rect.width*fraction
                        var line=Path();line.move(to:CGPoint(x:x,y:rect.minY));line.addLine(to:CGPoint(x:x,y:rect.maxY))
                        context.stroke(line,with:.color(.secondary),lineWidth:0.5)
                        let label=Text(description(at:i)).font(.system(size:11,design:.monospaced)).foregroundColor(.primary)
                        context.draw(label,at:CGPoint(x:rect.midX,y:rect.minY+12))
                    }
                }.overlay {
                    if let preview {
                        PlotPlayhead(preview:preview,fps:fps,frameOrigin:frameOrigin,xStart:xStart,xEnd:xEnd,left:left,right:right)
                            .allowsHitTesting(false)
                    }
                }.contentShape(Rectangle()).onContinuousHover { phase in
                    if case .active(let location)=phase { hover=location } else { hover=nil }
                }.gesture(DragGesture(minimumDistance:0).onChanged { event in
                    hover=event.location
                    let width=max(1,geometry.size.width-left-right),span=max(1e-8,xEnd-xStart)
                    let value=xStart+max(0,min(1,(event.location.x-left)/width))*span
                    if dragBoundary == nil,let band {
                        let lo=left+width*(band.lowerBound-xStart)/span,hi=left+width*(band.upperBound-xStart)/span
                        if abs(event.startLocation.x-lo)<10 { dragBoundary=true }
                        else if abs(event.startLocation.x-hi)<10 { dragBoundary=false }
                    }
                    if let lower=dragBoundary { onBand?(lower,value) }
                    else if band == nil { onSelect(value) }
                }.onEnded { event in
                    if dragBoundary == nil,band != nil {
                        onSelect(xStart+max(0,min(1,(event.location.x-left)/max(1,geometry.size.width-left-right)))*(xEnd-xStart))
                    }
                    dragBoundary=nil
                }).focusable()
                    .onMoveCommand { direction in
                        switch direction {
                        case .left: moveSample(-1)
                        case .right: moveSample(1)
                        case .up: moveSample(10)
                        case .down: moveSample(-10)
                        @unknown default: break
                        }
                    }
                    .accessibilityElement(children:.ignore)
                    .accessibilityLabel("\(title)，\(yUnit)，\(xUnit)")
                    .accessibilityValue(sampleDescription)
                    .accessibilityAdjustableAction { direction in
                        if direction == .increment {moveSample(1)}
                        else if direction == .decrement {moveSample(-1)}
                    }
                    .accessibilityAction(named:Text(band == nil ? "定位到当前样本":"选取当前频率")){ selectSample() }
                    .help("方向键逐样本查看；上/下键移动 10 个样本。使用下方按钮选取。")
            }
            HStack {
                Text(xUnit).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if keyboardIndex != nil,!values.isEmpty {
                    Text(sampleDescription).font(.caption.monospacedDigit()).lineLimit(1)
                    Button(band == nil ? "定位":"选频"){selectSample()}.buttonStyle(.borderless)
                        .accessibilityLabel(band == nil ? "定位到当前样本":"选取当前频率")
                }
            }
        }
    }
    private var selectedIndex:Int {min(max(0,keyboardIndex ?? 0),max(0,values.count-1))}
    private var selectedX:Double {xStart+(xEnd-xStart)*Double(selectedIndex)/Double(max(1,values.count-1))}
    private var sampleDescription:String {
        guard !values.isEmpty else{return "无数据"}
        return description(at:selectedIndex)
    }
    private func description(at index:Int) -> String {
        let x=xStart+(xEnd-xStart)*Double(index)/Double(max(1,values.count-1))
        let original=String(format:"%.3f %@ · 输入 %.4g",x,band == nil ? "s":"Hz",values[index])
        let extra=filtered.flatMap { $0.indices.contains(index) ? String(format:" / 滤后 %.4g",$0[index]) : nil } ?? ""
        return original + extra + " " + valueUnit
    }
    private func moveSample(_ delta:Int){
        guard !values.isEmpty else{return}
        keyboardIndex=min(values.count-1,max(0,selectedIndex+delta))
    }
    private func selectSample(){guard !values.isEmpty else{return};onSelect(selectedX)}
}

/// Not published: Canvas owns display invalidation. Hover/playhead updates reuse
/// the same envelope and bounds rather than rescanning every analytical sample.
private final class PlotDrawingCache:ObservableObject {
    private var identity="",columns=0
    private(set) var indices:[Int]=[]
    private(set) var minimum=0.0,maximum=1.0
    func prepare(values:[Double],identity:String,columns:Int){
        if self.identity != identity {
            self.identity=identity;self.columns=0
            minimum=values.min() ?? 0;maximum=values.max() ?? 1
        }
        if self.columns != columns {
            self.columns=columns;indices=PlotEnvelope.indices(values:values,pixelColumns:columns)
        }
    }
}

// Only this inexpensive overlay observes playback; the signal and spectrum stay unchanged.
private struct PlotPlayhead: View {
    @ObservedObject var preview: PreviewState
    let fps:Double
    let frameOrigin:Int
    let xStart:Double,xEnd:Double,left:Double,right:Double
    var body:some View {
        Canvas { context,size in
            let time=Double(preview.frameIndex-frameOrigin)/fps
            guard time>=xStart,time<=xEnd else { return }
            let x=left+max(1,size.width-left-right)*(time-xStart)/max(1e-8,xEnd-xStart)
            var path=Path();path.move(to:CGPoint(x:x,y:9));path.addLine(to:CGPoint(x:x,y:max(10,size.height-23)))
            context.stroke(path,with:.color(.primary.opacity(0.5)),style:StrokeStyle(lineWidth:1,dash:[3,3]))
        }
    }
}
