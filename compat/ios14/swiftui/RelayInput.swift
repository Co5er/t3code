import SwiftUI
import UIKit

private struct RelaySubmitKey: EnvironmentKey {
  static let defaultValue: (() -> Void)? = nil
}
private struct RelayReturnKey: EnvironmentKey {
  static let defaultValue: UIReturnKeyType = .default
}
private struct RelayKeyboardKey: EnvironmentKey {
  static let defaultValue: UIKeyboardType = .default
}
private struct RelayCapitalizationKey: EnvironmentKey {
  static let defaultValue: UITextAutocapitalizationType = .sentences
}
private struct RelayTypeKey: EnvironmentKey {
  static let defaultValue: UITextContentType? = nil
}
private struct RelaySelectionKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var relaySubmit: (() -> Void)? {
    get { self[RelaySubmitKey.self] }
    set { self[RelaySubmitKey.self] = newValue }
  }

  var relayReturnKey: UIReturnKeyType {
    get { self[RelayReturnKey.self] }
    set { self[RelayReturnKey.self] = newValue }
  }

  var relayKeyboard: UIKeyboardType {
    get { self[RelayKeyboardKey.self] }
    set { self[RelayKeyboardKey.self] = newValue }
  }

  var relayCapitalization: UITextAutocapitalizationType {
    get { self[RelayCapitalizationKey.self] }
    set { self[RelayCapitalizationKey.self] = newValue }
  }

  var relayContentType: UITextContentType? {
    get { self[RelayTypeKey.self] }
    set { self[RelayTypeKey.self] = newValue }
  }

  var relaySelectable: Bool {
    get { self[RelaySelectionKey.self] }
    set { self[RelaySelectionKey.self] = newValue }
  }
}

extension SubmitLabelType {
  var legacyReturnKey: UIReturnKeyType {
    switch self {
    case .continueLabel: return .continue
    case .done: return .done
    case .go: return .go
    case .join: return .join
    case .next: return .next
    case .return: return .default
    case .route: return .route
    case .search: return .search
    case .send: return .send
    }
  }
}

// The focus request is kept until the UIKit view actually joins a window.
// Updating programmatic text must never echo an editingChanged event.
final class RelayField: UITextField {
  var wantsFocus = false
  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil && wantsFocus { becomeFirstResponder() }
  }
}

struct RelayInput: UIViewRepresentable {
  let value: String
  let placeholder: String
  let secure: Bool
  let maximum: Int?
  let focused: Bool
  var selection: [String: Int]?
  var onSelection: (([String: Int]) -> Void)?
  let onEdit: (String) -> Void
  let onFocus: (Bool) -> Void
  @Environment(\.relayReturnKey) var returnKey
  @Environment(\.relaySubmit) var onSubmit
  @Environment(\.relayKeyboard) var keyboard
  @Environment(\.relayCapitalization) var capitalization
  @Environment(\.relayContentType) var contentType
  @Environment(\.disableAutocorrection) var autocorrectionDisabled

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  func makeUIView(context: Context) -> RelayField {
    let field = RelayField()
    field.isSecureTextEntry = secure
    field.adjustsFontForContentSizeCategory = true
    field.font = .preferredFont(forTextStyle: .body)
    field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    field.delegate = context.coordinator
    field.addTarget(context.coordinator, action: #selector(Coordinator.edited(_:)), for: .editingChanged)
    return field
  }

  func updateUIView(_ field: RelayField, context: Context) {
    let delegate = context.coordinator
    delegate.parent = self
    field.isEnabled = context.environment.isEnabled
    field.placeholder = placeholder
    field.returnKeyType = returnKey
    field.keyboardType = keyboard
    field.autocapitalizationType = secure ? .none : capitalization
    field.autocorrectionType = (secure || autocorrectionDisabled == true) ? .no : .default
    field.textContentType = contentType
    if field.markedTextRange == nil {
      delegate.syncing = true
      if field.text != value { field.text = value }
      if let selection, selection != delegate.lastSelection,
         let start = selection["start"], let end = selection["end"] {
        let offsets = RelayInput.offsets(in: value, start: start, end: end)
        if let first = field.position(from: field.beginningOfDocument, offset: offsets.lowerBound),
           let last = field.position(from: field.beginningOfDocument, offset: offsets.upperBound) {
          field.selectedTextRange = field.textRange(from: first, to: last)
          delegate.lastSelection = selection
        }
      }
      delegate.syncing = false
    }
    field.wantsFocus = focused
    if field.window != nil, field.isFirstResponder != focused {
      if focused { field.becomeFirstResponder() } else { field.resignFirstResponder() }
    }
  }

  // Expo uses Character indices. UIKit uses UTF-16 offsets.
  static func offsets(in value: String, start: Int, end: Int) -> Range<Int> {
    let a = value.prefix(max(0, min(start, end))).utf16.count
    let b = value.prefix(max(0, max(start, end))).utf16.count
    return a..<b
  }

  final class Coordinator: NSObject, UITextFieldDelegate {
    var parent: RelayInput
    var syncing = false
    var lastSelection: [String: Int]?
    init(_ parent: RelayInput) { self.parent = parent }

    @objc func edited(_ field: UITextField) {
      guard field.markedTextRange == nil else { return }
      var text = field.text ?? ""
      if let limit = parent.maximum, text.count > max(0, limit) {
        text = String(text.prefix(max(0, limit)))
        field.text = text
      }
      if parent.value != text { parent.onEdit(text) }
    }

    func textFieldDidBeginEditing(_ field: UITextField) { parent.onFocus(true) }
    func textFieldDidEndEditing(_ field: UITextField) { parent.onFocus(false) }
    func textFieldShouldReturn(_ field: UITextField) -> Bool {
      parent.onSubmit?()
      field.resignFirstResponder()
      return true
    }

    func textFieldDidChangeSelection(_ field: UITextField) {
      guard !syncing, !parent.secure, field.markedTextRange == nil,
            let range = field.selectedTextRange else { return }
      let text = field.text ?? ""
      func index(_ position: UITextPosition) -> Int {
        let offset = field.offset(from: field.beginningOfDocument, to: position)
        return String(decoding: text.utf16.prefix(max(0, offset)), as: UTF16.self).count
      }
      let selection = ["start": index(range.start), "end": index(range.end)]
      if lastSelection != selection {
        lastSelection = selection
        parent.onSelection?(selection)
      }
    }
  }
}

struct RelaySelectableLabel: UIViewRepresentable {
  let text: String
  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.isEditable = false
    view.isSelectable = true
    view.isScrollEnabled = false
    view.backgroundColor = .clear
    view.textContainerInset = .zero
    view.textContainer.lineFragmentPadding = 0
    view.font = .preferredFont(forTextStyle: .body)
    view.adjustsFontForContentSizeCategory = true
    view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    return view
  }
  func updateUIView(_ view: UITextView, context: Context) {
    if view.text != text { view.text = text }
  }
}
