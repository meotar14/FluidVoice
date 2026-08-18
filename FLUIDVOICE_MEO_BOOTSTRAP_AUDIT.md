# FluidVoice Meo — bootstrap audit a návrh architektúry

Auditovaný stav: 2026-08-13
Pracovná vetva: `fluidvoice-meo/bootstrap-audit`
Rozsah: audit, návrh, oprava upstream test baseline a prvý izolovaný feature krok; bez merge do `main`, pushu a release.

> Cross-reference: upstream integration, release model and product identity are documented in [UPSTREAM_AND_RELEASE_STRATEGY.md](UPSTREAM_AND_RELEASE_STRATEGY.md).

## Executive summary

FluidVoice je vhodný základ pre FluidVoice Meo, ak akceptujeme GPLv3 a nebudeme stavať Meeting Mode priamo na krátko-žijúcom dictation flow. Upstream už obsahuje import súboru, Whisper, lokálne modely, file diarization, provider vrstvu a Ollama-compatible LLM transport. Chýba však produkčný meeting dátový model, oddelený raw/clean transcript, auditovateľná terminologická korekcia, meeting intelligence so source references a bezpečný dlhodobý storage.

Upstream zároveň vyvíja draft [PR #796](https://github.com/altic-dev/FluidVoice/pull/796) s oddeleným meeting capture, durable sessions, recovery a diarizáciou. Je to 19 commitov a približne 16 640 pridaných riadkov oproti auditovanému `main`. PR sám uvádza, že neprebehol reálny dual-track/microphone runtime test ani vykonanie XCTest. Preto ho teraz necherry-pickovať ani nekopírovať wholesale. Zarovnať s jeho doménovými konceptmi a po merge ho prijať cez upstream.

Xcode 26.6 je nainštalovaný a aktívny. Čistý build, smoke launch aj celý test suite sú po izolácii testov **PASS**. Detail je v časti A.

Prvý implementačný krok je hotový: verzovaný a validovaný dokumentový model FluidVoice Meo pre meeting, zdrojové médium, raw/cleaned transcript, segmenty a transkripčnú provenienciu. Jadro je samostatný SwiftPM target, zároveň je pripojené do Xcode app/test targetu. Každý cleaned segment musí odkazovať na existujúci raw segment, takže pôvodný prepis zostáva dohľadateľný.

## A. Upstream state

| Položka | Zistenie |
|---|---|
| Repo upstream | `https://github.com/altic-dev/FluidVoice.git` |
| Fork/origin | `https://github.com/meotar14/FluidVoice.git` |
| Auditovaná upstream branch | `main` |
| Commit | `ab7faa13e696423dded0119ea145b9023dfe1e63` |
| Commit | 2026-08-12, `Merge pull request #836 from YuriNachos/fix/strip-thinking-tags-stray-close` |
| Describe | `v1.6.8-16-gab7faa1` |
| Aktuálna release | [`v1.6.8`](https://github.com/altic-dev/FluidVoice/releases/tag/v1.6.8), tag commit `a76736eb398576e340f222a8c1347a6a9d6b3574`, publikované 2026-08-11 |
| Licencia | GPL-3.0; podľa README verzie od 2026-02-23 GPLv3, staršie verzie Apache-2.0 |
| Minimum OS | macOS 15 |
| Swift manifest | Swift tools 5.9 |
| Build status | **PASS** — unsigned Debug app, Xcode 26.6 (17F113) |
| Test status | **PASS** — 244 upstream XCTest + 11 FluidVoice Meo Swift Testing testov, 0 failures; bez Metal teardown abortu |
| SwiftLint | **PASS** — strict, 0 violations v 139 files |
| SwiftFormat lint | **FAIL** — 61/139 files require formatting |
| App launch | **PASS** — debug proces zostal živý pri smoke teste |
| Pracovná branch | `fluidvoice-meo/bootstrap-audit`, vytvorená z auditovaného SHA |
| Push/release | neuskutočnené |

Remotes sú nastavené správne:

```text
origin   https://github.com/meotar14/FluidVoice.git
upstream https://github.com/altic-dev/FluidVoice.git
```

Na case-insensitive macOS filesystéme sa plný fetch všetkých upstream branches nedá spoľahlivo uložiť, pretože upstream obsahuje refs líšiace sa iba veľkosťou písmen, napríklad `B/...` a `b/...`. Bežné fetch refspecy sú preto zámerne zúžené:

```text
origin:   main + fluidvoice-meo/*
upstream: main
```

Relevantné meeting refs boli pri audite načítané explicitne. Ďalšiu konkrétnu upstream vetvu treba fetchovať explicitným refspecom; migráciu `.git` na `reftable` bez samostatného dôvodu neodporúčam.

### Build status

Použitý čistý upstream bol bez našich zmien. Výsledok:

- Nainštalovaný a aktívny toolchain: Xcode 26.6, build `17F113`, `/Applications/Xcode-26.6.0.app/Contents/Developer`.
- `xcodebuild -checkFirstLaunchStatus`: exit 0.
- `swift --version`: Apple Swift 6.3.3, `arm64-apple-macosx26.0`.
- `./build.sh unsigned`: **PASS**, exit 0, `** BUILD SUCCEEDED **`.
- Produkt: `DerivedData/Build/Products/Debug/FluidVoice Debug.app`.
- SwiftPM resolved 17 source packages vrátane auditovaných pins `FluidAudio` branch `B/cohere-coreml-asr` at `2e885ba` a `transcribe-cpp-swift` 0.1.2.

Build vytvoril warnings, ale žiadny compiler/linker error. Dôležitý warning: Xcode nevedel resolve-nuť `Versions/Current` symlink v binary `CTranscribe.framework` pod iCloud workspace cestou (`Invalid argument`). Napriek tomu výsledný app bundle validoval a build skončil úspešne. Pri budúcich binary-framework problémoch presunúť checkout mimo iCloud cestu.

Reprodukčný príkaz:

```bash
./build.sh unsigned
```

### Test/lint/run status

- Pôvodný baseline: 244 testov, 2 prompt-routing failures a následný `ggml-metal` teardown abort.
- Opravený baseline: `xcodebuild test ... -destination 'platform=macOS,arch=arm64'`: **PASS**, exit 0.
- Výsledok: 244/244 testov, 0 failures, 0 unexpected; test host skončil bez Metal abortu.
- Po pripojení prvého FluidVoice Meo core kroku: 244 upstream XCTest + 6 nových Swift Testing testov, všetko **PASS**.

#### Focused baseline follow-up

Oba prompt-routing testy zlyhali aj pri samostatnom spustení, vždy iba na záverečnom `XCTAssertTrue(DictationAIPostProcessingGate.isConfigured(...))` (`DictationE2ETests.swift:1599` a `:1683`). Predchádzajúce assertions v rovnakých testoch potvrdili správny route (`ollama`, očakávaný model) a nezmenený globálny provider. Nejde teda o poradie testov ani o route resolver.

Gate na rozdiel od test setupu čítal `providerAPIKeys` zo zdieľaného produkčného macOS Keychain itemu (`com.fluidvoice.provider-api-keys`). Test vytváral overovací fingerprint pre prázdny Ollama API key, ale Keychain stav neizoloval. Oprava pridáva explicitný, nemenný credential-store vstup do route/gate resolvera; produkcia naďalej používa Keychain a testy podávajú `[:]`. Používateľský Keychain sa nemaže ani neprepisuje.

Whisper Tiny E2E test bol spustený izolovane. Samotná transkripcia prešla a `xcodebuild` vrátil `** TEST SUCCEEDED **`, ale testovací app host následne pri `XCTestMain -> exit` abortol. Crash report pre ten istý PID `86977` a čas `2026-08-13 15:39:09` potvrdzuje stack `ggml_metal_rsets_free -> ggml_metal_device_free -> __cxa_finalize_ranges -> exit` a samostatný keep-alive worker v `__ggml_metal_rsets_init_block_invoke`. Počas behu host automaticky načítal používateľský `whisper-large` cez `ASRService.initialize()` a test súčasne vytvoril vlastný `whisper-tiny` provider. Assert vzniká pri deštrukcii globálneho Metal device, kým residency-set collection ešte nie je prázdna. Je to CTranscribe/ggml Metal teardown lifecycle chyba vyvolaná app-hosted test prostredím, nie zlyhanie transkripcie.

Oprava v XCTest hoste preskakuje iba oneskorenú bežnú audio/ASR inicializáciu z `ContentView`; explicitný Whisper E2E provider sa naďalej spustí a transkribuje fixture. Izolovaný Whisper test aj celý suite následne skončili bez abortu. Assert nebol vypnutý ani maskovaný.
- Zelený result bundle: `DerivedData/Logs/Test/Test-Fluid-2026.08.13_15-47-57-+0200.xcresult`.
- Zelený result bundle po pridaní core schémy: `DerivedData/Logs/Test/Test-Fluid-2026.08.13_16-02-02-+0200.xcresult`.
- Zelený result bundle po durable storage základe: `DerivedData/Logs/Test/Test-Fluid-2026.08.13_16-08-24-+0200.xcresult`.
- `swiftlint --strict --config .swiftlint.yml Sources`: **PASS**, 0 violations v 139 files.
- `swiftformat --lint --config .swiftformat Sources`: **FAIL**, 61/139 files require formatting. Lint mode nič nezmenil.
- App launch: **PASS**. `FluidVoice Debug.app` sa cez LaunchServices spustil a proces zostal živý po 3 sekundách. Po smoke teste boli dočasné debug inštancie ukončené.
- Dictation, microphone capture, model download a reálny transcription runtime: **NOT PROVEN**, pretože by vyžadovali TCC povolenia a model download; tento audit ich automaticky neudelil.

## B. Architecture map

### Build a aplikácia

- `Package.swift` — SwiftPM dependencies a executable target `Fluid`.
- `Fluid.xcodeproj/project.pbxproj` — Xcode app projekt, test target a build nastavenia.
- `build.sh` — public/private/unsigned build orchestration; verejný build neobsahuje privátny Fluid Intelligence runtime.
- `Sources/Fluid/AppDelegate.swift` — lifecycle, bootstrap analytics, menu bar a shutdown.
- `Sources/Fluid/ContentView.swift` — hlavná SwiftUI navigácia a veľká časť app orchestration.
- `Sources/Fluid/Services/AppServices.swift::AppServices` — `@MainActor` singleton a lazy service container; vhodný integračný bod, ale nie plnohodnotný DI container.

### Audio

- `Sources/Fluid/Services/ASRService.swift::ASRService` — životný cyklus dictation, provider selection, capture pipeline, streaming/final transcription a text transforms.
- `Sources/Fluid/Services/DirectCoreAudioInput.swift` — nízkoúrovňový live microphone input.
- `Sources/Fluid/AudioCapturePipeline.swift` — live buffer/resampling pipeline.
- `Sources/Fluid/Services/AudioBufferConverter.swift` — downmix a resampling na mono Float32, typicky 16 kHz.
- `Sources/Fluid/Services/MeetingTranscriptionService.swift` — napriek názvu ide na `main` hlavne o import a batch spracovanie jedného audio/video súboru.
- `Sources/Fluid/UI/MeetingTranscriptionView.swift` — file picker/drop a výsledok file transcription.

`ASRService` je optimalizovaný na dictation. Pre dlhý meeting capture ho nereuseovať ako session owner. Rovnaký záver má aj rozpracovaný upstream meeting PR.

### STT providery

- `Sources/Fluid/Services/TranscriptionProvider.swift::TranscriptionProvider`
- `Sources/Fluid/Services/FluidAudioProvider.swift`
- `Sources/Fluid/Services/ParakeetRealtimeProvider.swift`
- `Sources/Fluid/Services/WhisperProvider.swift`
- `Sources/Fluid/Services/NemotronProvider.swift`
- `Sources/Fluid/Services/AppleSpeechProvider.swift`
- `Sources/Fluid/Services/AppleSpeechAnalyzerProvider.swift`
- `Sources/Fluid/Services/ExternalCoreMLTranscriptionProvider.swift`
- `Sources/Fluid/Persistence/SettingsStore.swift::SpeechModel`

### Diarizácia

- `Sources/Fluid/Services/SpeakerDiarizationService.swift::SpeakerDiarizationService`
- `Sources/Fluid/Services/MeetingTranscriptionService.swift` — voliteľný diarization-first file flow a fallback na obyčajnú transkripciu.
- `Sources/Fluid/UI/MeetingTranscriptionView.swift` — prepínač speaker labels a očakávaný počet hovoriacich.

Na Apple Silicon je už integrovaný `FluidAudio.OfflineDiarizerManager`. Intel implementácia je explicitne unsupported. Výsledok obsahuje časové speaker turns a stabilné generické labels podľa poradia výskytu. UI na `main` neobsahuje perzistentné manuálne premenovanie speakerov.

### AI

- `Sources/Fluid/Networking/AIProvider.swift::AIProvider` — jednoduchšia/legacy abstrakcia.
- `Sources/Fluid/Services/LLMClient.swift::LLMClient` — hlavný OpenAI-compatible chat/responses transport, streaming a tools.
- `Sources/Fluid/Services/ModelRepository.swift::ModelRepository` — built-in providery, endpointy a model katalóg.
- `Sources/Fluid/Services/DictationPostProcessingService.swift` — výber promptu/provideru pre dictation cleanup.
- `Sources/Fluid/Services/PrivateAIProvider.swift` — open-source interfaces/stubs a compile-time bridge gate pre privátny Fluid Intelligence provider.

### Persistence

- `Sources/Fluid/Persistence/SettingsStore.swift`
- `Sources/Fluid/Persistence/TranscriptionHistoryStore.swift`
- `Sources/Fluid/Persistence/FileTranscriptionHistoryStore.swift`
- `Sources/Fluid/Persistence/ChatHistoryStore.swift`
- `Sources/Fluid/Persistence/DictationAudioHistoryStore.swift`
- `Sources/Fluid/Services/PronunciationDictionaryStore.swift`

### UI navigácia

`Sources/Fluid/ContentView.swift::SidebarItem` má položku `meetingTools`, ktorá sa zobrazuje ako **File Transcription** a otvára `MeetingTranscriptionView`. Ide o malý, ale priamy upstream integration seam. FluidVoice Meo má pridať jednu vlastnú sidebar položku a izolovaný feature root, nie rozširovať ďalšiu logiku v už veľkom `ContentView`.

## C. STT architecture

`TranscriptionProvider` abstrahuje:

```swift
prepare(progressHandler:)
transcribe(_ samples: [Float])
transcribeStreaming(_ samples: [Float])
transcribeFinal(_ samples: [Float])
transcribeDictionaryTraining(_ samples: [Float])
prefersNativeFileTranscription
transcribeFile(at:)
modelsExistOnDisk()
clearCache()
```

Vstup je deklarovaný ako 16 kHz mono PCM Float32. `ASRService.transcriptionProvider` prepína implementáciu podľa `SettingsStore.shared.selectedSpeechModel`:

- Apple Speech Analyzer / Apple Speech;
- FluidAudio pre Parakeet;
- Parakeet realtime;
- external CoreML provider pre Cohere;
- Nemotron modes;
- defaultne Whisper.

`ASRService.fileTranscriptionProvider` iba sprístupní rovnaký zvolený provider file service.

Aktuálny `ASRTranscriptionResult` obsahuje len:

```text
text
confidence
optional pronunciationEnrollment
```

Neobsahuje segmenty, word/segment timestamps, jazyk, decode parametre ani diagnostické metadata. Preto sú požiadavky FluidVoice Meou na traceability a reprodukovateľnosť cez súčasný protocol **NOT PROVEN / nedostatočné**.

### Odporúčaná seam

Nevytvárať druhý paralelný `SpeechTranscriptionEngine` s duplicitným model lifecycle. Zaviesť FluidVoice Meo-facing protocol, ktorý je bohatší a adaptuje upstream providery:

```swift
protocol MeetingTranscriptionEngine {
    var capabilities: TranscriptionCapabilities { get }
    func transcribe(_ request: MeetingTranscriptionRequest) async throws -> MeetingTranscript
}
```

`MeetingTranscriptionRequest` musí fixovať model, jazyk, decoding config, chunk policy a terminology hints na začiatku jobu. `MeetingTranscript` musí obsahovať stabilné segment IDs, start/end, text, confidence/uncertainty a backend metadata. Jednoduchý `FluidVoiceProviderAdapter` môže dočasne vrátiť chunk-level segmenty. Pre kvalitný Whisper flow treba zachovať segment timestamps z backendu.

Najmenší upstream-core zásah je backward-compatible rozšírenie `ASRTranscriptionResult` o voliteľné segmenty a metadata. Alternatíva je FluidVoice Meo-specific Whisper adapter, ale ten by duplikoval download/session lifecycle z `WhisperProvider`. Rozhodnutie potvrdiť až po zostavení `TranscribeCpp` dependency; presný verejný segment API mimo už použitého `RunOptions(timestamps: .segment)` je zatiaľ **NOT PROVEN**.

## D. Whisper pipeline

### Aktuálny flow

```text
audio/video file
→ AVAudioFile
→ pevné, neprekrývajúce sa bloky po 20 minútach
→ AudioBufferConverter: downmix + resample na 16 kHz mono Float32
→ WhisperProvider
→ TranscribeCpp session + GGUF Q8 model
→ RunOptions(timestamps: .segment)
→ transcript.text
→ texty blokov spojené jednou medzerou
```

Konkrétne:

- `WhisperProvider.modelDirectory`: `~/Library/Caches/WhisperModels`.
- Download: `handy-computer/<model>-gguf`, presný `*-Q8_0.gguf` súbor a validácia veľkosti.
- Apple Silicon používa Metal backend; Intel CPU backend.
- `WhisperProvider.transcribe` odmietne menej než 1 sekundu, volá `session.run(... timestamps: .segment)` a potom zahodí segmenty; vracia iba `transcript.text` s hardcoded confidence `1.0`.
- `MeetingTranscriptionService` číta približne 20-minútové bloky bez overlapu, VAD a seam reconciliation.

### Čo dnes nie je potvrdené/implementované

- explicitný Whisper jazyk pre current main;
- Slovak language pin;
- initial prompt/contextual vocabulary;
- beam size, temperature fallback alebo no-speech tuning;
- VAD-based chunking;
- overlap + seam merge;
- repetition-loop detector;
- hallucination suppression;
- word timestamps a alignment;
- zachovanie decode metadata.

Preto súčasný long-form flow nie je dostatočný pre dôveryhodný FluidVoice Meo transcript. Open [PR #674](https://github.com/altic-dev/FluidVoice/pull/674) rieši výber Whisper jazyka, ale kým nie je merged a overený, nebrať ho ako hotovú capability.

### KInIT

Model [`kinit/whisper-large-v3-sk`](https://huggingface.co/kinit/whisper-large-v3-sk) je Apache-2.0, Transformers/Safetensors, približne 6.18 GB. Aktuálny FluidVoice provider očakáva konkrétny GGUF Q8 artefakt z iného repository layoutu. KInIT weights teda nemožno iba vložiť do existujúceho cache adresára.

Možnosti pre benchmark spike:

1. lokálny helper s Transformers/MLX a explicitným IPC contractom;
2. overená konverzia/quantizácia do whisper.cpp-compatible GGUF;
3. samostatný Swift/CoreML backend, ak vznikne reprodukovateľná konverzia.

Pre MVP použiť upstream Whisper Large ako baseline. KInIT zaradiť ako samostatný benchmark milestone s reálnou hodinovou poradou, VAD, overlapom, timestamps a automatickou detekciou repetition loops. Kvalita/kompatibilita konvertovaného KInIT GGUF je **NOT PROVEN**.

## E. Custom Dictionary

### Aktuálna implementácia

`SettingsStore.CustomDictionaryEntry` ukladá `triggers: [String]` a `replacement: String` ako JSON v `UserDefaults`. Triggers sa normalizujú na lowercase.

`ASRService.applyCustomDictionary`:

- skompiluje regexy;
- case-insensitive match s word boundaries;
- zoradí dlhšie patterns pred kratšími;
- postupne robí replacement.

Je to teda prevažne **post-processing search/replace**, hoci robustnejší než triviálne case-sensitive replace. V dictation cestách sa typicky aplikuje po odstránení filler words a pred ďalším formátovaním.

Zásadné zistenie: hlavný `MeetingTranscriptionService` file flow volá priamo `provider.transcribe(samples)` a na výsledok generický `ASRService.applyCustomDictionary` neaplikuje. Custom Dictionary preto nie je konzistentne rozšírený na File/Meeting Mode.

### Provider-specific využitie

- `ParakeetVocabularyStore` vie premeniť replacements/triggers na weighted vocabulary terms; ide o pre/inference boosting, ak je zapnutý.
- `PronunciationDictionaryStore` ukladá voice enrollment embeddings do `~/Library/Application Support/FluidVoice/pronunciation-dictionary-v1.json`.
- Pronunciation matching je v current main viazaný na podporované Parakeet modely a krátke samples; Whisper ho nepoužíva.
- Whisper decoding prompt z Custom Dictionary: **NOT IMPLEMENTED / NOT PROVEN**.

### Návrh FluidVoiceMeoTerminologyService

Vrstvy, od najvšeobecnejšej po najšpecifickejšiu:

```text
global
company
customer/vendor
meeting
participant names
```

Každý term má canonical form, aliases, optional pronunciation/hint, scope, priority a audit metadata. Aplikácia:

1. pre-decode hints iba ak ich engine capability explicitne podporuje;
2. po STT kandidátová korekcia na úrovni segmentov/tokenov;
3. korekcia iba pri dostatočne presnej fonetickej/lexikálnej zhode;
4. uložiť každú zmenu ako patch `raw span → replacement`, rule ID a confidence;
5. pri neistote zachovať raw text alebo označiť `[unclear]`;
6. raw transcript nikdy neprepísať.

Existujúci FluidVoice slovník sa môže importovať ako `global` adapter, ale nesmie byť jediným FluidVoice Meo terminology engine.

## F. AI enhancement

`LLMClient` už poskytuje OpenAI-compatible HTTP transport, chat completions/responses, streaming a tool support. `ModelRepository` má built-in:

- Ollama: `http://localhost:11434/v1`;
- LM Studio: `http://localhost:1234/v1`;
- OpenAI a ďalších cloud providerov.

Ollama je teda technicky reuse-nuteľný už dnes bez API key, ak model poskytuje OpenAI-compatible endpoint. Nie je však hotový meeting-intelligence layer.

### Fluid Intelligence boundary

`PrivateAIProviderRegistry` a verejné protocols/stubs sú v open-source codebase. Skutočný provider sa inštaluje iba pod compile flagom `PRIVATE_AI_PROVIDER` cez `PrivateAIProviderBridge.install()`. Verejný `build.sh` private runtime neobsahuje. FluidVoice Meo na túto vrstvu nesmie závisieť.

### Návrh

Vytvoriť vlastný:

```swift
protocol MeetingIntelligenceProvider {
    func generateMinutes(from transcript: CleanTranscript,
                         request: MinutesRequest) async throws -> MeetingMinutes
}
```

Prvá implementácia `OllamaMeetingIntelligenceProvider` môže reuse-nuť sieťový transport `LLMClient`, ale musí mať vlastný prompt/schema contract:

- vstup len cleaned transcript + segment IDs/timestamps; nikdy audio;
- strict JSON schema pre summary, topics, decisions, actions, open questions a follow-ups;
- decision/action/deadline musí mať `sourceSegmentIDs`;
- `owner` a `deadline` sú nullable; model ich nesmie domyslieť;
- response sa validačne odmietne pri neexistujúcom source ID;
- ukladať provider, endpoint class (`local`/`cloud`), model, prompt version, generation params, čas a schema version;
- local provider je default; cloud sa neskôr pridáva iba explicitným opt-in feature modulom.

Privacy poznámka: `LLMClient` debug logging treba pred meeting použitím auditovať a redigovať. Request body môže obsahovať transcript. Bez samostatného testu nesmie meeting transcript skončiť v logoch.

## G. Storage

### Čo používa FluidVoice

| Dáta | Uloženie |
|---|---|
| Settings | `UserDefaults.standard`, scalars a JSON blobs |
| Dictation history | JSON blob `TranscriptionHistoryEntries` v UserDefaults; obsahuje raw/final text a optional audio metadata |
| File transcription history | JSON blob `FileTranscriptionHistoryEntries`, max 50; text, confidence, duration, filename, optional speaker segments |
| Command chat history | JSON blob `CommandModeChatSessions`, max 30 |
| Dictation audio | WAV files v `~/Library/Application Support/FluidVoice/DictationAudioHistory` |
| Pronunciation profiles | `~/Library/Application Support/FluidVoice/pronunciation-dictionary-v1.json` |
| Whisper models | `~/Library/Caches/WhisperModels` |
| FluidAudio models | FluidAudio cache, typicky `~/Library/Application Support/FluidAudio/Models` |
| Parakeet realtime | pod `~/Library/Application Support/FluidAudio/Models/...` |
| Nemotron | user cache directory podľa model folder hint |

File transcription history nekopíruje a nezachová pôvodný importovaný audio súbor. Nemá oddelený immutable raw transcript a cleaned transcript. UserDefaults blob s limitom 50 nie je vhodný ako source of truth pre firemné meetingy.

Repo linkuje `sqlite3`, ale v analyzovanom flow sa používa pre analytics DB, nie pre meeting persistence.

### Odporúčaný FluidVoice Meo storage

Hybrid: filesystem ako source of truth pre veľké a verzované artefakty + SQLite index pre list/search/status.

```text
~/Library/Application Support/FluidVoice Meo/Meetings/<meeting-uuid>/
├── manifest.json
├── audio/
│   ├── original.<ext>
│   └── normalized-16k.wav          optional/cache
├── transcript/
│   ├── raw.v1.json
│   ├── clean.v1.json
│   └── corrections.v1.json
├── diarization/
│   └── turns.v1.json
├── intelligence/
│   └── minutes.v1.json
└── exports/
```

`fluidvoice-meo.sqlite` obsahuje meeting metadata, processing jobs/status, participant labels, artifact hashes/versions, full-text index a referenčné väzby; audio a veľké JSON blobs ostávajú vo filesystéme.

Bezpečnostné pravidlá:

- adresáre `0700`, súbory `0600`;
- atomic temp-write + rename;
- SHA-256 originálneho audia a každého derivovaného artefaktu;
- raw transcript immutable; cleanup vytvára novú revision;
- explicitná retention/delete politika vrátane model/cache artefaktov;
- žiadna iCloud/cloud synchronizácia bez opt-in;
- telemetry v FluidVoice Meo deriváte defaultne OFF. Current upstream má `shareAnonymousAnalytics` defaultne `true`, čo je v konflikte s FluidVoice Meo požiadavkou a musí sa zmeniť alebo izolovať v bootstrap configuration;
- Keychain iba pre budúce optional cloud secrets, nikdy plaintext DB/UserDefaults.

SwiftData/Core Data neodporúčam ako source of truth pre MVP: pridáva migration/opaque-store coupling a nepomáha s veľkými audiosúbormi ani reprodukovateľnými JSON artefaktmi. SQLite + filesystem je transparentnejší a exportovateľný.

## H. Relevant upstream work

| Práca | Stav a odporúčanie |
|---|---|
| [PR #796 — offline meeting transcription M1](https://github.com/altic-dev/FluidVoice/pull/796) | **WAIT/TRACK.** Draft, 19 commitov v analyzovanej branch family, durable capture/recovery/diarization. Necherry-pickovať 16k+ riadkov bez upstream merge a reálneho runtime proof. Zarovnať doménové IDs, session state a artifacts. |
| [PR #716 — Voice Memos + batch file transcription](https://github.com/altic-dev/FluidVoice/pull/716) | **WAIT/MERGE FROM UPSTREAM.** Veľmi relevantné pre import UX; rieši AppKit file promises, multi-select, queue, cancellation a shared-model arbitration. Nekopírovať paralelný batch coordinator. |
| [Issue #219 — Voice Memos batch](https://github.com/altic-dev/FluidVoice/issues/219) | Pokryté PR #716. Trackovať cez PR. |
| [PR #674 — Whisper language selection](https://github.com/altic-dev/FluidVoice/pull/674) | **WAIT/REVIEW.** Potrebné pre Slovak pin, ale stále open. Po merge prijať upstreamom; dovtedy FluidVoice Meo request musí fixovať language v vlastnom engine adapteri. |
| [PR #763 — Cohere long-form](https://github.com/altic-dev/FluidVoice/pull/763) | **IGNORE pre FluidVoice Meo MVP**, ale jeho seam/overlap pripomienky potvrdzujú, že 20-minútové outer chunks sú rizikové. |
| [PR #715 — loopback Local API](https://github.com/altic-dev/FluidVoice/pull/715) | **IGNORE pre MVP.** FluidVoice Meo nepotrebuje exponovať transcript cez API. |
| [PR #512 — local API/debug logging privacy](https://github.com/altic-dev/FluidVoice/pull/512) | **TRACK bezpečnostné opravy**, najmä ak zostane Local API alebo verbose logging v deriváte. Nezapínať API v MVP. |
| [PR #513 — empty dictionary replacements](https://github.com/altic-dev/FluidVoice/pull/513) | **IGNORE/RECHECK.** Narrow dictation behavior, nie meeting terminology architecture; current `main` už obsahuje whitespace-aware replacement zmeny. |
| [Issue #843 — crash po ~50-min recording bez history](https://github.com/altic-dev/FluidVoice/issues/843) | **HIGH-RISK SIGNAL.** Potvrdzuje potrebu durable chunks, recovery a write-before-process. |
| v1.6.8 file diarization / merged PR #378 | **REUSE.** Current main už má optional offline speaker labeling; neimplementovať druhý diarizer pre import MVP. |

### Rozpracovaná meeting branch

Lokálne auditovaná `upstream/meeting/prd-capture-amendments`:

```text
head: 105aeefa19b5ed7ee89373240046e6ec14374c78
vs main: 19 commits, 29 files, +16640/-646
```

Obsahuje `MeetingCaptureEngine`, `MeetingAudioChunkWriter`, `MeetingSessionCoordinator`, `MeetingSessionStore`, `MeetingProcessingPipeline`, recovery tests a speaker correction model. Storage je filesystem/JSON, private POSIX permissions. Branch zároveň explicitne odkladá summary/action items a pôvodne je English-only. Najnovšia dokumentácia ustupuje od persistent voice profiles kvôli biometric/privacy riziku. FluidVoice Meo nemá v MVP pridávať calendar identity; manuálne pomenovanie speakerov je bezpečnejšie.

## I. FluidVoice Meo architecture proposal

### Zásada

FluidVoice Meo feature izolovať do nových adresárov/targets a upstream core meniť len cez malé integration seams. Nevkladať meeting orchestration do `ASRService` ani `ContentView`.

Odporúčaná štruktúra:

```text
Sources/
├── Fluid/                         upstream app
│   └── FluidVoiceMeoIntegration/         tenké app/UI adaptéry
├── FluidVoiceMeoCore/
│   ├── Domain/
│   ├── Storage/
│   ├── Pipeline/
│   ├── Terminology/
│   └── Intelligence/
├── FluidVoiceMeoStorage/
└── FluidVoiceMeoUI/
```

Ak samostatné SwiftPM targets spôsobia neúmerný zásah do Xcode projektu, prvý commit môže použiť `Sources/Fluid/FluidVoiceMeo/...`; cieľom však ostáva presun čistého domain/storage kódu do oddelených targetov. Nerozhodnúť bez fungujúceho Xcode build/test.

### Domain

```swift
Meeting
MeetingArtifact
TranscriptSegment
RawTranscript
CleanTranscript
TranscriptCorrection
Speaker
SpeakerTurn
MeetingMinutes
Decision
ActionItem
OpenQuestion
FollowUp
ProcessingRun
ModelProvenance
```

Každý segment má stabilné UUID, časový interval, channel/source, text a uncertainty. Clean segment odkazuje na raw segment a correction patches. Každý decision/action/deadline odkazuje na existujúce segment IDs.

### Services/protocols

- `MeetingImportService` — security-scoped access, kontrolovaný copy originálu, hash a media metadata.
- `MeetingPipelineCoordinator` — durable state machine: imported → transcribing → rawSaved → cleaning → cleanSaved → generatingMinutes → complete/failed.
- `MeetingTranscriptionEngine` — bohatý adapter nad upstream STT.
- `FluidVoiceMeoTerminologyService` — layered terms a auditovateľné corrections.
- `TranscriptCleanupService` — deterministic cleanup + optional local-LLM patch proposal; nikdy summary.
- `MeetingDiarizationProvider` — optional capability, prvá implementácia adaptuje upstream FluidAudio service.
- `MeetingIntelligenceProvider` — prvá implementácia Ollama.
- `MeetingRepository` — domain API nad filesystem; prípadný SQLite index je odvodený a rebuildable, nie source of truth.
- `MeetingArtifactStore` — atomic files, hashes, revisions, retention.
- `MeetingExportService` — Markdown/JSON neskôr PDF/DOCX; export nie source of truth.

### Dependency injection

`FluidVoiceMeoFeatureContainer` má vlastniť repository, engine adapters, terminology, cleanup a intelligence. `AppServices` dostane iba lazy `fluidVoiceMeoFeature` factory alebo `ContentView` dostane feature root. V testoch sa protokoly nahradia deterministic fakes.

### Diarizácia — kandidáti

1. **FluidAudio `OfflineDiarizerManager` — odporúčané.** Už je v dependency grafe a current main ho používa. Native Swift/CoreML, Apple Silicon, file API s disk-backed/memory-mapped spracovaním a lokálne staged models. Najnižšie integračné riziko. Riziko: dependency je aktívne vyvíjaná a kvalitu treba merať na našich miestnostiach/mikrofónoch.
2. **pyannote.audio community-1 helper.** Silný referenčný Python/PyTorch pipeline, lokálny runtime; potrebuje Python stack, ffmpeg/torchcodec, prijatie model podmienok a Hugging Face token pri získaní modelu. Má voliteľnú telemetry, ktorú by FluidVoice Meo musel explicitne vypnúť. Vyššie packaging/upgrade riziko na macOS; vhodný ako benchmark oracle, nie prvá shipping implementácia.
3. **sherpa-onnx helper/native wrapper.** Má offline diarization C API a Swift example. Potenciálne stabilný local C++/ONNX boundary, ale pridáva ďalšie binaries/model lifecycle a v tomto audite nebol otestovaný v app sandbox/signing/runtime. **NOT PROVEN** na našom meeting datasete.

MVP diarizáciu odložiť. Nasledujúci milestone má reuse-nuť FluidAudio a pridať manuálne rename/reassign/merge/undo s uložením mappingu v meeting store. Persistent voiceprint identity defaultne nevytvárať.

## J. MVP implementation plan

### Krok 0 — stabilizovať upstream gate (**HOTOVO**)

- **Výsledok:** reprodukovateľný build/run, 244/244 testov PASS a žiadny `ggml-metal` teardown abort.
- **Files touched:** iba upstream testability seams, testy a XCTest-host startup guard; žiadne FluidVoice Meo feature files.
- **Risk odstránený:** pôvodné baseline failures sa nebudú nesprávne pripisovať FluidVoice Meo.
- **Test:** `./build.sh unsigned`, celý `xcodebuild test`, app launch a neskôr explicitný dictation smoke test.
- **Dependencies:** Xcode 26.6 je nainštalovaný; microphone/accessibility súhlas je potrebný iba pre reálny dictation runtime test.

### Krok 1 — FluidVoice Meo domain a schema

- **Stav:** **HOTOVO** v commite `82ee726`; 6 core testov PASS spolu s 244 upstream testami.
- **Goal:** stabilné meeting/segment/artifact/provenance typy a JSON schemas.
- **Files touched:** nové `Sources/FluidVoiceMeoCore/Domain/*`, `Tests/FluidVoiceMeoCoreTests/*`, minimum `Package.swift`/Xcode project wiring.
- **Risk:** schema diverguje od upstream PR #796.
- **Test:** Codable round-trip, schema-version migration fixtures, invalid source references rejected.
- **Dependencies:** rozhodnúť kompatibilitu s upstream `MeetingModels` pred commitom.

### Krok 2 — durable storage (**ZÁKLAD HOTOVÝ**, commit `92de97c`)

- **Goal:** import vytvorí meeting, bezpečne skopíruje originál, hashne ho a obnoví stav po páde.
- **Implementované:** filesystem je autoritatívny source of truth; import ide cez privátny staging, hash SHA-256 sa počíta zo skopírovaného originálu a až potom sa celý adresár atomicky presunie pod UUID meetingu. `document.json` je validovaný pri každom decode/save. Duplicita rovnakého obsahu reuse-ne existujúci meeting. Startup odstráni iba nedokončené `.staging-*` adresáre.
- **Files touched:** nové `Sources/FluidVoiceMeoCore/Storage/*`, repository/storage tests a minimálne Xcode wiring.
- **Risk:** partial writes, disk full, symlink/path traversal, nekonzistentný DB/file state.
- **Test:** import/copy/hash/load, raw transcript save, crash recovery, duplicate import, symlink rejection a POSIX `0700/0600` permissions sú PASS. Delete/retention a deterministický disk-full fault test ešte chýbajú.
- **Dependencies/decision:** Krok 1; SQLite sa do MVP základu nepridáva. Ak bude treba rýchle fulltext/listovanie, vznikne iba rebuildable index nad autoritatívnymi meeting adresármi.

### Krok 3 — file import UI (**HOTOVO**)

- **Výsledok:** nový sidebar vstup `FluidVoice Meo` otvára lokálny meeting archív. File picker prijíma jeden audio/video súbor, repository ho počas security-scoped prístupu skopíruje do privátneho storage a UI zobrazí zoznam, detail, zdrojové metadata, SHA-256 a stav spracovania.
- **Files touched:** `Sources/Fluid/UI/FluidVoiceMeoView.swift`, minimálna sidebar integrácia v `ContentView`, view-model persistence test a Xcode test-target wiring.
- **Rozsah:** bez Voice Memos batch duplicácie a bez STT. Po importe sa zobrazuje explicitný stav `Ready for transcription`; Whisper sa pripája až v Kroku 4.
- **Risk:** security-scoped prístup sa drží iba počas synchronizovaného lokálneho importu. Persistent bookmark nie je potrebný, pretože ďalšie spracovanie používa privátnu kópiu. Unsupported obsah blokuje systémový picker; samostatný negatívny picker UI test zatiaľ chýba.
- **Test:** celý macOS suite **PASS** — 256/256 testov, 0 failures, 0 skipped. Nový test dokazuje import a načítanie rovnakého meetingu po vytvorení nového view modelu.
- **Dependencies:** Kroky 1–2; sledovať PR #716.

### Krok 4 — Whisper baseline s timestamps

- **Goal:** Whisper Large → immutable raw transcript so segment IDs a časmi.
- **Files touched:** `FluidVoiceMeoCore/Transcription/*`; malý upstream adapter/optional result extension iba ak nutný.
- **Risk:** backend timestamps API, 20-min seams, memory/model contention, zmena modelu počas jobu.
- **Test:** krátke fixture, hodinová slovenská porada, deterministické chunk boundaries, cancel/resume, source audio alignment, dictation regression.
- **Dependencies:** fungujúci Xcode/dependencies; zamknutý model/language config pre celý run.

### Krok 5 — terminology a conservative cleanup

- **Goal:** raw → clean s auditovateľnými patches, bez zmeny významu.
- **Files touched:** `FluidVoiceMeoCore/Terminology/*`, `TranscriptCleanupService`, cleanup UI diff.
- **Risk:** false-positive vendor corrections a LLM rewriting.
- **Test:** golden Slovak/vendor corpus; raw immutable; ambiguous corrections remain raw/`[unclear]`; repetition loops removed iba pri definovanej mechanical rule.
- **Dependencies:** Krok 4; seed zo súčasného Custom Dictionary adaptera.

### Krok 6 — Ollama meeting intelligence

- **Goal:** local summary, decisions a action items s validnými source IDs.
- **Files touched:** `FluidVoiceMeoCore/Intelligence/*`, `OllamaMeetingIntelligenceProvider`, schemas/prompts.
- **Risk:** hallucinated owners/deadlines, oversized context, transcript in logs, endpoint unavailable.
- **Test:** schema validation, unknown source rejection, null owner/deadline, offline/no-network test, prompt-injection fixtures, no-audio/no-cloud assertions.
- **Dependencies:** Krok 5; lokálny Ollama model vybraný samostatným benchmarkom.

### Krok 7 — meeting detail

- **Goal:** zobraziť audio metadata, raw/clean transcript, summary, decisions/actions a source jump.
- **Files touched:** `FluidVoiceMeoUI/MeetingDetail/*`.
- **Risk:** veľký transcript blokuje SwiftUI/main actor.
- **Test:** 1–3 h synthetic transcript, search/jump, accessibility, resize, app relaunch.
- **Dependencies:** Kroky 2–6.

### Krok 8 — privacy/release gate MVP

- **Goal:** local-only default dokázaný testami; analytics OFF; žiadne transcript request-body logs.
- **Files touched:** malá bootstrap/privacy konfigurácia, tests, documentation.
- **Risk:** zdedené upstream analytics/cloud defaulty.
- **Test:** network deny test počas celého import→minutes flow, filesystem permission audit, secrets scan, clean-machine install.
- **Dependencies:** všetky predošlé kroky.

### Nasledujúci milestone — diarizácia

- **Goal:** FluidAudio offline turns, manuálne rename/reassign/merge/undo, uložené mená pre všetky segmenty.
- **Files touched:** adapter, speaker domain/storage a UI; využiť upstream meeting merge, ak bude dostupný.
- **Risk:** overlap, cross-chunk identity, biometric implications, model download.
- **Test:** reálna viac-hlasová slovenská porada + DER/JER fixture, rename persistence a source traceability.
- **Dependencies:** upstream PR #796 rozhodnutie a benchmark FluidAudio vs pyannote reference.

## K. Risks

### GPLv3

Derivát a distribuované binaries musia dodržať GPLv3: zachovať copyright/licenciu, poskytnúť corresponding source a licencovať derivované dielo kompatibilne. Proprietárne closed-source rozšírenie priamo linkované do GPL app je právne riziko. Toto je technický audit, nie právne stanovisko; pred komerčnou distribúciou spraviť právnu kontrolu závislostí a model licenses.

### Fluid Intelligence

Privátny runtime nie je súčasťou verejného buildu. Dependencia naň by blokovala reprodukovateľný open-source/local-first build. FluidVoice Meo musí mať vlastný provider a default Ollama.

### Long-form Whisper

Current fixed 20-min non-overlap chunking môže deliť slová/vety, stratiť kontext a zosilniť repetition/hallucination. Segment timestamps sa zahadzujú. Bez benchmark suite nesľubovať kvalitu KInIT ani upstream Large.

### Diarizácia

DER sa mení podľa miestnosti, vzdialenosti, overlapu a mikrofónu. Generic speaker labels nie sú identity. Persistent voice embeddings môžu byť biometrické dáta; defaultne ich nevytvárať.

### Audio capture

Online meeting capture potrebuje ScreenCaptureKit/System Audio a Microphone permissions, in-room iba microphone. Device changes, sleep, app quit, disk full a recovery sú samostatné state-machine problémy. Issue #843 ukazuje riziko spracovania bez durable audio. MVP import-only ich zámerne obchádza.

### Model size/performance

KInIT Large model card uvádza približne 6.18 GB v Transformers/Safetensors; runtime RAM a výkon na cieľových Apple Silicon strojoch treba zmerať. FluidVoice Q8 GGUF Large má inú veľkosť/quality charakteristiku. Model download, disk budget, thermal throttling a konkurencia s Ollama musia byť sekvenčne koordinované.

### Upstream mergeability

Najväčšie konfliktné plochy sú `ContentView`, `ASRService`, `SettingsStore`, Xcode project a `AppServices`. Preto iba tenké hooks; doména, storage a pipeline v nových files/targets. Pred každým milestone rebase/merge `upstream/main` a compare s meeting PR.

### macOS permissions a signing

Microphone, Accessibility a prípadne Screen/System Audio vyžadujú TCC prompts a signed installed-app test. Debug/test-host úspech nie je release proof. File import musí správne držať security-scoped access, ale originál čo najskôr skopírovať do private app storage.

### Local storage/security

FileVault je mimo kontroly app. FluidVoice Meo musí minimalizovať plaintext duplicity, vylúčiť citlivé dáta z logs/analytics, mať explicitný delete/retention a neukladať API keys v UserDefaults. At-rest app-level encryption je samostatné produktové rozhodnutie; v MVP je **NOT PROVEN** a nemá sa predstierať.

### Upstream analytics default

FluidVoice anonymous analytics je defaultne ON (`SettingsStore.shareAnonymousAnalytics`). To nespĺňa požiadavku „žiadna povinná telemetria“ pre citlivý meeting produkt. FluidVoice Meo musí default zmeniť na OFF a testovať, že local-only pipeline negeneruje outbound analytics. Neodstraňovať upstream attribution.

## L. Recommendation

**Áno, FluidVoice je vhodný základ pre FluidVoice Meo — podmienečne.**

Prečo:

- natívny Swift/SwiftUI/AppKit základ a macOS permissions/audio infraštruktúra;
- fungujúca STT provider abstraction a model management;
- Whisper Large je už integrovaný cez lokálny GGUF backend;
- file import a offline FluidAudio diarizácia už existujú;
- Ollama/LM Studio OpenAI-compatible transport už existuje;
- upstream aktívne pripravuje durable meeting capture/recovery, takže dlhodobá synergia je reálna.

Podmienky:

1. akceptovať GPLv3 pre distribuovaný derivát;
2. zachovať zelený upstream baseline 244/244 testov pri každom feature kroku;
3. nezačať veľký capture refactor, kým sa nerozhodne osud draft PR #796;
4. vybudovať oddelený FluidVoice Meo domain/storage/traceability layer;
5. neviazať sa na privátny Fluid Intelligence;
6. prepnúť FluidVoice Meo analytics default na OFF a redigovať transcript logs;
7. nahradiť fixed 20-min Whisper flow dôveryhodnou timestamped long-form pipeline.

Čistý upstream sa na auditnom Macu reprodukovateľne zostavil a debug app sa spustila. Build/toolchain blocker je odstránený. Po samostatnej testability oprave je celý suite zelený: 244/244 testov a žiadny `ggml-metal` teardown abort. SwiftFormat naďalej hlási 61 historicky neformátovaných upstream files; tento existujúci format debt sa nemá miešať s FluidVoice Meo feature commitmi.

## Overené externé technické zdroje

- [FluidAudio speaker diarization guide](https://github.com/FluidInference/FluidAudio/blob/main/Documentation/Diarization/GettingStarted.md)
- [sherpa-onnx Swift diarization example documentation](https://k2-fsa.github.io/sherpa/onnx/speaker-diarization/swift.html)
- [pyannote.audio repository and community-1 instructions](https://github.com/pyannote/pyannote-audio)
- [KInIT Whisper Large V3 SK model card/files](https://huggingface.co/kinit/whisper-large-v3-sk)
