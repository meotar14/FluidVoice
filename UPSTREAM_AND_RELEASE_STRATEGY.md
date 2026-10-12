# FluidVoice Meo — Upstream & Release Strategy

Status: living document · Last updated: 2026-08-18
Applies to: the authoritative repository at the `fluidvoice-meo/bootstrap-audit` branch (HEAD 03a8399 at time of writing).

Companion documents:

- `FLUIDVOICE_MEO_BOOTSTRAP_AUDIT.md` — bootstrap audit and architecture design (Slovak).
- `/opt/data/ai-memory/projects/FluidVoice Meo.md` (Hermes project context; not part of the repository).

---

## 1. Product identity

```
PRODUCT:            FluidVoice Meo
APPLICATION:        FluidVoice Meo.app
RELEASE ARTIFACT:   FluidVoice Meo.dmg
```

- FluidVoice Meo is a **product**, not a feature inside a product called FluidVoice.
- The meeting feature inside the product is named **"Meetings"** (sidebar item + section header). The internal code identifiers keep the `fluidVoiceMeo` / `FluidVoiceMeo*` naming to minimize divergence from the codebase history; only user-facing strings say "Meetings".
- FluidVoice Meo remains a **GPL-compatible maintained fork** of upstream [altic-dev/FluidVoice](https://github.com/altic-dev/FluidVoice) (GPL-3.0).

### Current build identity (verified 2026-08-18, before this document's identity changes)

| Aspect | Debug build | Release build |
|---|---|---|
| `PRODUCT_NAME` | `FluidVoice Debug` | `FluidVoice Meo` (changed from `FluidVoice`) |
| App bundle | `FluidVoice Debug.app` | `FluidVoice Meo.app` |
| Swift module | `FluidVoice_Debug` (derived from PRODUCT_NAME; space→underscore — this is why tests `@testable import FluidVoice_Debug`) | `FluidVoice_Meo` |
| `PRODUCT_BUNDLE_IDENTIFIER` | `com.fluidvoicemeo.app` (changed from `com.FluidApp.app`) | `com.fluidvoicemeo.app` |
| Xcode target name | `fluid` (internal; unchanged) | `fluid` |
| Info.plist | repository root `Info.plist`; `CFBundleDisplayName = $(PRODUCT_NAME)`; `CFBundleShortVersionString` literal (1.6.9) | same |

The **Debug `PRODUCT_NAME` deliberately stays `FluidVoice Debug`** so the `FluidVoice_Debug` module name — referenced by every Meo test file — does not change. Only Release identity changed.

### Why the bundle identifier changed

The upstream app uses `com.FluidApp.app`. Keeping it would make FluidVoice Meo and the official FluidVoice.app **overwrite each other's persistent state** (same `UserDefaults` domain, same `~/Library/Caches/<bundle-id>/` subtree, same LaunchServices registration). `com.fluidvoicemeo.app` gives the two products isolated:

| Persistent state | Isolation mechanism |
|---|---|
| Meeting data (`~/Library/Application Support/FluidVoiceMeo/`) | path-based, **already isolated** (unchanged) |
| `UserDefaults` / preferences | `UserDefaults.standard` domain = bundle id → now isolated |
| Caches / Whisper models (`~/Library/Caches/<bundle-id>/WhisperModels`) | caches dir is bundle-id scoped → now isolated |
| LaunchServices / app registration | bundle id → now isolated |
| Keychain | now **isolated** (2026-08-18): `KeychainNamespace` derives the service name from the product identity — Meo uses `com.fluidvoicemeo.provider-api-keys`, upstream identity keeps `com.fluidvoice.provider-api-keys` (unchanged). One-time conservative migration copies upstream-namespace provider keys into the Meo namespace (never overwrites the destination, never deletes the source, guarded by `ProviderAPIKeyMeoNamespaceMigrationDone`). |
| Application Support (upstream-derived data: history DB, dictation audio, FluidMeet `Meetings`, search index, dictionaries) | **isolated** (2026-10-12): `AppSupportNamespace` maps the upstream identity to `FluidVoice` and every other identity to `FluidVoiceMeo/App`; first launch copies (never moves or deletes) the old `FluidVoice` folder once. Meo documents stay in `FluidVoiceMeo/Meetings`. |
| Analytics | **OFF by product policy** (2026-08-18): `FluidVoiceMeoProductPolicy` gates `AnalyticsService.bootstrap()`, `setEnabled(_:)` and `submit(...)` — the Meo product identity never initializes analytics, never creates the analytics database/identity, and never starts the flush loop, regardless of the mutable `shareAnonymousAnalytics` preference (which is upstream's default-ON toggle and is inert in Meo). Runtime-verified: launching FluidVoice Meo creates no analytics database and makes no outbound analytics connections, even during onboarding (which calls the gated analytics APIs). |

### Migration / compatibility

- Existing Meo documents live in `~/Library/Application Support/FluidVoiceMeo/Meetings/<uuid>/` and are located by **path**, not bundle id → they remain readable after the bundle-id change. Document schema v1.0 decoding is backward compatible (optional keys decode as defaults); `repository.save` validation must never be weakened.
- Upstream settings (custom dictionary, voice engine choice, …) live in the old `com.FluidApp.app` defaults domain and will **not** migrate automatically. This is intentional: Meo is a distinct product. If a migration is ever desired, it must be opt-in and read-only.

## 2. Relationship to upstream

```
altic-dev/FluidVoice (upstream)
        │  git fetch upstream
        ▼
Meo fork (this repository, origin = meotar14/FluidVoice)
        │  controlled integration branch → build → tests → GUI smoke
        ▼
accept into fluidvoice-meo/bootstrap-audit (and later release branch)
        │
        ▼
FluidVoice Meo.app  →  FluidVoice Meo.dmg
```

- **origin** (`https://github.com/meotar14/FluidVoice.git`) is the Meo fork's push target (nothing pushed yet as of 2026-08-18).
- **upstream** (`https://github.com/altic-dev/FluidVoice.git`) is read-only source of truth for base code.
- All upstream changes enter Meo **as source-level Git merges**, never as patched binaries.

## 3. Source-level upstream integration policy (hard rule)

> **An official upstream FluidVoice `.app`/`.dmg` must NEVER be patched or modified to produce FluidVoice Meo.**

Consequences:

- No binary/dmg download-and-patch pipeline, ever.
- A FluidVoice Meo release = `current upstream FluidVoice source` + `maintained FluidVoice Meo changes` = `new FluidVoice Meo build`.
- Upstream updates are integrated **in Git**: `git fetch upstream` → controlled integration branch → conflict resolution → build → tests → runtime smoke → accept.

## 4. Update workflow (concrete)

Recommended branch naming:

```
upstream/main
   └── integration/upstream-YYYY-MM-DD   (created per update; merged or dropped)
          └── fluidvoice-meo/bootstrap-audit   (development branch; current)
                 └── release/meo-vX.Y.Z        (cut per release; tags: meo-vX.Y.Z)
```

Commands (concept; adapt paths/remotes as configured):

```bash
# 1. Fetch upstream (read-only)
git fetch upstream

# 2. Create the controlled integration branch from current development HEAD
git switch -c integration/upstream-$(date +%F) fluidvoice-meo/bootstrap-audit

# 3. Merge upstream main into the integration branch
git merge upstream/main
#    - resolve conflicts manually; keep Meo product identity, persistence
#      isolation and privacy guarantees (§9) intact
#    - do NOT rewrite existing Meo commits; do NOT squash the merge

# 4. Build + regression gates (MANDATORY before accept)
./build.sh unsigned                                  # canonical Debug build
xcodebuild test ... -only-testing:FluidDictationIntegrationTests/<Meo suite...>   # Meo regression suite
# full upstream suite (when in scope) + GUI/runtime smoke test (cua-sleipnir on SleipniR)

# 5. Accept
git switch fluidvoice-meo/bootstrap-audit
git merge --ff-only integration/upstream-YYYY-MM-DD   # or merge --no-ff

# 6. Release
git switch -c release/meo-vX.Y.Z
./build.sh unsigned   # or Release configuration build (PRODUCT_NAME "FluidVoice Meo")
# package FluidVoice Meo.app into FluidVoice Meo.dmg
# tag meo-vX.Y.Z
```

Future automation path (documented only; not implemented): a CI workflow could run steps 4 automatically on `integration/upstream-*` pushes, gate on Meo suites + upstream suite, and produce a signed/notarized DMG artifact. Do not enable GitHub Actions until signing/notarization and secrets handling are explicitly designed.

### Conflict strategy

- Priority: keep Meo product identity (bundle id, display name, Release PRODUCT_NAME) and Meo storage/privacy invariants (§9) over upstream formatting.
- Prefer upstream's file organization; keep Meo files under `Sources/FluidVoiceMeoCore/` (and the Meo view/VM in `Sources/Fluid/UI/FluidVoiceMeoView.swift`) so merges stay localized.
- Do not mix upstream SwiftFormat/refactor debt fixes into integration merges.
- If a conflict touches the pbxproj: resolve by keeping `PRODUCT_BUNDLE_IDENTIFIER = com.fluidvoicemeo.app` and the Release `PRODUCT_NAME = "FluidVoice Meo"`, Debug `"FluidVoice Debug"`.

## 5. Build/test gates before accepting upstream updates

1. `./build.sh unsigned` — PASS.
2. Focused Meo regression suites — PASS (8 suites / 56 tests at checkpoint 2026-08-18).
3. Upstream regression suite — PASS (historical baseline 244/244 at audit; rerun per update).
4. SwiftLint `--strict` on changed/relevant files — 0 violations.
5. GUI/runtime smoke (cua-sleipnir on SleipniR): app launches, sidebar shows **Meetings**, a known meeting renders (metadata/transcripts/minutes), source-jump works.
6. Privacy invariants (§9) re-verified on the merged tree.

## 6. Rollback strategy

- Every Meo step is a small, isolated commit; rollback = `git revert <commit>` or reset to the prior rollback point:
  - drop Step 8 → `dcc1035` · drop Step 7 → `7873f2b` · drop Step 6 → `989869d` · drop Step 5 → `b8e1bae` · drop Step 4d → `f1ac0e1` · drop Step 4c → `7f0f858` · drop Step 4 → `972046d` · audited upstream baseline → `ab7faa1`.
- Integration merges: `git revert -m 1 <merge>` or drop the integration branch (never rewrite history).
- Product identity changes: single commit, revertible.

## 7. Versioning considerations

- Current Info.plist literals: `CFBundleShortVersionString 1.6.9`, `CFBundleVersion 20` — inherited from upstream at audit time.
- Recommendation: Meo versioning = upstream version + Meo suffix (e.g. `1.6.8-meo.1`) or a Meo-independent scheme once releases begin; decide at first release. Release tags: `meo-vX.Y.Z`.
- `MARKETING_VERSION` in the project is not currently used (Info.plist literal wins with `GENERATE_INFOPLIST_FILE = NO`); keep upstream's plist structure to minimize merge churn.

## 8. Feature naming & upstream overlap tracking

- The Meo feature is presented as **"Meetings"**; internal identifiers remain `fluidVoiceMeo`/`FluidVoiceMeo*`.
- Upstream is itself developing meeting features. Track (do NOT auto-merge/cherry-pick; integrate via upstream merges only):
  - PR #796 (meeting capture, durable sessions, recovery, diarization — draft, 19 commits) — align domain concepts, accept via upstream after merge.
  - PR #674 (Whisper language pin) — relevant to Meo language pinning.
  - PR #716 (Voice Memos batch import).
  - Branches observed on origin: `1.6.8/meeting`, `1.6.8/meeting-m1`, `meeting-notes-demo`, `meeting/prd-capture-amendments`, `rohith/708-tweak-meeting-transcription-message`.
- When upstream ships a meeting feature: evaluate overlap with Meo's raw/clean/minutes pipeline before adopting; preserve Meo invariants (immutable raw, source references, validated minutes).

## 9. What must never be overwritten during an upstream update

- `PRODUCT_BUNDLE_IDENTIFIER = com.fluidvoicemeo.app` (both configs).
- Release `PRODUCT_NAME = "FluidVoice Meo"`; Debug `PRODUCT_NAME = "FluidVoice Debug"` (module `FluidVoice_Debug` stability).
- Meo storage root: `~/Library/Application Support/FluidVoiceMeo/` and repository default (`applicationRepository()`).
- Document schema v1.0 backward compatibility + `repository.save` validation (raw immutable, cleaned→raw refs, minutes→segment refs).
- Privacy invariants: loopback-only Ollama endpoint; no non-loopback network URLs, no analytics/telemetry/OSLog, no secret-like literals in Meo scope; no LLM request-body/transcript debug logs persisted; restrictive permissions (dirs 0700, files 0600).
- Keychain isolation: Meo uses `com.fluidvoicemeo.provider-api-keys`; upstream credentials are never deleted or overwritten (conservative one-time copy; user may also enter credentials separately in Meo).
- **Release invariant: FluidVoice Meo ships with analytics/telemetry disabled by default** — enforced by `FluidVoiceMeoProductPolicy` before any analytics initialization/transmission, not by a UI toggle.

## 10. GitHub reality (verified 2026-08-18, read-only)

- origin `meotar14/FluidVoice`: 204 branches; `main` = `ab7faa1` (same as audited upstream baseline). Upstream feature branches (meeting etc.) exist there.
- **`fluidvoice-meo/bootstrap-audit` does NOT exist on origin.** All 14 Meo commits (e03a0b4 … 03a8399) are **local-only**. Nothing has ever been pushed.
- A first Meo push would contain exactly: `e03a0b4 fb86b38 cab263f f1ceee1 82ee726 92de97c 972046d 7f0f858 f1ac0e1 b8e1bae 989869d 7873f2b dcc1035 03a8399`.
- Local `main` tracks `upstream/main` at `ab7faa1`.
- Policy: do not push until explicitly approved; never force-push; never modify remotes.

## 11. Future mobile capture (architecture reservation only — nothing built)

Reserved pipeline (documented for future work; do NOT couple the Mac pipeline to a mobile UI):

```
iPhone capture
      ↓
transfer/import recording   (AirDrop/Files/App Group staging — TBD, decided later)
      ↓
FluidVoice Meo on Mac
      ↓
transcription → diarization → cleanup → minutes
```

Constraints:

- The Mac processing pipeline (`FluidVoiceMeoCore` domain + storage + transcription/cleanup/intelligence) stays UI-agnostic; a future iPhone app must only produce/transfer a recording that arrives as an importable file (same `importMedia` contract).
- Meeting documents and media stay Mac-local and privacy-preserving; no cloud processing anywhere.
- No MeoCore coupling to a future iOS target: keep `Sources/FluidVoiceMeoCore/` free of AppKit/UIKit/upstream-app dependencies.

## 12. Branch/release strategy summary

- Development: `fluidvoice-meo/bootstrap-audit` (current).
- Upstream integration: `integration/upstream-<date>` (ephemeral, per update).
- Releases: `release/meo-vX.Y.Z` + tag `meo-vX.Y.Z`, artifact `FluidVoice Meo.dmg` containing `FluidVoice Meo.app`.
- Never rewrite existing Meo commits; never squash Meo history; no force-push.

## 13. Upstream v1.6.11 integration (2026-10-12)

- Integrated at source level on `integration/upstream-v1.6.11` (merge of tag `v1.6.11`, 9bf99b4).
- Upstream updater is fully gated (`fetchReleases` is the choke point); upstream analytics stay gated by `FluidVoiceMeoProductPolicy`.
- Upstream moved file transcription into `FileTranscriptionView`; Meo "Process with AI" lives there now.
- Known environment-dependent test: `testPromptTestConfigurationUsesDraftProviderInsteadOfGlobalProvider` fails when the real Keychain holds an `ollama` key.
