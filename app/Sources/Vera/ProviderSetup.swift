import SwiftUI
import HermesBridge

/// «⚙ настроить» on the provider tile: Hermes' provider, key and model (what the separate «Настройка» window was),
/// as a panel in the board's second layer, unfolding from the tile (a sheet where there is no layer): it stays while
/// the owner switches to a browser to copy the key. Owns its setup model while open.
struct ProviderSetup: View {
    @State private var setup: SetupModel
    var done: () -> Void
    init(board: BoardModel, done: @escaping () -> Void) { _setup = State(initialValue: SetupModel(board: board)); self.done = done }
    var body: some View {
        VStack(spacing: 0) {
            ScrollView { SetupView(setup: setup) }
            HStack { Spacer(); Button("Готово") { done() }.keyboardShortcut(.cancelAction) }.padding(12)
        }
        .frame(minWidth: 600, maxWidth: .infinity, minHeight: 400, maxHeight: .infinity)
    }
}
