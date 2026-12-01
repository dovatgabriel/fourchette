import GitKit
import TerminalKit

@MainActor
final class ChangesPane: Pane {
  private unowned let ui: TUIApp
  init(ui: TUIApp) { self.ui = ui }
  var title: String { "ChangesPane" }
  func appear() {}
  func drawList(_ c: inout Canvas, _ r: Rect, focused: Bool) { Draw.centered(&c, r, "Coming next") }
  func drawDetail(_ c: inout Canvas, _ r: Rect, focused: Bool) {}
  func keyList(_ k: Key, page: Int) -> Bool { false }
  func keyDetail(_ k: Key, page: Int) -> Bool { false }
  func hints(detail: Bool) -> [(key: String, label: String)] { [] }
}
