# iOS source and IPA port status

## Source-of-truth and visual/feature parity

The authoritative iOS app source is `balabalaji15/Budget-OS-for-IOS`, branch `main`.

- `index.html` is synchronized with the source branch. The only platform-specific omission is the PWA service-worker registration line; Tauri owns the native app lifecycle and the service worker is not needed in the native bundle.
- `ios-feature-pack.js` is byte-for-byte identical to the source branch.
- The existing screen markup, CSS, layout, navigation, and app feature logic are retained. No redesign, restyling, screen replacement, or feature removal is intended.
- The Tauri v2 scaffold comes from the source repository's `ios-tauri-build` branch.
- Android `Budget-planner` source and workflows are not part of this repository and must remain untouched.

## Native wrapper

- Product name: `BudgetOS`
- Bundle identifier: `com.balabalaji.budgetos` (preserve for future updates and local data continuity)
- Frontend is bundled locally through Vite into the Tauri iOS app.
- iOS workflow builds an unsigned IPA intended for SideStore signing/installation; it does not use a fabricated signing identity.

## Verification
- [x] Compare iOS HTML source against the authoritative iOS repository.
- [x] Verify feature-pack file is byte-for-byte identical.
- [x] Preserve original app screen structure, styling and features.
- [x] Build and publish a SideStore unsigned IPA in GitHub Actions.
- [ ] Install and test the IPA on a physical iPhone through SideStore.
