import SwiftUI
import MetalKit
import VibraRevealBackend

struct MetalImage: NSViewRepresentable {
    let pixels: [Float]
    let width: Int, height: Int
    let identity: UUID
    func makeCoordinator() -> Renderer { Renderer() }
    func makeNSView(context: Context) -> MTKView {
        let view = MTKView(frame:.zero,device:context.coordinator.device)
        view.isPaused = true; view.enableSetNeedsDisplay = true; view.framebufferOnly = true
        view.colorPixelFormat = .bgra8Unorm; view.clearColor = MTLClearColorMake(0.05,0.055,0.065,1)
        view.delegate = context.coordinator
        view.setAccessibilityLabel("Metal 视频画布")
        return view
    }
    func updateNSView(_ view: MTKView, context: Context) {
        if context.coordinator.update(pixels:pixels,width:width,height:height,identity:identity) {
            view.needsDisplay = true
        }
    }
    final class Renderer: NSObject, MTKViewDelegate {
        let device = MTLCreateSystemDefaultDevice()
        private var queue: MTLCommandQueue?, pipeline: MTLRenderPipelineState?, texture: MTLTexture?, identity: UUID?
        override init() {
            super.init()
            guard let device else { return }; queue = device.makeCommandQueue()
            let shader = """
            #include <metal_stdlib>
            using namespace metal;
            struct Vertex { float4 position [[position]]; float2 uv; };
            vertex Vertex imageVertex(uint id [[vertex_id]]) {
                float2 p[3] = {float2(-1,-1),float2(3,-1),float2(-1,3)};
                Vertex v; v.position=float4(p[id],0,1); v.uv=float2((p[id].x+1)*0.5,1-(p[id].y+1)*0.5); return v;
            }
            fragment float4 imageFragment(Vertex v [[stage_in]], texture2d<float> image [[texture(0)]]) {
                constexpr sampler s(address::clamp_to_edge,filter::linear);
                float value=clamp(image.sample(s,v.uv).r,0.0f,1.0f); return float4(value,value,value,1);
            }
            """
            do {
                let library = try device.makeLibrary(source:shader,options:nil)
                let desc = MTLRenderPipelineDescriptor(); desc.vertexFunction = library.makeFunction(name:"imageVertex")
                desc.fragmentFunction = library.makeFunction(name:"imageFragment"); desc.colorAttachments[0].pixelFormat = .bgra8Unorm
                pipeline = try device.makeRenderPipelineState(descriptor:desc)
            } catch { NSLog("Metal canvas: %@",String(describing:error)) }
        }
        func update(pixels: [Float], width: Int, height: Int, identity: UUID) -> Bool {
            guard identity != self.identity, width > 0, height > 0, pixels.count == width*height, let device else { return false }
            if texture?.width != width || texture?.height != height {
                let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.r32Float,width:width,height:height,mipmapped:false)
                descriptor.usage = .shaderRead; descriptor.storageMode = .shared; texture = device.makeTexture(descriptor:descriptor)
            }
            pixels.withUnsafeBytes { bytes in
                texture?.replace(region:MTLRegionMake2D(0,0,width,height),mipmapLevel:0,withBytes:bytes.baseAddress!,bytesPerRow:width*4)
            }
            self.identity = identity
            return true
        }
        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}
        func draw(in view: MTKView) {
            guard let pass = view.currentRenderPassDescriptor, let drawable = view.currentDrawable,
                  let buffer = queue?.makeCommandBuffer(), let encoder = buffer.makeRenderCommandEncoder(descriptor:pass) else { return }
            if let texture, let pipeline {
                encoder.setRenderPipelineState(pipeline); encoder.setFragmentTexture(texture,index:0)
                encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
            }
            encoder.endEncoding(); buffer.present(drawable); buffer.commit()
        }
    }
}

struct VideoCanvas: View {
    @ObservedObject var model: StudioModel
    let result: Bool
    @ObservedObject private var preview: PreviewState
    init(model: StudioModel, result: Bool) {
        self.model=model; self.result=result; self.preview=model.preview
    }
    @State private var dragOrigin: Region?
    var resultLabel:String {
        guard let store=model.currentResult else { return "无放大结果" }
        let local=model.frameIndex-store.result.settings.startFrame
        if local < 0 || local >= store.result.report.frameCount { return "区间外 · 原始画面" }
        return model.resultIsStale ? "所选结果 · 旧参数":"放大结果 · 零相位"
    }
    var body: some View {
        GeometryReader { geometry in
            let source = model.size
            let scale = min(geometry.size.width/source.width,geometry.size.height/source.height)
            let width = source.width*scale, height = source.height*scale
            ZStack(alignment:.topLeading) {
                Color.black.opacity(0.8)
                ZStack(alignment:.topLeading) {
                    MetalImage(pixels:result ? model.amplified:model.original,width:Int(source.width),height:Int(source.height),identity:model.displayID)
                    if let roi = (result ? model.currentResult?.result.settings.roi : model.settings.roi) {
                        Rectangle().stroke(Color.accentColor,lineWidth:1.5)
                            .background(Color.accentColor.opacity(0.04))
                            .frame(width:CGFloat(roi.width)*scale,height:CGFloat(roi.height)*scale)
                            .offset(x:CGFloat(roi.x)*scale,y:CGFloat(roi.y)*scale)
                            .allowsHitTesting(false)
                    }
                    ForEach(result ? (model.currentResult?.result.settings.points ?? []) : model.settings.points) { point in
                        HStack(spacing:3) {
                            Image(systemName:"plus.circle.fill").font(.system(size:15))
                            Text(point.name).font(.system(size:10,weight:.semibold,design:.monospaced))
                        }.foregroundStyle(model.pointColor(point.id))
                            .scaleEffect(point.id == model.selectedPoint ? 1.15:1,anchor:.leading)
                            .shadow(color:.black,radius:2)
                            .offset(x:CGFloat(point.x)*scale-7,y:CGFloat(point.y)*scale-7).allowsHitTesting(false)
                    }
                    Rectangle().fill(Color.clear).contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance:0).onChanged { gesture in
                            guard !result, !model.addingPoint, !model.busy, let roi = model.settings.roi else { return }
                            let start = gesture.startLocation
                            if dragOrigin == nil {
                                guard start.x >= CGFloat(roi.x)*scale, start.x <= CGFloat(roi.x+roi.width)*scale,
                                      start.y >= CGFloat(roi.y)*scale, start.y <= CGFloat(roi.y+roi.height)*scale else { return }
                                dragOrigin = roi
                            }
                            if let base = dragOrigin {
                                model.setROI(Region(x:max(0,min(Int(source.width)-base.width,base.x+Int(gesture.translation.width/scale))),
                                                    y:max(0,min(Int(source.height)-base.height,base.y+Int(gesture.translation.height/scale))),width:base.width,height:base.height))
                            }
                        }.onEnded { gesture in
                            if model.addingPoint && !result && !model.busy {
                                model.addPoint(x:max(0,min(Int(source.width)-1,Int(gesture.location.x/scale))),
                                               y:max(0,min(Int(source.height)-1,Int(gesture.location.y/scale))))
                            }
                            if !model.addingPoint && abs(gesture.translation.width)<3 && abs(gesture.translation.height)<3 {
                                let points=result ? (model.currentResult?.result.settings.points ?? []):model.settings.points
                                if let point=points.min(by:{ hypot(CGFloat($0.x)*scale-gesture.location.x,CGFloat($0.y)*scale-gesture.location.y)<hypot(CGFloat($1.x)*scale-gesture.location.x,CGFloat($1.y)*scale-gesture.location.y) }),hypot(CGFloat(point.x)*scale-gesture.location.x,CGFloat(point.y)*scale-gesture.location.y)<20 { model.selectedPoint=point.id }
                            }
                            dragOrigin = nil
                        })
                        .accessibilityLabel("视频区域；使用检查器输入 ROI 坐标或添加测点")
                }.frame(width:width,height:height).position(x:geometry.size.width/2,y:geometry.size.height/2)
                Text(result ? resultLabel : "原始采样")
                    .font(.caption).padding(6).background(.black.opacity(0.65)).clipShape(RoundedRectangle(cornerRadius:4))
                    .foregroundStyle(.white).padding(10)
            }
        }
    }
}
