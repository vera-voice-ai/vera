import SwiftUI
import HermesBridge

/// «⚙» on the Mac's road to the core (the chip between the MacBook and the server): the gateway — its state, restart —
/// and the road itself: the core's address and the Cloudflare Access service token the Mac dials it with (typed by the
/// owner; kept in Vera's data, never shown again). A panel in the «Настройки» layer, unfolding from the chip.
struct GatewaySetup: View {
    @State private var setup: SetupModel
    var scrollable = true
    init(board: BoardModel, scrollable: Bool = true) { _setup = State(initialValue: SetupModel(board: board)); self.scrollable = scrollable }

    var body: some View {
        let b = setup.board
        return MaybeScroll(scrollable: scrollable) { VStack(alignment: .leading, spacing: 7) {
            KeyValue(key: "состояние", value: b.gatewayState.title,
                     valueColor: b.gatewayState == .connected ? Theme.ok : Theme.warn)
            KeyValue(key: "версия", value: b.install?.stableTag ?? b.install?.versionLine ?? "—")
            KeyValue(key: "плагин", value: b.pluginState)
            Button("Перезапустить шлюз") { Task { await b.restartGateway() } }
                .disabled(b.gatewayState == .attaching)
            Divider().overlay(.white.opacity(0.1))
            SectionLabel(text: "Cloudflare Access · vera-core", color: Theme.gateway)
            TextField("домен ядра, например core.example.com", text: $setup.coreGatewayDraft)
                .textFieldStyle(.plain).font(.mono(9)).padding(6)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            Button("Сохранить адрес ядра") { setup.saveCoreGateway() }
            if setup.accessConfigured {
                Text("Client ID и Secret хранятся в данных Веры на этом Маке, доступны только тебе.")
                    .font(.system(size: 9)).foregroundStyle(.white.opacity(0.5))
                HStack {
                    Button("Заменить") { setup.accessClientIdDraft = ""; setup.accessClientSecretDraft = "" }
                    Button("Удалить") { setup.clearCoreAccess() }
                }
            }
            SecureField("Client ID", text: $setup.accessClientIdDraft)
                .textFieldStyle(.plain).font(.mono(9)).padding(6)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            SecureField("Client Secret", text: $setup.accessClientSecretDraft)
                .textFieldStyle(.plain).font(.mono(9)).padding(6)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
            Button("Сохранить и подключить") { setup.saveCoreAccess() }
                .disabled(setup.accessClientIdDraft.isEmpty || setup.accessClientSecretDraft.isEmpty)
        } .padding(16) }
        .frame(minWidth: 380, maxWidth: .infinity, minHeight: 300, maxHeight: .infinity, alignment: .topLeading)
        .task { await setup.load() }
    }
}
