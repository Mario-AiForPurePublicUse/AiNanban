import SwiftUI

@main
struct AiNanBanApp: App {
    private let driver: LocallyAIDriver
    @State private var chat: ChatStore

    init() {
        let driver = LocallyAIDriver()
        self.driver = driver
        _chat = State(initialValue: ChatStore(driver: driver))
    }

    var body: some Scene {
        WindowGroup {
            ChatView(chat: chat)
                .onOpenURL { driver.handleCallback($0) }
        }
    }
}
