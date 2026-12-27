# WristThreads

Native Apple Watch and iPhone companion client for [T3 Code](https://t3.codes), connected directly to your production T3 Connect tunnel URLs.

Start and triage threads, read Markdown replies, watch live thinking and tool calls, approve commands, switch models, and dictate follow-ups from your wrist.

<p align="center">
  <img src="docs/watch-demo.gif" alt="WristThreads Apple Watch walkthrough" width="300" />
</p>

## Start a thread from Apple Watch

This fork of [hezi/wrist-threads](https://github.com/hezi/wrist-threads) adds **New Thread** at the top of the paired Watch inbox. Install both the iPhone and Watch apps from this fork. Keep your iPhone in range for sending.

1. Tap **New Thread**. **No Project** comes first and starts a conversation in its own T3-managed folder. With multiple machines visible, choose the machine next. The most recently viewed named project on a visible machine appears directly below **No Project**. Visits in T3 and on the Watch count. Remaining projects are grouped by machine with pinned projects first, including projects with no threads.
2. Tap **First message** to dictate or type. Review the text and tap the model to change it. The Watch suggests the project's model from the T3 snapshot, then the most recently used model in the project or on that machine. If there's no suggestion, tap **Model**.
3. Tap **Thinking** at the top of the model picker to change the current model’s effort. When switching to a model that supports effort, choose a level or **Default**. Larger catalogs include **Find model** and provider lists. The same picker works for replies. The Watch asks the paired iPhone for the full list and supported levels when you open the picker. Until then it uses the model shown on the thread or project.
4. For a named project, tap **Current Branch** to choose where the thread runs. **Current Branch** uses the project folder. **New Worktree** asks T3 to create a separate Git worktree from the current local commit (`HEAD`), excluding uncommitted changes. This requires a Git project with a commit.
5. Tap the blue **↑ Send** button. New threads request **Full Access** in either workspace, so the agent can edit files and run commands without waiting for approval. The Watch opens the new thread. If sending fails, the draft stays open. Retry with the same text, model, effort and workspace to reuse the request IDs.

The companion uses T3 Code's `orchestration.launchThread` RPC to send the first message and create its thread together. For **No Project**, it resolves the built-in project with `projects.ensureScratch` when you send. Update the paired iPhone app along with the Watch for this feature.

## Reply while an agent works

Type or dictate a follow-up. During a running turn, choose **Steer now** to ask T3 to apply the message to that turn or **Queue next** to send it as a separate turn. Steering depends on the provider. While the agent is starting or waiting for input, the Watch offers queueing only. Tap a queued reply above the composer and choose **Remove** to cancel it before it starts. If the run changes before you steer, the Watch keeps the draft so you can review it.

The Watch confirms replies, approvals, and answers as soon as the iPhone reports that T3 accepted them. The conversation can take a moment to catch up. The thread refreshes again when a run finishes. If it can't fetch the latest response, tap **Retry**.

Each machine refreshes independently, so a slow connection to one machine doesn't delay the others. The inbox reports connectivity and last sync for the selected machines. It shows **All caught up** only when all of them have synced successfully in the past 30 seconds.

## View images on Apple Watch

Open a thread to see uploaded images and local Markdown images alongside the conversation. A message can contain just a photo. Tap a preview to enlarge it. Swipe or use the arrows for more images in that message. Turn the Digital Crown to zoom, drag to pan, or double-tap to zoom in and back out. **Tool images** opens up to eight recent images when T3 includes their paths or image descriptors in the thread.

Install the updated companion on both devices. The Watch requests visible pictures through the iPhone, which uses the paired T3 environment to retrieve and resize them. Each preview is at most 48 KiB. Recent previews stay in memory for five minutes. If an image fails to load, check the iPhone connection and tap **Retry**. The rest of the conversation remains usable.

External image URLs, ordinary file links, and interactive HTML results do not load as images. Animated formats show one frame. The iPhone skips originals over 20 MiB or 100 megapixels.

## Open WristThreads from your watch face

Touch and hold the watch face, tap **Edit**, swipe to **Complications**, then tap a slot and choose **WristThreads**. Press the Digital Crown to save. Tap the complication to open the app, even before pairing.

| Modular Compact | Utility |
| :---: | :---: |
| <img src="docs/screenshots/watch-complications.png" alt="Circular badge and rectangular WristThreads summary on Modular Compact" width="187" /> | <img src="docs/screenshots/watch-complications-utility.png" alt="Corner and inline WristThreads counts on Utility" width="187" /> |

The **rectangular** slot shows **Needs you**, **Working**, and the last sync time. **Circular**, **corner**, and **inline** slots prioritize threads that need you, then show working threads if none need a response. The counts cover all paired machines, even when the inbox is filtered.

The Watch app updates the counts while it's open. The complication shares only totals and a timestamp. It makes no network requests. Without a full sync from every machine in the last 15 minutes, the complication returns to a launcher. Tap it to refresh the inbox.

## What it does

- **Thread inbox on your wrist:** Grouped into **Needs you**, **Working** (with a live ticking timer), **Active**, **Snoozed**, and **Settled**, with colored project monogram/emoji badges and multi-machine filter chips.
- **Approvals and questions** — Open a **Needs you** row or respond in the thread. Expand long requests to see the full command before deciding. If details or decisions are missing, tap **Refresh**. Questions show option descriptions. Use **Other answer** to dictate or type a custom response unless the question explicitly disallows one. For grouped questions, use **Next** and **Back** to review your choices, then **Send** once for the whole group.
- **After sending** — When a reply or answer is accepted, the Watch shows the latest activity or message. Scroll with your finger or the Digital Crown to pause automatic scrolling. A failed send keeps your draft editable while the thread stays open. If delivery timed out, check the conversation before sending again.
- **Thread history** — Threads open with the latest six messages. Scroll up to load earlier messages in batches or tap **Earlier messages**. If the connection drops, tap **Retry history**. Tap a message to expand or collapse it.
- **Live thread view** — Renders Markdown (headings, bold, italic, lists, inline code, fenced code blocks), shows live thinking summaries and human-readable tool activity (e.g. `Waiting for a thread`, `Editing ThreadDetailView.swift`), and refreshes automatically while a run is active.
- **Reply, dictate, switch models, or stop:** Reply via dictation, scribble, or Watch keyboard; switch models using a picker with official provider logos (Claude, Codex/OpenAI, Antigravity, Gemini, Cursor, Grok, OpenCode, Kiro, OpenRouter); or stop a running agent with one tap.
- **Long-press & swipe actions:** Long press any thread row (or swipe trailing) to **Settle**, **Reopen**, **Snooze** (`15m`, `1h`, `9am`), **Wake**, or **Stop run**.
- **Direct T3 Connect pairing:** Exchanges a standard T3 Code pairing QR code or link directly with your tunnel URL for a DPoP-bound (RFC 9449 ES256) self-renewing 30-day session. No intermediary cloud server and no account credentials stored outside your Apple Keychain.

## Screenshots

### Apple Watch

| Inbox | Pick a project | New thread |
| :---: | :---: | :---: |
| <img src="docs/screenshots/watch-inbox.png" alt="New Thread at the top of the Watch inbox" width="200" /> | <img src="docs/screenshots/watch-projects.png" alt="Project picker grouped by machine" width="200" /> | <img src="docs/screenshots/watch-new-thread.png" alt="Message, model, and blue send arrow on the Watch" width="200" /> |

| Command Approval | Live Thread & Markdown |
| :---: | :---: |
| <img src="docs/screenshots/watch-deck.png" alt="Pending Approval Card" width="200" /> | <img src="docs/screenshots/watch-thread.png" alt="Thread Markdown and Working Card" width="200" /> |

| Bottom Composer | Model Picker | Long-Press Actions |
| :---: | :---: | :---: |
| <img src="docs/screenshots/watch-composer.png" alt="Reply, Dictate, Stop and Model Chip" width="200" /> | <img src="docs/screenshots/watch-models.png" alt="Model Picker with Provider Logos" width="200" /> | <img src="docs/screenshots/watch-context.png" alt="Long-Press Settle and Snooze Menu" width="200" /> |

### iPhone Companion

Used only to pair T3 Connect environments and relay write commands in the background.

<p align="center">
  <img src="docs/screenshots/ios-companion.png" alt="WristThreads iPhone Companion" width="260" />
</p>

## Requirements

- **macOS** with **Xcode 16+** (with iOS and watchOS SDKs installed)
- **[XcodeGen](https://github.com/yonaskolb/XcodeGen)** (`brew install xcodegen`)
- **iPhone** paired with an **Apple Watch** (iOS 18+ / watchOS 11+)
- An **Apple Developer account** (a free Apple ID works for 7-day personal signing; a paid Developer account gives 1-year signing and iCloud Keychain sync across devices)
- **T3 Code** running on your machine with **T3 Connect** enabled

## Build & Install

### 1. Configure signing

From this fork's project folder, create your local signing configuration.

```bash
cp Local.xcconfig.example Local.xcconfig
```

Edit `Local.xcconfig` (gitignored) with your Apple Developer Team ID and your own bundle identifier:

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
APP_BUNDLE_ID = com.yourname.wristthreads
```

All targets read from `Local.xcconfig` automatically. If you use a free Apple ID without iCloud Keychain sharing, leave `DEVELOPMENT_TEAM` empty, select your Personal Team in Xcode's **Signing & Capabilities** tab, and WristThreads falls back to local Keychain + `WatchConnectivity` sync.

The Watch app and complication share a device-only Keychain item for the two counts and their timestamp. The extension has no access to the pairing Keychain group.

### 2. Generate the Xcode project

```bash
xcodegen generate
open WristThreads.xcodeproj
```

### 3. Build and install on iPhone and Apple Watch

1. Connect your iPhone to your Mac (with your paired Apple Watch unlocked and nearby).
2. In Xcode, select the **WristThreads** scheme and pick your physical **iPhone** as the run destination.
3. Press **Cmd + R** to install WristThreads on your iPhone. The embedded Watch app (`WristThreadsWatch`) installs automatically onto your Apple Watch.
   - If the Watch app does not appear immediately, open the **Watch** app on your iPhone, scroll to **Available Apps**, and tap **Install** next to **WristThreads** (or select the **WristThreadsWatch** scheme in Xcode and run directly to your Watch).
4. If signed with a free Apple ID, trust your developer certificate on iPhone under **Settings -> General -> VPN & Device Management**.

## Connecting to T3 Code via T3 Connect

### 1. Generate a pairing QR code or link in T3 Code

On the computer running T3 Code:

1. Open T3 Code and make sure **T3 Connect** is enabled so your environment has a tunnel URL (`https://<your-host>.t3.codes`).
2. Open **Settings -> Pair a device** (or **T3 Connect -> Pair mobile/client**) to generate a one-time pairing QR code or pairing link.

WristThreads accepts all standard T3 Code pairing formats:
- Hosted pairing links: `https://app.t3.codes/pair?host=...#token=...`
- App deep links: `t3code://pair?pairingUrl=...`
- Direct tunnel links: `https://<your-host>.t3.codes/#token=...`
- Manual entry: tunnel host URL + one-time pairing code

### 2. Pair in the WristThreads iPhone app

1. Open **WristThreads** on your iPhone and tap **`+`** in the top-right corner.
2. Scan the T3 Code pairing QR code with the camera, or switch to **Paste Link** / **Manual** and enter your link or host + code.
3. WristThreads fetches `/.well-known/t3/environment`, generates an on-device P-256 keypair, exchanges the one-time token at `POST /oauth/token` with a DPoP proof, and stores the resulting 30-day self-renewing session in Keychain.
4. Repeat for any additional machines (desktop, laptop, home server) you want to monitor from the same Watch.

### 3. Sync to Apple Watch

1. Open **WristThreads** on your Apple Watch while the iPhone app is open.
2. Paired environments sync automatically over `WatchConnectivity` (and iCloud Keychain if enabled).
3. If your Watch still shows the empty state, tap **Sync to Watch** on iPhone or **Sync from iPhone** on Watch.
4. Once synced, your threads appear on the Watch right away. The Watch fetches updates directly from your T3 Connect tunnel URLs.

## Demo Mode & Tests

You can preview the full UI in the Xcode Simulator without connecting to a live server by setting the environment variable `WRISTTHREADS_DEMO=1`:

- `WRISTTHREADS_DEMO=1` opens the Watch inbox or iPhone companion with sample environments and threads.
- For Watch simulator testing, set `WRISTTHREADS_SCREEN` to `new` (project picker), `deck`, `questions`, `running`, `finishing`, `offline`, `composer`, `models`, `context`, `detail`, `images` (gallery), or `image-offline` (retry).

Run the unit test suite:

```bash
xcodebuild test \
  -project WristThreads.xcodeproj \
  -scheme WristThreads \
  -destination "platform=iOS Simulator,name=iPhone 16 Pro" \
  CODE_SIGNING_ALLOWED=NO
```

To test the complete Watch flow in demo mode, select the **WristThreadsWatch** scheme, choose a watchOS simulator, and press **Cmd + U**. The UI tests cover new threads with and without a project, thinking effort, workspace choice, settling, approvals, grouped questions, failed steering, queue removal, final replies and offline recovery. They make no live T3 requests.

## Troubleshooting

- **Watch says "Pair in WristThreads on iPhone" after pairing on iPhone:** Keep both apps open for a few seconds and tap **Sync to Watch** on iPhone. If you just installed a new build, verify the Watch actually finished updating in the iPhone Watch app.
- **Replies or actions time out:** Make sure your iPhone is within Bluetooth range (or on the same network) so `WatchConnectivity` can wake the companion iOS app to relay the WebSocket command.
- **Session expired (`401 Unauthorized`):** If you revoked clients in T3 Code, swipe to delete the environment in the iPhone companion app and pair again with a fresh QR code.

## Project Structure

```text
Shared/
  DPoPSigner.swift            RFC 9449 ES256 DPoP JWT signing & JWK thumbprints
  PairingParser.swift         Parses QR codes, app.t3.codes links, t3code:// URLs, and manual entries
  T3Client.swift              Authenticated HTTPS client (pairing, token renewal, shell & bounded thread snapshots)
  ThreadLaunch.swift          New thread request, first message, and launch acknowledgement
  T3WebSocketSession.swift    Effect RPC v4 JSON WebSocket client + iPhone background command relay
  ToolActivityFormatter.swift Human-readable tool & event names matching T3 Code
  WatchSyncBridge.swift       WatchConnectivity credential sync & command/model relay
  KeychainStore.swift         Shared iCloud Keychain + local fallback
  EnvironmentStore.swift      Precomputed thread buckets, coalesced updates, and foreground polling
  ComplicationStatus.swift    Watch-face counts, freshness, and local Keychain storage
  WatchMarkdownView.swift     Lightweight native SwiftUI Markdown renderer for watchOS
  T3Theme.swift / T3Icons.swift  T3 iOS palette, project monograms, and official provider logos
iOS/                          Minimal companion app (QR scanner, pairing sheet, Watch sync)
Watch/                        Apple Watch app (sidebar inbox, pending deck, thread screen, new thread and reply composers, snooze)
Complications/                WidgetKit extension for circular, corner, inline, and rectangular slots
Tests/                        Unit tests (thread creation, pairing, DPoP, fast ISO-8601 parsing, Markdown, tool formatting)
WatchUITests/                 New thread flow on the watchOS simulator
```

## License & Disclaimer

MIT License. WristThreads is an independent, community-built open-source client and is not affiliated with or endorsed by T3 Tools.
