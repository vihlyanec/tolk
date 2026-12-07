import SwiftUI
import TaktCore
import UIKit

struct PhoneSmartTitleField: UIViewRepresentable {
    let text: String
    let tokens: [QuickToken]
    @Binding var isFocused: Bool
    let placeholder: String
    let maximumLines: Int
    let accessibilityIdentifier: String
    let onEdit: (String, NSRange, Bool) -> (text: String, selection: NSRange)
    let onBackspace: (String, NSRange) -> Bool

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> TitleTextView {
        let editor = TitleTextView()
        let coordinator = context.coordinator
        editor.delegate = coordinator
        editor.beforeBackspace = { [weak coordinator] in coordinator?.parent.onBackspace($0, $1) ?? false }
        editor.willMark = { [weak coordinator] in coordinator?.startComposition() }
        editor.didUnmark = { [weak coordinator] editor in coordinator?.settleComposition(in: editor) }
        editor.text = text
        editor.selectedRange = NSRange(location: text.utf16.count, length: 0)
        coordinator.update(editor)
        return editor
    }

    func updateUIView(_ editor: TitleTextView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.update(editor)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: TitleTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let font = uiView.titleFont
        let insets = uiView.textContainerInset
        let value = uiView.text ?? ""
        let measuring = value.isEmpty ? placeholder : value + (value.hasSuffix("\n") ? " " : "")
        let bounds = (measuring as NSString).boundingRect(
            with: CGSize(width: max(1, width - insets.left - insets.right), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading], attributes: [.font: font], context: nil
        )
        let line = font.lineHeight
        let height = min(max(line, bounds.height), line * CGFloat(max(1, maximumLines)))
        return CGSize(width: width, height: ceil(height + insets.top + insets.bottom))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: PhoneSmartTitleField
        private var updating = false
        private var composing = false
        private var expectedBoundary: (text: String, caret: Int)?
        private var lastSubmitted: String
        private var lastStyledText: String?
        private var lastStyledTokens: [QuickToken] = []

        init(_ parent: PhoneSmartTitleField) {
            self.parent = parent
            lastSubmitted = parent.text
        }

        func update(_ editor: TitleTextView) {
            editor.placeholder = parent.placeholder
            editor.accessibilityIdentifier = parent.accessibilityIdentifier
            editor.wantsFocus = parent.isFocused
            guard !editor.isComposing, !composing else { return }
            let current = editor.text ?? ""
            if !Self.sameText(current, parent.text) {
                install(parent.text, selection: Self.remap(editor.selectedRange, from: current, to: parent.text), in: editor)
            }
            lastSubmitted = parent.text
            style(editor)
        }

        func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
            expectedBoundary = nil
            guard !updating, let editor = textView as? TitleTextView, !editor.isComposing,
                  text == " ", editor.undoManager?.isUndoing != true, editor.undoManager?.isRedoing != true else { return true }
            let source = (editor.text ?? "") as NSString
            guard Self.valid(range, length: source.length) else { return true }
            expectedBoundary = (source.replacingCharacters(in: range, with: text), range.location + text.utf16.count)
            return true
        }

        func textViewDidChange(_ textView: UITextView) {
            guard !updating, let editor = textView as? TitleTextView else { return }
            editor.refreshPlaceholder()
            if editor.isComposing {
                composing = true
                expectedBoundary = nil
                return
            }
            let boundary = expectedBoundary.flatMap { expected in
                !composing && Self.sameText(expected.text, editor.text ?? "") ? expected : nil
            }
            composing = false
            expectedBoundary = nil
            let selection = boundary.map { NSRange(location: $0.caret, length: 0) } ?? editor.selectedRange
            submit(editor, selection: selection, insertedBoundary: boundary != nil)
        }

        func textViewDidChangeSelection(_ textView: UITextView) {
            guard let editor = textView as? TitleTextView else { return }
            settleComposition(in: editor)
        }

        func textViewDidBeginEditing(_ textView: UITextView) {
            if !parent.isFocused { parent.isFocused = true }
        }

        func textViewDidEndEditing(_ textView: UITextView) {
            if let editor = textView as? TitleTextView {
                if editor.markedTextRange != nil { editor.unmarkText() }
                settleComposition(in: editor)
            }
            if parent.isFocused { parent.isFocused = false }
        }

        func startComposition() {
            composing = true
            expectedBoundary = nil
        }

        func settleComposition(in editor: TitleTextView) {
            guard !updating, composing, !editor.isComposing else { return }
            composing = false
            expectedBoundary = nil
            submit(editor, selection: editor.selectedRange, insertedBoundary: false)
        }

        private func submit(_ editor: TitleTextView, selection: NSRange, insertedBoundary: Bool) {
            let value = editor.text ?? ""
            guard !Self.sameText(value, lastSubmitted) else { return }
            let result = parent.onEdit(value, selection, insertedBoundary)
            lastSubmitted = result.text
            install(result.text, selection: result.selection, in: editor)
            style(editor)
        }

        private func install(_ value: String, selection: NSRange, in editor: TitleTextView) {
            updating = true
            defer { updating = false }
            if !Self.sameText(editor.text ?? "", value) {
                editor.text = value
                // UIKit cannot restore task metadata along with text consumed by a command.
                editor.undoManager?.removeAllActions()
                lastStyledText = nil
            }
            let length = value.utf16.count
            let start = max(0, min(selection.location, length))
            let safe = NSRange(location: start, length: max(0, min(selection.length, length - start)))
            if editor.selectedRange != safe { editor.selectedRange = safe }
            editor.refreshPlaceholder()
        }

        private func style(_ editor: TitleTextView) {
            let value = editor.text ?? ""
            let tokens = Self.sameText(value, parent.text) ? parent.tokens : []
            guard lastStyledText.map({ Self.sameText(value, $0) }) != true || tokens != lastStyledTokens else { return }
            lastStyledText = value
            lastStyledTokens = tokens
            updating = true
            let selection = editor.selectedRange
            let storage = editor.textStorage
            let undo = editor.undoManager
            undo?.disableUndoRegistration()
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: UIColor.label, range: NSRange(location: 0, length: storage.length))
            let source = value as NSString
            for token in tokens where Self.valid(token.range, length: storage.length) && source.substring(with: token.range) == token.value {
                storage.addAttribute(.foregroundColor, value: Self.color(token.kind), range: token.range)
            }
            storage.endEditing()
            undo?.enableUndoRegistration()
            if editor.selectedRange != selection { editor.selectedRange = selection }
            editor.typingAttributes[.foregroundColor] = UIColor.label
            updating = false
        }

        private static func valid(_ range: NSRange, length: Int) -> Bool {
            range.location >= 0 && range.length >= 0 && range.location <= length && range.length <= length - range.location
        }

        private static func sameText(_ first: String, _ second: String) -> Bool {
            first.utf16.elementsEqual(second.utf16)
        }

        private static func color(_ kind: QuickTokenKind) -> UIColor {
            switch kind {
            case .project: shade(light: 0x2354B7, dark: 0x84ACFF)
            case .tag: shade(light: 0x6E34A2, dark: 0xCCA9FF)
            case .priority: UIColor(phoneAccent)
            case .date: shade(light: 0x16744B, dark: 0x5BD6A2)
            case .time: shade(light: 0x2354B7, dark: 0x84ACFF)
            case .duration: shade(light: 0x176E76, dark: 0x68D1D8)
            }
        }

        private static func shade(light: Int, dark: Int) -> UIColor {
            UIColor { traits in
                let hex = traits.userInterfaceStyle == .dark ? dark : light
                return UIColor(red: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                               blue: CGFloat(hex & 255) / 255, alpha: 1)
            }
        }

        private static func remap(_ range: NSRange, from old: String, to new: String) -> NSRange {
            let before = Array(old.utf16), after = Array(new.utf16)
            guard valid(range, length: before.count) else { return NSRange(location: after.count, length: 0) }
            var prefix = 0, suffix = 0
            while prefix < min(before.count, after.count), before[prefix] == after[prefix] { prefix += 1 }
            while suffix < min(before.count, after.count) - prefix,
                  before[before.count - 1 - suffix] == after[after.count - 1 - suffix] { suffix += 1 }
            func position(_ index: Int) -> Int {
                if index == before.count { return after.count }
                if index <= prefix { return index }
                if index >= before.count - suffix { return index + after.count - before.count }
                return after.count - suffix
            }
            let start = position(range.location), end = position(NSMaxRange(range))
            return NSRange(location: start, length: end - start)
        }
    }

    final class TitleTextView: UITextView {
        var beforeBackspace: ((String, NSRange) -> Bool)?
        var willMark: (() -> Void)?
        var didUnmark: ((TitleTextView) -> Void)?
        var wantsFocus = false { didSet { if oldValue != wantsFocus { scheduleFocus() } } }
        var placeholder = "" {
            didSet {
                guard oldValue != placeholder else { return }
                hint.text = placeholder
                accessibilityLabel = placeholder
                setNeedsLayout()
            }
        }
        var titleFont: UIFont { font ?? UIFont.preferredFont(forTextStyle: .title3) }
        var isComposing: Bool { settingMarkedText || markedTextRange != nil }
        override var undoManager: UndoManager? { titleUndoManager }

        private let hint = UILabel()
        private let titleUndoManager = UndoManager()
        private var settingMarkedText = false
        private var focusScheduled = false

        init() {
            super.init(frame: .zero, textContainer: nil)
            backgroundColor = .clear
            textColor = .label
            tintColor = UIColor(phoneAccent)
            textContainerInset = UIEdgeInsets(top: 10, left: 0, bottom: 10, right: 0)
            textContainer.lineFragmentPadding = 0
            showsVerticalScrollIndicator = false
            smartQuotesType = .no
            smartDashesType = .no
            allowsEditingTextAttributes = false
            setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            hint.textColor = .secondaryLabel
            hint.isAccessibilityElement = false
            hint.isUserInteractionEnabled = false
            hint.numberOfLines = 0
            addSubview(hint)
            updateFont()
            registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: TitleTextView, _) in
                view.updateFont()
            }
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            scheduleFocus()
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            refreshPlaceholder()
            let inset = textContainerInset
            let width = max(0, bounds.width - inset.left - inset.right)
            let height = hint.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
            hint.frame = CGRect(x: inset.left, y: inset.top, width: width, height: height)
        }

        override func setMarkedText(_ markedText: String?, selectedRange: NSRange) {
            settingMarkedText = true
            if markedText != nil { willMark?() }
            super.setMarkedText(markedText, selectedRange: selectedRange)
            settingMarkedText = false
            if !isComposing { didUnmark?(self) }
        }

        override func unmarkText() {
            super.unmarkText()
            didUnmark?(self)
        }

        override func deleteBackward() {
            if !isComposing, selectedRange.length == 0, beforeBackspace?(text ?? "", selectedRange) == true { return }
            super.deleteBackward()
        }

        func refreshPlaceholder() { hint.isHidden = !text.isEmpty }

        private func updateFont() {
            let base = UIFont.systemFont(ofSize: 20, weight: .semibold)
            font = UIFontMetrics(forTextStyle: .title3).scaledFont(for: base, compatibleWith: traitCollection)
            hint.font = font
            invalidateIntrinsicContentSize()
            setNeedsLayout()
        }

        private func scheduleFocus() {
            guard window != nil, wantsFocus != isFirstResponder, !focusScheduled else { return }
            focusScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.focusScheduled = false
                guard self.window != nil else { return }
                if self.wantsFocus && !self.isFirstResponder { self.becomeFirstResponder() }
                else if !self.wantsFocus && self.isFirstResponder { self.resignFirstResponder() }
            }
        }
    }
}
