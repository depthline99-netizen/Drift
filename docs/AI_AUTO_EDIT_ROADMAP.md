# AI Auto-Edit Development Plan

## Target workflow

Reference video + raw footage -> reference-style profile -> footage analysis -> ranked shot selections -> editable timeline -> export.

This document tracks the Android-first fork. The current implementation is a measurable offline rough-cut pipeline, not a complete automatic editor.

## Existing 0.9.4 building blocks verified in this branch

- `SceneDetectController` exposes asynchronous scene detection, progress, cached analysis, seeking, splitting a clip at detected scenes, and adding markers.
- `SourceLabController` exposes per-source ranges, markers, ratings, notes, range replacement, and scene-based auto-splitting.
- The engine contains audio-analysis modules for frame analysis, onsets, events, alignment, and ducking.
- The project already has a multi-track timeline, subtitle editing, effects, keyframes, stabilization, and export paths.
- Whisper transcription assets are optional addons; a fresh build does not bundle the transcription model.

## MVP implementation sequence

### 1. Reference profile (no paid API)
Extract measurable editing characteristics from a user-selected reference:
- shot-length distribution and cut frequency;
- portrait/landscape aspect and framing;
- luminance/contrast and coarse colour distribution;
- audio loudness envelope and beat/onset intervals;
- optional speech/transcript timing when a local transcription model is installed.

The first version must label these as measurable approximations, not claim semantic understanding of story or emotion.

### 2. Raw-footage index
For each imported video:
- probe duration, dimensions, frame rate, rotation and audio streams;
- detect shot boundaries using the existing scene detector;
- sample representative frames and calculate lightweight visual descriptors;
- calculate audio onset/loudness descriptors when audio exists;
- store results in a versioned cache keyed by source identity and analysis settings.

### 3. Shot ranking and edit decision list
Rank candidate shots against the reference profile using explicit, inspectable scores:
- shot duration fit;
- aspect/framing compatibility;
- visual brightness/colour similarity;
- audio beat proximity where applicable;
- avoid duplicate/repeated source intervals and invalid/near-black ranges.

Produce an editable edit decision list (EDL) first. Do not destructively modify source files.

### 4. Timeline assembly
Create a new sequence or project copy from the EDL, using existing timeline/project APIs. Keep original media and project untouched. Add music and transitions only when the selected assets and supported timeline operations are available.

### 5. Validation
Add automated tests for:
- malformed/empty analysis inputs;
- no valid shots and all-black footage;
- repeated source intervals;
- short footage and reference/footage duration mismatch;
- EDL ordering, bounds and total duration;
- cancellation, cache invalidation and recovery.

## Constraints

- Android-first; no requirement for Claude Code, a public server, or a paid API.
- Offline analysis should be the default. Optional cloud models must be opt-in and must not block the offline path.
- Performance and memory use must be measured on a real Android device before enabling expensive frame sampling by default.
- Build success alone is not feature verification. Each milestone needs tests and an on-device editing/export check.

## Current status

- Baseline Drift 0.9.4 Android workflow builds successfully on `base-v0.9.4`.
- Added `src/qml/AutoEditPlanner.js`, registered in the QML module. It computes a reference profile from supplied shot measurements, ranks candidates with inspectable weighted scores, rejects malformed candidates and candidates where at least 80% of sampled frames are classified as full-frame black, avoids reusing overlapping source intervals, and emits a non-destructive EDL object. Ordinary dark-pixel content is not by itself grounds for rejection.
- Added `src/qml/components/android/pages/AndroidAutoEditPage.qml` and exposed **AI Shot Planner** as a general Android More Tools entry that does not require a timeline clip. Users can select and analyze reference/raw-footage videos directly from the media bin; selected-timeline-clip analysis remains an optional separate action. The page feeds measured shot duration/motion and other available metrics into the planner and displays ranked shots plus a 20-second EDL preview. The step-by-step Android workflow and current scope limits are documented in `docs/ANDROID_AI_SHOT_PLANNER.md`.
- Added an Android **Audio Mixer** tool entry backed by Drift's existing `AudioMixerPanel` and `AudioMixerStrip`. It exposes the existing multi-track mixer, music ducking, loudness analysis, and loudness normalization; it reuses native mixer functionality rather than introducing a second audio engine.
- Added an Android **Color Grade** tool entry backed by Drift's existing `ColorPanel`. It exposes the panel's Basic, Wheels, Curves, HSL, and Finishing controls on a phone-sized full-page surface. This is source integration and still needs build and on-device usability validation.
- Added an Android **Keyframe Editor** entry backed by Drift's existing `KeyframesPanel`, exposing its keyframe lanes, curve view, and clip-property editing. Touch usability, panel sizing, and keyframe save/undo behaviour still require on-device validation.
- Added an Android **Motion Tracking** entry backed by Drift's existing `TrackingPanel`, exposing point/planar tracking controls and tracker-follow workflows. Preview placement, touch precision, and tracking performance still require on-device validation.
- Exposed the existing clip **Stabilize** inspector in Android More Tools for selected video clips. It reuses Drift's native render-to-copy and keyframe stabilization modes; processing time, preview refresh, and touch usability still require on-device validation.
- Verified **proxy editing** is already reachable through the media-bin item menu: create proxies for selected video assets, link an external proxy, remove generated proxies, and monitor/cancel background proxy jobs. Proxy size and storage location are in Settings → Storage. This uses Drift's native proxy cache/renderer; Android touch-menu discoverability and actual low-memory playback still need device validation, so no duplicate proxy engine was added.
- Verified Android **autosave/recovery** is already wired: the project controller writes recovery snapshots and the Android lifecycle flushes a snapshot when the app leaves the foreground. Recovery restore/discard and last-session reopening are native features; crash/relaunch behaviour still needs final device validation.
- The page supports a separately selected reference asset, sequential raw-footage analysis, duration/motion/brightness/contrast/near-black and full-frame black measurements, ranked EDL generation, and insertion as trimmed clips on a new video track. The source-order preview also excludes shots with at least 80% full-frame-black samples and reports how many were excluded.
- The Android EDL now displays each selected segment's numeric match score (0–100) beside its source asset and trim range, so users can inspect the planner's ranking before applying the rough cut. It also displays the seven normalized score components—duration, brightness, contrast, motion, footage quality, black-frame safety and optional object labels—so each ranking is inspectable rather than a single opaque number. The current scanner does not collect a manual quality rating, so the footage-quality component defaults to a neutral 50/100 and is labelled as unrated. Optional audio rhythm is shown separately and only affects the score when both reference and candidate onset intervals are measurable.
- The sequential raw-footage batch scanner now has an explicit cancel action. Cancelling stops the active scene scan and prevents the completion handler from advancing to the next queued asset; the reference picker is disabled during the batch to avoid changing its reference mid-run. Selecting a different reference also clears the previous reference measurements and raw-footage results, preventing a new match from accidentally reusing stale analysis. The reference picker and reference scene-scan action are disabled while standalone reference-audio analysis is active, preventing overlapping analysis requests or changing the selected reference before its audio result arrives. Batch completion now reports successful and failed video scans separately, rather than making skipped failures invisible in the final summary. Sequential raw-footage audio analysis also reports how many assets produced usable rhythm data and how many audio analyses failed. It is limited to assets whose visual scan succeeded, avoiding extra decoding work for unusable candidates. The batch-footage and selected-timeline-clip analysis actions are also disabled during standalone reference-audio analysis, avoiding competing decode workloads. Individual reference-video and selected-clip scans also remain disabled for the entire batch, including the handoff between sequential video and audio scans.
- Reference and raw-footage scans now request Drift's optional YOLOX object-label pass. When the `object-model` add-on is installed, the planner compares recurring reference labels with candidate-scene labels using an inspectable subject-overlap score (15% of the ranking). If the add-on is absent, labels are empty and the score stays neutral; the core editor remains usable without a paid API or model download.
- This is limited object-category matching, not full semantic understanding: it does not identify specific people, actions, narrative meaning, relationships, or cinematic style. Object detection quality and Android performance depend on the optional model and device.
- The timeline's beat-analysis/beat-marker feature is available independently. The AI Shot Planner now uses median onset-spacing similarity as an optional audio-rhythm score and, when both the reference beat period and candidate source beat grid are measurable, snaps candidate source in/out trims to nearby candidate beats. Reference beat timestamps currently supply a median beat period rather than an exact timeline-wide cut map; shots without a reliable candidate beat grid retain their original trims.
- Audio integration review: `AudioOnsets::analyze()` provides offline spectral-flux onset detection and tempo estimation. `AudioAssetAnalysis` now decodes standalone media-bin assets directly, with cancellation/progress and a five-minute per-source cap to bound PCM memory on low-memory Android devices. If a container's audio stream ends before the video duration, analysis accepts the decoded portion only when it meets the minimum analysis length. The Android planner analyzes the reference audio and then each raw-footage video's audio sequentially, without temporary timeline clips. Audio analysis results are now persisted as compact JSON in the app cache (onsets, beat grid, BPM and confidence only; no PCM audio). The cache key includes the absolute media path, file size, modification time, duration and schema version, so replacing or changing a source invalidates its entry. Writes are atomic, the cache is capped at 128 entries, and cache misses fall back to the existing offline decoder/analyser. Cache reads reject non-finite, out-of-order or out-of-duration onset/beat timestamps and fall back to decoding the source again. Cache entries are device-local app cache, not embedded in project files, and can be cleared with the app cache.
- Added `AudioAssetAnalysis` as a worker-callable engine helper. It opens a media file with `ClipReader`, checks for an audio stream, decodes bounded 4,096-frame blocks to mono 22.05 kHz PCM, supports cancellation/progress callbacks, rejects sources over five minutes, and passes the decoded samples to the existing `AudioOnsets` analyzer.
- Exposed that helper through `SceneDetectController.analyzeAssetAudio(assetId)`, with asynchronous execution, progress properties, a completion signal carrying onset/beat times, BPM and confidence, and cancellation through the existing controller cancel action, including a late-cancel guard so a result queued for UI delivery is not reported as successful after cancellation. Added Android AI Shot Planner controls to analyze the selected reference video's audio and then measure raw-footage audio sequentially. The planner compares median detected onset spacing inside each candidate shot with the reference's median onset spacing. When both measurements are available, this contributes 10% of the match score; otherwise the visual score is unchanged. For EDL creation, a valid reference beat period and at least two candidate beats allow source trims to snap to candidate beat times, with duration constrained by the existing min/max shot and target-duration limits. The EDL marks each successfully aligned clip. This uses the reference beat period, not a full reference cut-by-cut timing map. The current reference/candidate result maps remain transient UI state, while decoded audio analysis is separately cached on device as described above. The final build must verify the new source and QML integration compile. The scene controller now also enforces mutual exclusion between scene/video analysis and asset-audio analysis, so non-UI callers cannot accidentally start competing decode jobs.
- Aspect-ratio/framing matching is not enabled yet: the current scene-analysis result does not provide a verified per-shot aspect measurement, so the planner does not pretend to score it. Duration, motion, brightness, contrast and black-frame safety remain the measured ranking inputs.
- The new scene metrics and timeline insertion are committed, but the latest commits have not yet been compiled or tested on a device. The Android smoke workflow compiles native code only; the package workflow is required to produce an installable APK.
- Validation plan: defer test execution until the final validation pass, as requested. Before calling the source complete, regenerate stale Qt translation catalogs, run the final automated validation once, and build/package the Android APK. APK installation and on-device testing remain deferred unless the user later explicitly opts in, to avoid mobile-data use. The installable multi-ABI APKs are produced by the manual **Build** workflow (`.github/workflows/build.yml`), not the compile-only Android smoke workflow. Its dispatch input is `platforms`; choose `android` to build arm64-v8a, armeabi-v7a and x86_64 artifacts. The resulting artifacts are named `android-apk-arm64-v8a`, `android-apk-armeabi-v7a` and `android-apk-x86_64`. The workflow uses a temporary signing key when no release keystore is configured, so an older CI-signed installation may need to be uninstalled before installing a new run's APK.


- Verified the Android editor's **manual multi-track timeline** is directly exposed: the phone timeline renders separate track rows, supports track resizing and vertical scrolling, lets users add track types from the plus button in the track-header corner, and can create a new track when media is dropped at a track boundary. This is native timeline editing, not an AI-generated replacement.
- Verified Android **transitions** are directly accessible at timeline cuts: transition marks show an add affordance on empty cuts and the current transition on populated cuts; tapping opens the transition picker, which can add/swap a transition or apply one across cuts. The transition picker is therefore already wired and no duplicate transition page was added.
- Verified Android **project management** entry points: the project sheet exposes Export, Save, Save As, shareable project packaging, canvas/layout, project properties, multicam, notifications and settings. The Home → Projects surface owns New/Open project actions; the editor's recovery snapshot flow is documented above. These are existing Drift workflows, not newly implemented project-management features.
- Inspected the Android **export dialog**: it offers video, audio-only and GIF modes; available codec selection; CRF or bitrate controls where supported; encoder presets; audio bitrate; project or custom frame rate; output scaling; work-area-only export; and optional use of pre-rendered sections. If selected pre-rendered sections are stale, the dialog offers re-render, render live, or export as-is choices. Android uses the system save-file picker and starts the native export job. These are existing native export capabilities; the AI Shot Planner currently only inserts an editable rough cut and does not automatically choose export settings or launch an export.

- The planner now treats null, undefined and empty-string measurements as unavailable rather than numeric zero. This keeps missing brightness, contrast, motion, duration, rating and black-frame measurements from silently biasing ranking; unknown black-frame safety remains neutral. Missing candidate or reference brightness, contrast and motion measurements now receive a neutral 0.5 component score instead of inheriting the reference average and receiving an artificial perfect match. The Android page preserves null/empty scene metrics as unavailable (including black-frame safety) rather than coercing them to numeric zero before ranking.

- The EDL builder now independently rejects missing/blank asset IDs and negative or invalid source ranges before creating timeline entries, even if a caller supplies a malformed ranked-shot list.

## Scope boundaries

Drift 0.9.4 already contains a multi-track timeline and existing keyframe, stabilization, effects, transition, and export infrastructure. The AI integration should use those native capabilities rather than reimplement them. Availability in the upstream editor does not by itself prove that each tool is exposed, performant, or fully usable in this fork's Android UI.


- Persistent audio-analysis cache: `SceneDetectController.analyzeAssetAudio()` now checks a versioned, source-fingerprinted cache before decoding. Successful offline analyses are atomically saved; subsequent sessions can reuse onset/beat/BPM results without decoding the same media again. The cache stores analysis metadata only, is bounded to 128 entries, and invalidates automatically when the source file metadata or duration changes. Cache reuse and Android storage behavior still need final build validation; on-device performance remains unverified while installation testing is deferred.

- Reference cut-rhythm matching: the AI planner retains the measured reference shot-duration distribution and scores each candidate against its closest reference shot length. This avoids reducing mixed pacing (short cuts plus longer holds) to one median duration. It remains a measured duration-pattern match, not a full frame-accurate recreation of the reference edit.

- Reference pacing is now carried into EDL construction: the planner keeps reference shot durations in their original sequence and uses the corresponding duration as each selected cut's target, bounded by the configured minimum/maximum and remaining output duration. The Android decision list shows the reference cut target beside each chosen source segment. This approximates reference pacing while still selecting footage by measured match score; it does not reconstruct exact reference cut points or guarantee every target when source scenes are too short.
- Sequence-aware candidate selection: when a reference duration sequence is supplied, the EDL builder reorders remaining candidates at each cut to favour high-scoring footage with enough source duration for that cut's target. It preserves the no-overlapping-source guard and labels generic previews separately from reference-guided targets. This is still a greedy heuristic, not a global optimal edit search.
- Per-cut visual rhythm matching: the reference profile now preserves ordered brightness, contrast, motion and duration measurements. During EDL selection, each output position favours candidates that match that reference shot's measured visual characteristics and have enough source duration. The Android EDL shows a per-cut sequence-look fit and reference cut-duration fit alongside the general match score. This is a statistical visual match only; it does not infer actions, story meaning, camera intent or full cinematic style.

## Final validation and Android delivery

- The **Tests** workflow is callable by the manually dispatched **Build** workflow. For final delivery, select branch `base-v0.9.4` in GitHub Actions → **Build** → **Run workflow** and set `platforms` to `android`. Build waits for final source validation: Linux first confirms Qt `lupdate` supports QML, refreshes `i18n/*.ts`, and commits catalog changes to this branch (with a CI-skip marker); Linux and Windows then run their test suites. If validation fails, Android packaging is skipped. This flow does not modify `main`.
- After the validation run succeeds, use GitHub Actions → **Build** → **Run workflow** and set `platforms` to `android`. The package workflow produces ABI-specific APK artifacts; use `android-apk-arm64-v8a` for an ARM64 Android phone.
- A successful workflow proves the automated checks and APK packaging completed, not device compatibility. APK installation and real-device checks of media import, reference/raw-footage analysis, rough-cut insertion, native editing tools, project recovery and export are intentionally deferred at the user's request to avoid mobile-data use.
