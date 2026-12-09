import SwiftUI

struct XAIProviderSection: View {
    let keys: AIKeys

    var body: some View {
        Section {
            APIKeyRow(keys: keys, account: AIKeys.xai)
        } header: {
            ProviderHeader("xAI", status: keys.hasKey(account: AIKeys.xai) ? .ready("Ready") : .off("No API key"))
        } footer: {
            ProviderFooter("Used by the agent.", provider: .xai)
        }
    }
}
