# BORA Local Voice Assistant

This branch upgrades the existing native SwiftUI voice assistant without replacing the BORA app architecture or its existing LiteRT-LM model runtime.

## Current local-first pipeline

1. **Capture:** `AVAudioEngine` records microphone input and drives the orb's audio-level animation.
2. **Speech-to-text:** Apple's `SFSpeechRecognizer` is requested in on-device-only mode. The app checks `supportsOnDeviceRecognition` before starting; it never silently falls back to sending audio to Apple's servers.
3. **Wake phrase:** "Hey Bora" is currently detected from short foreground speech-recognition sessions while the dashboard is visible.
4. **Local reasoning:** Gemma 3 1B INT4 is loaded through Google's `LiteRTLM` Swift package with the GPU backend.
5. **Streaming response:** LiteRT-LM's `sendMessageStream` now feeds accumulated partial text to the chat UI while generation is in progress.
6. **Speech output:** `AVSpeechSynthesizer` speaks the completed answer using the selected Tamil/English locale and voice preference.
7. **App actions and context:** The existing local BORA budget store and on-device memory remain the source of finance context.

## First-time setup on iPhone

1. Install the BORA build on the physical iPhone.
2. Open Bora AI > CPU (local model).
3. Open the Gemma model page and accept its licence while signed in to Hugging Face.
4. Create a Hugging Face read token, save it in BORA's Keychain-backed token field, and download the model.
5. Open Bora AI > waveform (voice settings).
6. Enable spoken replies and choose Tamil or English.
7. Enable Hey Bora and grant Microphone and Speech Recognition permissions.
8. Return to the dashboard. Hey Bora is scoped to the foreground dashboard; manual voice activation remains available in Bora AI chat.

The initial model download needs internet. Once downloaded, Gemma inference is local. Do not put Hugging Face tokens in source code, build settings, screenshots, or issue comments.

## Important platform behavior

- The Speech framework is used only when the selected locale's recognizer reports `supportsOnDeviceRecognition == true`. Apple's API documentation states that `requiresOnDeviceRecognition` is only honored when this capability is true.
- Availability of Tamil (`ta-IN`) and Indian English (`en-IN`) offline recognition must be verified on the target iPhone and iOS version. The app reports an actionable error instead of silently using network recognition.
- iOS does not allow an ordinary third-party app to run an unrestricted always-on wake-word microphone service in the background. This implementation intentionally stops capture when the dashboard disappears or the app becomes inactive.
- iPhone 13 is not compatible with Apple's Foundation Models framework. BORA therefore keeps Gemma through LiteRT-LM.
- A dedicated wake-word model and WhisperKit-based offline transcription fallback are separate follow-up integrations; they should only be enabled after their device memory, latency, battery, and CodeMagic simulator/device compatibility are tested. They are not falsely presented as active in this branch.

## Verification checklist

Run the existing manual Codemagic workflow; do not change its trigger policy.

- [ ] Resolve Swift packages successfully.
- [ ] Build the iOS Simulator target.
- [ ] Archive the physical iPhone target.
- [ ] Install and launch on iPhone 13.
- [ ] Grant and revoke microphone and speech permissions; confirm the app recovers without a launch loop.
- [ ] Download Gemma and verify model initialization.
- [ ] Enable Airplane Mode and test a typed local-AI prompt.
- [ ] Test English speech input and spoken output.
- [ ] Test Tamil speech input and spoken output; confirm offline capability for `ta-IN`.
- [ ] Say "Hey Bora" on the foreground dashboard and verify a command is captured.
- [ ] Start a new voice turn while a reply is speaking; confirm the previous reply stops.
- [ ] Background the app and confirm microphone capture stops.
- [ ] Reopen BORA and confirm existing budgets, transactions, and chat history are unchanged.

## Changes in this branch

- Switched the LiteRT-LM generation call to its documented asynchronous streaming API.
- Render partial assistant text in the existing chat view and persist the completed response once.
- Stop an in-progress spoken reply when the user starts a new voice turn.
- Kept the existing SwiftUI screens, Gemma download flow, Keychain token storage, local finance context, and manual Codemagic build workflow.
