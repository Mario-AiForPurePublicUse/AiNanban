# AiNanBan

An iPhone personal agent. You chat with it, and it runs on a local model driven by the [Locally AI](https://apps.apple.com/app/id6741426692) app. It is meant to integrate locally with a companion project.

## Stack

- SwiftUI, Swift 6, iOS 18+, iPhone only
- No third-party dependencies
- Xcode project uses a file-system-synchronized group: new files under `AiNanBan/` join the target automatically

## Layout

| Path | Role |
| --- | --- |
| `AiNanBan/AiNanBanApp.swift` | App entry; builds `ChatStore` with a `ModelDriver` |
| `AiNanBan/ChatView.swift` | Message list and composer |
| `AiNanBan/Model/ChatStore.swift` | Conversation state; calls the driver |
| `AiNanBan/Model/ModelDriver.swift` | Protocol: `reply(to:) async throws -> String` |
| `AiNanBan/Model/LocallyAIDriver.swift` | Runs a Shortcut via `shortcuts://x-callback-url/run-shortcut` and awaits the callback |
| `Info.plist` | Registers the `ainanban://` URL scheme that Shortcuts calls back into |

## Locally AI hand-off

Locally AI has no documented API, so the app drives it through a shortcut. Create a shortcut named `AiNanBan Ask` that takes Text input, passes it to Locally AI's Shortcuts action, and outputs the answer text. The app opens it with the prompt as input and receives the output as `result` on `ainanban://success`. Failures arrive on `ainanban://error` (`errorMessage`) and `ainanban://cancel`, and are shown in the chat as-is.

## Run

Open `AiNanBan.xcodeproj` in Xcode, pick a development team under Signing & Capabilities, and run on an iPhone.

The bundle identifier is `com.ainanban.AiNanBan`; change it to one you own before shipping.
