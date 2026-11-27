import SwiftUI
import AppKit
import VibraRevealStudioCore

extension Notification.Name { static let studioCommitNumbers = Notification.Name("VibraRevealStudio.commitNumbers") }

/// Drafts survive intermediate edits; actions explicitly commit and can abort on invalid input.
struct CommittedNumberField: NSViewRepresentable {
    let name:String
    @Binding var value:Double
    var digits=2
    var range:ClosedRange<Double>?
    var validation:((Double)->String?)?
    var onValidityChange:((Bool)->Void)?
    @MainActor private final class CommitRequest:NSObject { var valid=true }
    @MainActor static func commitActiveEdits()->Bool {
        let request=CommitRequest()
        NotificationCenter.default.post(name:.studioCommitNumbers,object:request)
        return request.valid
    }
    func makeCoordinator()->Coordinator { Coordinator(self) }
    func makeNSView(context:Context)->NumberInputView {
        let view=NumberInputView()
        view.input.setAccessibilityLabel(name);view.input.delegate=context.coordinator
        context.coordinator.view=view;context.coordinator.observe();context.coordinator.refresh()
        return view
    }
    func updateNSView(_ view:NumberInputView,context:Context) {
        context.coordinator.parent=self
        if context.coordinator.lastValue != value { context.coordinator.refresh() }
        view.input.isEnabled=context.environment.isEnabled
    }
    final class NumberInputView:NSStackView {
        let input=NSTextField(),errorLabel=NSTextField(wrappingLabelWithString:"")
        init() {
            super.init(frame:.zero)
            orientation = .vertical;alignment = .leading;spacing=3
            input.isBezeled=true;input.bezelStyle = .roundedBezel;input.alignment = .right
            input.font = .monospacedDigitSystemFont(ofSize:NSFont.systemFontSize,weight:.regular)
            input.setContentHuggingPriority(.defaultLow,for:.horizontal)
            input.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            errorLabel.font = .systemFont(ofSize:NSFont.smallSystemFontSize)
            errorLabel.textColor = .systemRed;errorLabel.isHidden=true
            errorLabel.setContentCompressionResistancePriority(.defaultLow,for:.horizontal)
            addArrangedSubview(input);addArrangedSubview(errorLabel)
            input.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
            errorLabel.widthAnchor.constraint(equalTo:widthAnchor).isActive=true
        }
        required init?(coder:NSCoder){fatalError("init(coder:) has not been implemented")}
    }
    @MainActor final class Coordinator:NSObject,NSTextFieldDelegate {
        var parent:CommittedNumberField
        weak var view:NumberInputView?
        var lastValue:Double
        private var invalid=false
        init(_ parent:CommittedNumberField){self.parent=parent;lastValue=parent.value}
        func observe(){NotificationCenter.default.addObserver(self,selector:#selector(commitActive(_:)),name:.studioCommitNumbers,object:nil)}
        deinit{NotificationCenter.default.removeObserver(self)}
        @objc func commitActive(_ notification:Notification) {
            if view?.input.currentEditor() != nil || invalid {
                if !commit(){(notification.object as? CommitRequest)?.valid=false}
            }
        }
        func controlTextDidEndEditing(_ obj:Notification){_ = commit()}
        func control(_ control:NSControl,textView:NSTextView,doCommandBy selector:Selector)->Bool {
            if selector == #selector(NSResponder.insertNewline(_:)){_ = commit();return true}
            if selector == #selector(NSResponder.cancelOperation(_:)){refresh();return true}
            return false
        }
        @discardableResult func commit()->Bool {
            guard let view else{return true}
            let draft=view.input.currentEditor()?.string ?? view.input.stringValue
            do {
                let parsed=try NumericEntry.parse(draft,integer:parent.digits==0,range:parent.range)
                if let message=parent.validation?(parsed){throw NumericEntry.EntryError(message)}
                parent.value=parsed;refresh();return true
            }catch{
                let message=String(describing:error)
                view.errorLabel.stringValue=message;view.errorLabel.isHidden=false
                view.input.setAccessibilityHelp(message+"；按 Escape 恢复上次有效数值");view.input.toolTip=message+"；按 Esc 恢复上次有效数值"
                if !invalid {invalid=true;parent.onValidityChange?(false)}
                return false
            }
        }
        func refresh() {
            lastValue=parent.value
            let text=NumericEntry.format(parent.value,digits:parent.digits)
            view?.input.stringValue=text;view?.input.currentEditor()?.string=text
            view?.errorLabel.isHidden=true;view?.input.setAccessibilityHelp(nil);view?.input.toolTip=nil
            if invalid {invalid=false;parent.onValidityChange?(true)}
        }
    }
}
