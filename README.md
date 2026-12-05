<p align="center"><img src="assets/eno.png" width="108" height="108" alt="ENO’s brown pixel bear in a yellow collar"></p>

# ENO

[![Protocol checks](https://github.com/abhinavkumars1ngh/ENO-AI/actions/workflows/protocol.yml/badge.svg?branch=main)](https://github.com/abhinavkumars1ngh/ENO-AI/actions/workflows/protocol.yml)
[![Android beta downloads](https://img.shields.io/github/downloads/abhinavkumars1ngh/ENO-the-assistant/android-beta-1/ENO-Android-beta-1.apk?label=Android%20beta%201%20downloads)](https://github.com/abhinavkumars1ngh/ENO-the-assistant/releases/tag/android-beta-1)

I started ENO because I know how much it matters to feel heard. Sometimes you want to talk about a hard day. Sometimes what would help most is remembering one small thing for tomorrow. I want to build for both moments. My hope is for a society that puts people first, and this little bear is my way of working toward that.

— Abhinav, ENO’s creator

## Meet the bear

ENO is a voice-first personal assistant. Talk to the bear, type a message, or show it something with your camera. You can pair the phone with a compatible Mac for local inference or choose a cloud provider and enter your own key.

| Try asking | What ENO can do |
| --- | --- |
| “Can I tell you about my day?” | Hold a conversation by voice or text. |
| “What does this label say?” | Open the camera so you can choose what to photograph and share with a vision-capable model. |
| “How much did I walk today?” | On iPhone, use the step data you give ENO permission to read. |
| “Remind me to call a friend tomorrow.” | On iPhone, use Reminders with your permission. You can also ask about your calendar. |

**Android** · Download the signed beta APK and its checksum from the [release page](https://github.com/abhinavkumars1ngh/ENO-the-assistant/releases/tag/android-beta-1).

**iPhone** · Personal development builds install from Xcode with access to the mobile source. Public TestFlight invitations are currently unavailable. [iPhone availability](https://github.com/abhinavkumars1ngh/ENO-the-assistant/blob/master/docs/iphone-testing.md)

## How a local conversation travels

```mermaid
flowchart LR
    A["You"] -->|Voice, text or a photo| B["ENO on your phone"]
    B -->|Paired, TLS-pinned connection| C["Your Mac"]
    C -->|Local model reply| B
    B -->|Text or speech| A
```

Choosing a cloud model sends the prompt and any attached content to that provider. The diagram shows the local path.

## Build with ENO

The public Dart package implements device messages, binary audio framing, and a TLS-pinned client. The contract suite reads examples of valid and invalid messages from the same fixtures as the Python implementation. You can run it on a laptop without a phone or model download.

```sh
git clone https://github.com/abhinavkumars1ngh/ENO-AI.git
cd ENO-AI/packages/eno_core
dart pub get --enforce-lockfile
dart analyze --fatal-infos
dart test
```

Use Dart 3.10.7 to match CI. Start with the [protocol specification](docs/protocol.md), [shared fixtures](docs/fixtures/device-v1), or [Dart implementation](packages/eno_core/lib). The [companion repository](https://github.com/abhinavkumars1ngh/ENO-the-assistant) contains the earlier web and backend work.

## Contribute

If ENO misunderstood something you asked, tell us what you expected. A made-up example is enough. Leave API keys, private conversations, and health records out of public issues. For protocol changes, include a fixture that shows the new behavior and run the suite above. [Open an issue](https://github.com/abhinavkumars1ngh/ENO-AI/issues)

The protocol, Dart package, and fixtures are available under the [MIT license](LICENSE). The phone app source is private. The ENO bear icon is project artwork and is excluded from the protocol license.
