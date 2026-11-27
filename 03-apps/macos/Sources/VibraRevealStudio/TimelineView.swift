import SwiftUI

struct TimelineView: View {
    @ObservedObject var model: StudioModel
    @ObservedObject private var preview: PreviewState
    init(model: StudioModel) { self.model=model; self.preview=model.preview }
    @State private var dragTarget: String?
    private let inset=16.0
    var body: some View {
        if let archive=model.archive {
            VStack(spacing:6) {
                HStack(spacing:12) {
                    Button { model.pause();model.seek(model.frameIndex-1) } label: { Image(systemName:"chevron.left") }.accessibilityLabel("上一帧").help("上一帧 ←")
                    Button { model.togglePlay() } label: { Image(systemName:model.playing ? "pause.fill":"play.fill") }.accessibilityLabel(model.playing ? "暂停":"播放").help("播放 / 暂停 空格")
                    Button { model.pause();model.seek(model.frameIndex+1) } label: { Image(systemName:"chevron.right") }.accessibilityLabel("下一帧").help("下一帧 →")
                    Text("标称 \(Double(model.frameIndex)/archive.info.fps,specifier:"%.3f") s").monospacedDigit().help("按归档标称采样率换算的时间；原始采集时间戳独立保留")
                    Text("\(model.frameIndex+1) / \(archive.count)").monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    if !archive.timing.discontinuities.isEmpty {
                        let segment = archive.timing.uniformSegment(containing:model.frameIndex)
                        Button("选连续段") {
                            if let segment {
                                var settings = model.settings
                                settings.startFrame = segment.lowerBound
                                settings.endFrame = segment.upperBound
                                model.settings = settings
                            }
                        }.disabled((segment?.count ?? 0) < 4)
                        .help("选取播放头所在的连续区段，至少 4 帧。橙色刻度表示异常帧间隔。")
                    }
                    Button("设入点") { model.setInterval(start:model.frameIndex) }.help("将当前帧设为处理入点")
                    Button("设出点") { model.setInterval(end:model.frameIndex) }.help("将当前帧设为处理出点")
                    Picker("速度",selection:$model.speed) {
                        ForEach([0.1,0.25,0.5,1.0],id:\.self) { Text("\($0,specifier:"%.2g")×").tag($0) }
                    }.labelsHidden().frame(width:74).onChange(of:model.speed) { _ in model.pause() }
                }.font(.callout).buttonStyle(.borderless).controlSize(.small).padding(.horizontal,14)
                GeometryReader { geometry in
                    let width=max(1,geometry.size.width-2*inset), last=max(1,archive.count-1)
                    let startX=inset+width*Double(model.settings.startFrame)/Double(last)
                    let endX=inset+width*Double(model.settings.endFrame ?? last)/Double(last)
                    Canvas { context,size in
                        let track=CGRect(x:inset,y:26,width:width,height:10)
                        context.fill(Path(roundedRect:track,cornerRadius:3),with:.color(.secondary.opacity(0.12)))
                        context.fill(Path(CGRect(x:startX,y:26,width:max(1,endX-startX),height:10)),with:.color(.accentColor.opacity(0.25)))
                        if !archive.timing.discontinuities.isEmpty {
                            var marks = Path()
                            for column in archive.timing.markerColumns(width:max(1,Int(width))) {
                                let x = inset + CGFloat(column)
                                marks.move(to:CGPoint(x:x,y:22)); marks.addLine(to:CGPoint(x:x,y:39))
                            }
                            context.stroke(marks,with:.color(.orange),lineWidth:1.5)
                        }
                        for i in 0...4 {
                            let x=inset+width*Double(i)/4
                            var tick=Path();tick.move(to:CGPoint(x:x,y:23));tick.addLine(to:CGPoint(x:x,y:39))
                            context.stroke(tick,with:.color(.secondary.opacity(0.4)),lineWidth:0.5)
                            context.draw(Text(String(format:"%.2f s",Double(last)*Double(i)/4/archive.info.fps)).font(.system(size:10,design:.monospaced)).foregroundColor(.secondary),at:CGPoint(x:max(25,min(size.width-25,x)),y:10))
                        }
                        for x in [startX,endX] { context.fill(Path(roundedRect:CGRect(x:x-3,y:23,width:6,height:17),cornerRadius:2),with:.color(.accentColor)) }
                        let x=inset+width*Double(model.frameIndex)/Double(last)
                        var playhead=Path();playhead.move(to:CGPoint(x:x,y:20));playhead.addLine(to:CGPoint(x:x,y:46))
                        context.stroke(playhead,with:.color(.primary),lineWidth:1.5)
                        context.fill(Path(ellipseIn:CGRect(x:x-3,y:18,width:6,height:6)),with:.color(.primary))
                    }.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { event in
                        if dragTarget == nil {
                            dragTarget=abs(event.startLocation.x-startX)<9 ? "start":abs(event.startLocation.x-endX)<9 ? "end":"playhead"
                        }
                        let index=Int((max(0,min(width,event.location.x-inset))/width*Double(last)).rounded())
                        model.pause()
                        if dragTarget == "start" { model.setInterval(start:index) }
                        else if dragTarget == "end" { model.setInterval(end:index) }
                        else { model.seek(index) }
                    }.onEnded { _ in dragTarget=nil })
                    .accessibilityElement().accessibilityLabel("时间线，当前第 \(model.frameIndex) 帧，入点 \(model.settings.startFrame)，出点 \(model.settings.endFrame ?? last)")
                    .accessibilityAdjustableAction { direction in
                        if direction == .increment { model.seek(model.frameIndex+1) }
                        else if direction == .decrement { model.seek(model.frameIndex-1) }
                    }
                    .help("拖动细线定位；拖动蓝色左右边界设置处理区间。使用方向键逐帧。")
                }.frame(height:48)
            }.padding(.top,10).padding(.bottom,2).disabled(model.busy)
        }
    }
}
