import GitKit
import TerminalKit

@MainActor
final class ForgePane: Pane {
  private unowned let ui: TUIApp
  let kind: ForgeKind
  init(ui: TUIApp, kind: ForgeKind) { (self.ui, self.kind) = (ui, kind) }
  var title: String { "Forge" }
  func appear() {}
  func drawList(_ c: inout Canvas, _ r: Rect, focused: Bool) { Draw.centered(&c, r, "Coming next") }
  func drawDetail(_ c: inout Canvas, _ r: Rect, focused: Bool) {}
  func keyList(_ k: Key, page: Int) -> Bool { false }
  func keyDetail(_ k: Key, page: Int) -> Bool { false }
  func hints(detail: Bool) -> [(key: String, label: String)] { [] }
}
