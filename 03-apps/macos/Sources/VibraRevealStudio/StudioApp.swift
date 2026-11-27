import SwiftUI
import AppKit
import VibraRevealBackend

@main struct VibraRevealStudioApp: App {
    @NSApplicationDelegateAdaptor(StudioLifecycle.self) private var lifecycle
    @StateObject private var model = StudioModel()
    @AppStorage("studioAppearance") private var appearance = "system"
    var body: some Scene {
        Window("VibraReveal Studio", id:"main") {
            StudioWorkspace(model:model)
                .frame(minWidth:900,minHeight:620)
                .onAppear {
                    lifecycle.model=model
                    NSApp.setActivationPolicy(.regular); NSApp.activate(ignoringOtherApps:true)
                    if let position = CommandLine.arguments.firstIndex(of:"--open"), CommandLine.arguments.count > position+1 {
                        model.open(URL(fileURLWithPath:CommandLine.arguments[position+1]))
                    }
                }
                .onOpenURL { model.open($0) }
                .onDisappear { model.pause();if model.busy { model.cancel() } }
                .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        }
        .defaultSize(width:1440,height:920)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing:.newItem) {
                Button("导入录像或打开工程…") { model.openPanel() }.keyboardShortcut("o")
                Button("保存工程…") { model.saveProject() }.keyboardShortcut("s").disabled(model.archive == nil || model.busy || model.captureActive)
            }
            CommandMenu("分析") {
                Button("完整片段零相位处理") { model.process() }.keyboardShortcut("r").disabled(!model.canAnalyze)
                Button("取消任务") { model.cancel() }.keyboardShortcut(".").disabled(!model.canCancelOperation)
                Button("导出放大视频…") { model.exportMovie() }.disabled(!model.canAnalyze || model.currentResult == nil)
                Button("导出当前画面 PNG…") { model.exportPNG() }.disabled(!model.canAnalyze)
                Button("导出分析报告 PDF…") { model.exportReport() }.disabled(!model.canAnalyze || model.currentResult == nil)
                Button("导出测点 CSV…") { model.exportCSV() }.disabled(!model.canAnalyze || model.currentResult == nil)
                Button("转换为无损压缩归档…") { model.convertArchive() }.disabled(model.archive == nil || model.busy || model.captureActive)
            }
            CommandMenu("外观") {
                Picker("外观",selection:$appearance) { Text("跟随系统").tag("system");Text("深色").tag("dark");Text("浅色").tag("light") }
            }
            CommandMenu("播放") {
                Button("播放 / 暂停") { model.togglePlay() }.keyboardShortcut(.space,modifiers:[]).disabled(!model.canAnalyze)
                Button("上一帧") { model.pause(); model.seek(model.frameIndex-1) }.keyboardShortcut(.leftArrow,modifiers:[]).disabled(!model.canAnalyze)
                Button("下一帧") { model.pause(); model.seek(model.frameIndex+1) }.keyboardShortcut(.rightArrow,modifiers:[]).disabled(!model.canAnalyze)
            }
        }
    }
}

@MainActor final class StudioLifecycle: NSObject, NSApplicationDelegate {
    weak var model:StudioModel?
    private var terminating=false
    func applicationShouldTerminate(_ sender:NSApplication)->NSApplication.TerminateReply {
        guard let model else { return .terminateNow }
        if terminating { return .terminateLater }
        guard CommittedNumberField.commitActiveEdits() else { return .terminateCancel }
        if model.dirty {
            let alert=NSAlert();alert.messageText="保存工程更改？";alert.informativeText="尚未保存的参数、测点与分析结果会在退出时丢失。"
            alert.addButton(withTitle:"保存…");alert.addButton(withTitle:"取消");alert.addButton(withTitle:"不保存")
            let choice=alert.runModal()
            if choice == .alertFirstButtonReturn { model.saveProject(onSaved:{ NSApp.terminate(nil) });return .terminateCancel }
            if choice == .alertSecondButtonReturn { return .terminateCancel }
        }
        terminating=true
        model.shutdown { sender.reply(toApplicationShouldTerminate:true) }
        return .terminateLater
    }
}
