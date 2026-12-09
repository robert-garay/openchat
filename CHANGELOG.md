# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Per-chat **Lock this model** in Choose a Model, with a lock on the chat toolbar. A locked chat keeps its provider and exact model until you unlock it or approve a replacement. If that model disappears, Send stays blocked and the draft remains in the composer.
- Assistant replies show the model that answered next to the duration. Tap it, or long-press, for Message details (provider, requested model, returned model, response id, request id, duration) with copy. The line is highlighted when the returned model differs from the one you asked for.
- Saving or editing a provider API key runs a short check and shows Connected, Invalid key, or Can't reach provider. An invalid key can still be saved and is marked on the provider in Settings.
- Per-model **Reads images** override in the model picker (long-press) and provider detail help text, plus a quick **Allow images for this model** action when sending is blocked by capability detection.

### Fixed

- Send no longer clears the composer before it knows the provider, model, and API key are ready. If a request fails after it is posted, Edit puts that message back in the composer.
- Failed replies show a one-line cause and one action: Fix API key, Choose a model, Try again, or Retry.

### Fixed

- On-device local model vendor rows for Meta and Microsoft now use official brand logo assets (with dark-mode Meta mark), matching the shared `ProviderLogoView` pipeline used for Qwen and other providers.

## [1.2.1] - 2026-11-14

### Fixed

- DeepSeek `deepseek-flash` (and legacy `deepseek-v4-flash-vision-exp`) are detected as vision-capable when provider `/models` responses omit image modalities, so image attachments work with the official DeepSeek API (PR #313).
- DeepSeek chat requests now send `reasoning_effort` alongside the thinking toggle so effort levels reach the API.
- Anthropic extended thinking maps the selected effort level to `budget_tokens` and `output_config.effort` instead of a fixed 16k budget.
- On-device model downloads resume interrupted transfers via HTTP Range and keep partial files until cancel or checksum failure.
- Tightened vision capability inference: bare `gemini` IDs no longer imply image support, and `o1-mini` no longer gets effort badges.
- Reduced main-thread stalls when opening long chats and during streaming: defer proposal re-scan on chat open, coalesce streaming markdown snapshots, and stop composer `onChange` handlers from invalidating the full message list.
- Long chats: streaming no longer re-runs the whole message list on every token, typing no longer re-renders the chat, and message sorting reads each timestamp once. Cuts main-thread stalls when opening and streaming in long chats.
- Long chats: the reply stays on screen after a long answer finishes streaming (it could go blank until you scrolled), and Jump to latest lands on the newest message right away.
- Fixed a build break in `ModelPickerSheet` where the OpenRouter vision-override map closure omitted `return`.

### Changed

- GitHub Pages landing page (`website/`) highlights 1.2.0 dual pillars: on-device curated models and BYOK cloud providers, with App Store as the primary CTA.
- On-device setup is a single scrollable page: provider logos with expandable model lists, Fast / Balanced / Strongest tier badges, iPhone properties disclosure, live download progress, and concurrent model downloads. Existing users see it once after update via a versioned setup flag; new installs use the same flow before adding cloud keys.

### Added

- On-device MLX chat (Phase 1–2): curated manifest download with SHA-256 verification, Welcome/Settings onboarding, synthetic **On This Device** provider (`openchat-ondevice`), and `LocalMLXClient` streaming via mlx-swift-lm (device-only; tools/voice disabled for local path in v1).
- On-device MLX model recommendations (`docs/local-models-manifest-spec.md`) and `LocalModelRecommendation` selection logic for RAM tier + intelligence preference.
- Device-aware local model picks: RAM, storage headroom, chip class, and intelligence preference with expandable “why” explanations in onboarding and Settings.
- First-launch onboarding: download a recommended on-device model (Fast / Balanced / Strongest) or skip, then optionally add cloud API keys—local-only start needs no key.
- Expanded on-device catalog (Meta Llama 3.2, Qwen 2.5 / Qwen 3, Phi-3.5 mini, manifest v2); rank table and UI only reference downloadable pinned models.
- Ponytail lazy-coding rules for all Cursor Cloud Agent VMs via `.cursor/environment.json` bootstrap install and an `AGENTS.md` section; local IDE sessions use `scripts/install-ponytail.sh` for hooks and skills.
- Settings → About now includes Privacy Policy and Support links for App Store compliance.
- Wiki and tutorial guides at `website/wiki/` (deployed via GitHub Pages).
- Launch landing page at `website/index.html` (deployed via GitHub Pages).
- Launch copy package in `docs/launch/` (Product Hunt, Hacker News, social, press, TestFlight, App Review notes, screenshot guide).
- App Store metadata draft in `docs/app-store-metadata.md`.
- App Store launch execution kit: ASC paste bundle, launch checklist, Fastlane skeleton, and simulator screenshot script (`docs/launch/`, `fastlane/`, `scripts/capture-screenshots.sh`).
- Deterministic HTML/CSS screenshot compositor (`scripts/compose-screenshots/`) for headline overlays on raw simulator captures; export via `compose.sh` on macOS.
- Fastlane `submit_app` lane and `fastlane/metadata/en-US/` deliver files for App Store submission after build, metadata, and screenshots are ready.
- Launch campaign execution pack: `docs/launch/campaign-execution.md` (UTM links, copy-paste posts, PH day-of checklist, review ask template) and `docs/launch/asc-kpi-export-guide.md` for weekly ASC KPI handoff.

### Changed

- GitHub Pages landing page and wiki now link to the live App Store listing.
- Restored multi-provider launch messaging (tagline "Every model. One app. Your device.") while keeping em-dash cleanup and listing OpenRouter, DeepSeek, Qwen, and Mistral before OpenAI, Anthropic, and Gemini.
- App Store build targets iPhone only (`TARGETED_DEVICE_FAMILY: 1`) for OpenChat and OpenChatLiveActivity.
- Settings no longer shows a beta badge on the Skills row.
- Settings provider add and edit screens now show the provider logo beside the provider name in the navigation bar.
- Temporary-chat toolbar button now uses the system eye-slash symbol instead of a custom ghost icon.
- GitHub Pages site now uses official OpenChat logo, app icon, and brand colors (light/dark) matching the native iOS app.
- Expanded the privacy policy to disclose third-party AI/search API data flows, local notifications, Live Activities, and a support contact email.

- Model catalogs are fetched as soon as an API key is saved, for every provider (and as soon as a keyless custom endpoint is added).

### Fixed

- On-device MLX chat no longer injects memory/rule proposal protocols or surfaces Save-to-memory cards when small local models echo `openchat-memory` fences.
- Lock `swift-collections` to 1.6.0 in `Package.resolved` so GitHub Actions (Xcode 16.4 / Swift 6.1) can resolve SPM after the mlx-swift-lm 3.x archive fix.
- Pin mlx-swift to 0.31.4 so CI (Xcode 16.4) can resolve on-device MLX dependencies without Swift 6.3-only package versions.
- Chat rules composer chip now reflects per-chat rules (not only legacy system prompt).
- Document preview shows an error state instead of an infinite spinner when a file cannot be opened.
- Chat history search shows a "no results" state when nothing matches the query.
- Send/stop button, model-picker toolbar controls, and typing indicator now have VoiceOver accessibility labels.
- Offline banner appears at the top when the device loses network connectivity.
- Deleting a chat from the history drawer now asks for confirmation before removing it.
- Editing a message warns before deleting later messages in the thread.
- On iOS 17, scrolling back to the bottom of a chat re-attaches follow-to-bottom after detaching.
- Prompt assembly (including web search injection) no longer blocks the main thread before the first streaming token.
- Image attachment JSON is cached per message so bubbles do not re-decode on every render during streaming.
- Markdown display content is memoized per message revision to avoid repeated regex work during streaming.
- Large chat threads no longer freeze the UI: the message list uses a lazy stack (with last-bubble scroll materialization), and decoded message images are cached.
- First launch no longer hangs on an infinite spinner after connecting OpenRouter (or after relaunching before the model catalog has cached). A new chat starts immediately with OpenRouter Auto, and the live catalog loads in the background.
- Temporary-chat ghost icon outline is even all the way around; the top of the dome no longer clips to a hairline.

### Deprecated

### Removed

- Temporarily hid Voice Mode (Settings entry point and composer mic button) — its realtime WebSocket connection was unreliable behind a VPN for at least one user, with no reliable client-side workaround identified yet. The implementation stays in place to re-enable once that's resolved.
- Removed Apple Health, Calendar, Contacts, and Reminders agent data sources (HealthKit and EventKit) for the App Store 1.0 submission. Camera, microphone, and photo library access remain.

### Security

## [1.1.0] - 2026-09-02

### Added

- Full-screen image preview now pages left and right across every image in the current chat thread (and across multiple composer attachments), so you can swipe or tap the chevrons instead of closing the viewer to open the next picture. Swipe down to close.
- Voice mode: tap the mic button in the composer for a live, interruptible spoken conversation (OpenAI Realtime API), with web search and skills available as voice-callable tools. Transcripts land in the same conversation as regular messages, so you can switch freely between typing and talking. Turn it on in Settings → Tools → Voice Mode, then pick which Realtime model to use from a live-fetched, provider-grouped picker (matching the chat model picker) and which voice it speaks with — once enabled, it's available in every chat regardless of that chat's own selected model.
- Background assistant-response generation that survives leaving a chat and backgrounding the app, with a Dynamic Island Live Activity, a local notification on completion, and unread-response markers in the chat history list.
- Provider settings now display a live credit balance for providers that expose a balance API (DeepSeek, Moonshot, and OpenRouter).

### Changed

- Long-pressing a chat history item now shows the context menu near the tapped row instead of centered on the screen.
- Removed the selected-state highlight from the currently open chat in the history drawer.
- Redesigned the Live Activity (Dynamic Island + Lock Screen) and completion notification around the OpenChat mark: the compact/minimal Dynamic Island now shows only the rotating mark (no text), turning solid green when a response is ready; the notification splits into a clean title/subtitle/body layout.

### Fixed

- Generated replies that include the same picture twice now keep a single image, while distinct designs from the same turn still all appear.
- Fixed GitHub Actions release workflow YAML parsing by moving the changelog extraction into a standalone script and removing heredoc-style `<<` tokens that the Actions parser rejected.
- Fixed web search and other non-streaming network requests failing when the app is backgrounded by routing them through a background URLSession with download/upload tasks and the corresponding `handleEventsForBackgroundURLSession` AppDelegate hook.

### Deprecated

### Removed

- Removed provider logos from the chat thread next to assistant responses.

### Security

## [1.0.1] - 2026-08-09

### Added

- Dynamic reasoning configuration from provider model catalogs, with a separate brain-chip toggle for providers that expose a distinct thinking on/off parameter (OpenRouter `reasoning.enabled`, Anthropic `thinking`, DeepSeek `thinking.type`) and a ChatGPT-style effort gauge for providers that encode "off" as an effort level.
- Initial versioning and release workflow for OpenChat.

### Changed

- Simplified the temporary chat ghost icon eyes to small dots matching the outline color, making it look less like an exact Pac-Man ghost.
- Removed the subtitle under the temporary chat banner that said "This chat won't appear in history."
- Replaced the custom Markdown renderer with SwiftStreamingMarkdown for cleaner, streaming-optimized assistant message rendering; removed the unused parser, syntax highlighter, and preview formatter.
- Tapping the "OpenChat" title in the history drawer now opens Settings, in addition to the existing gear icon.
- History drawer now transitions the settings and new-chat buttons into a single exit-search button when the search field is focused, and exits search mode when the drawer closes.
- The message composer now toggles focus with the chat/history view: the keyboard opens when the chat is visible and closes when the history drawer is open.
- History drawer now uses a push-style transition: the chat view slides out to the right as the drawer slides in, removing the overlap between the two views.
- History drawer no longer shows the vertical scroll indicator.

### Fixed

- Fixed navigation arrow buttons and related circular toolbar icons in the chat and history drawer so they remain visible in both light and dark mode.
- Fixed selected conversation row highlight and history-drawer menu divider so they are visible in light mode.
- Markdown heading spacing: section titles now get consistent top breathing room both inside text groups and when they follow code blocks, tables, or thematic breaks.
- Assistant replies with generated images now extract `<image>` / markdown data URI embeds and strip `{image}` placeholders so all images render instead of appearing as raw tags.
- OpenRouter model catalog context formatting now rounds millions-of-tokens display and capability inference tests reflect the current tool-call heuristics.
- Keychain-backed tests now use an isolated per-test keychain service to prevent cross-test contamination and pass reliably under parallel, randomized execution.
- Fixed Swift 6 strict-concurrency build errors: removed `@MainActor` from `ChatViewModel.deinit`, marked observer tokens and the notification center `nonisolated(unsafe)`, and made `NotificationService` delegate methods `nonisolated`.
- Addressed review feedback for background response generation: guarded visible-conversation lifecycle in `ChatView`/`RootView`, validated notification payloads, preserved skill proposals across refreshes, converted `LiveActivityService` to an actor, and fixed the Live Activity extension bundle identifier.
- Extracted shared memory/rule/skill proposal persistence into `ProposalSaveCoordinator` so the in-chat and background-generation paths no longer duplicate the same save loops.
- Addressed additional review feedback for background generation: isolated `ChatViewModel` deinit, durable starter assistant message, distinct configuration/provider errors, a single `.cancelled` event, `@MainActor` background-task expiration handling, per-generation Live Activities, notification category registration with async scheduling, and moved EventKit/Contacts proposal writes off the main actor.
- Long model names in the chat header are now truncated with an ellipsis instead of pushing the layout.

### Removed

- Removed provider logos from the chat history drawer rows; chat titles are now shown without a provider icon.
- Removed the "Select text" chip from assistant responses; text selection remains available via the user-message context menu.

## [1.0.0] - 2026-08-07

### Added

- Initial release of OpenChat: native iOS chat app for OpenAI, Claude, Gemini, OpenRouter, DeepSeek, Qwen, Kimi/Moonshot, Z.ai GLM, 01.AI, and any custom OpenAI-compatible endpoint.
- On-device storage for API keys (Keychain), chat history, rules, memory, and skills.
- Web search integration (Tavily, Exa, Brave, Serper, SerpAPI) with tool support.
- Global and per-chat rules, memory management, and slash-command skills.
- Markdown, tables, syntax-highlighted code blocks, selectable text, and image attachments.
