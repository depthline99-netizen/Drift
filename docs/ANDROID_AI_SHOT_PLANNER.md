# Android AI Shot Planner

The AI Shot Planner is an offline-first rough-cut assistant. It works from media-bin assets and does not require a clip to be placed on the timeline before opening the tool.

## Workflow

1. Import one reference video and the raw-footage videos into the media bin.
2. Open **More Tools → AI Shot Planner**.
3. Choose the reference video and run **Analyze reference video**.
4. Optionally run **Analyze reference audio rhythm**. Audio analysis is offline and currently accepts sources up to five minutes long.
5. Run **Analyze all other footage videos and audio**. Visual scans and audio scans run sequentially; the full batch can be cancelled. Audio analysis is attempted only for videos whose visual scan succeeded.
6. Choose **Match raw footage to reference** and inspect the ranked shots, score breakdown, reference cut targets, sequence-look fit and optional beat alignment.
7. Choose **Add rough cut to a new timeline track**. The operation creates trimmed clips on a separate video track and is undoable. Continue editing with Drift's native timeline tools.

## What the match measures

- Shot duration and reference cut pacing.
- Measured brightness, contrast and motion.
- Full-frame-black safety; naturally dark footage is not rejected just for having dark pixels.
- Optional object-label overlap when Drift's YOLOX object-model add-on is installed.
- Optional audio-onset rhythm and candidate beat snapping when reliable measurements exist.

## Scope and limitations

This is a statistical footage-matching and rough-cut system, not semantic story understanding. It does not identify actions, infer narrative meaning or camera intent, recreate exact reference cut points, or automatically choose final export settings. Audio matching uses median beat/onset spacing, not a complete cut-by-cut reference beat map. Missing measurements stay neutral instead of being treated as zero or as a perfect match.

Color grading, keyframes, tracking, stabilization, transitions, proxy workflows, multi-track editing, project recovery and export use Drift's existing native tools. Their availability in the source does not replace final Android build and device validation.
