# Helldive — Local Skydive Prototype for Apple Silicon

Native macOS Swift 6 computer-use agent reproducing OpenAI Skydive's real-time perception, cooperative AI cursor, non-occluding visual overlays, and long-running autonomous control — running **100% locally on Apple Silicon** with **zero Ollama dependency**.

## Architecture

### Zero-Ollama Local Brain (`oMLX` + `Inkling-2-Mini`)
- **Self-Managed `oMLX` Sidecar (`EmbeddedOMLXServer`):** Launches and manages `omlx serve --headless` on `127.0.0.1:11436` with tiered RAM (`2 GB` hot) + paged SSD KV prefix caching.
- **Vision-Language Brain (`QwenOllamaClient`):** Drives `mlx-community/Inkling-2-Mini-oQ4e-mtp` (Apache 2.0, ~11.5 GB active RSS, Lightning MTP speculative decoding at ~75–95 tok/s) with automatic `seedSystemPrefix()` KV caching (~100% system-prefix cache hits across brand-new screenshots) and engine-level dynamic `thinking_budget`.
- **Embedded CoreML Decision Cortex (`NativeClefVisionEngine` via `FluidUse`):** In-process CoreML `FluidInference/clef-vision-0.8b-coreml` (~260–300 ms warm multimodal pass) for instant routing, off-screen app-switch detection, and passive background overlay pruning.

### Pure-Vision Active-Window Perception (`ScreenWatcher`)
- **Self-Excluding `ScreenCaptureKit` Stream:** Captures at 1:1 logical resolution (`3200×1800` on 6K displays), excludes Helldive's own process so the model never sees its own overlays/cursor, and encodes exact zero-bleed active-window crops in ~5–20 ms.
- **40×40 Vision-Patch Alignment:** Snaps all active-window (`≤1280px`) and zoomed region (`≤1040px`) crops to exact multiples of `40 px` (matching `Inkling-2-Mini`'s `40×40` patch grid with zero black padding distortion).
- **Zero-GPU Pixel-Change Watchers:** Polls `SCStream` luma signatures at ~10 Hz (`<0.5%` CPU, `0%` GPU) for `wait_for_change` and `<0.5 ms` pre/post action effect verification (`ACTION_EFFECT`).

### Native Swift Agent Harness v1 (`AgentHarness`)
- **Long-Running Task Sessions:** Dynamic step budgets (`25` normal / `150` for games & multi-stage tasks), agent-owned persistent `plan` and `memory` scratchpad, and automatic rolling milestone compaction.
- **Stuck & Oscillation Recovery:** Tracks `NO_CHANGE` effects, repeated actions, and 2-step oscillation loops (`A → B → A → B`), automatically escalating `thinking_budget` (`95 → 220`) with recovery guidance.
- **1:1 `inspect_region` Zoom & Zero-GPU `wait_for_change`:** Lets the agent zoom 1:1 onto dense sub-regions or silently wait for opponent moves / page loads without burning GPU cycles.
- **Cooperative Pause / Resume / Steer (`CooperativeCursorDriver`):** Listen-only `CGEventTap` pauses active sessions immediately on physical mouse takeover (preserving full plan + memory so you can `⌥Space` → `"resume"` or `"steer …"`), plus `Esc × 2` hard stop.

### Universal App-Agnostic Control & Non-Occluding Overlays
- **Full Mouse & Keyboard Input (`CooperativeCursorDriver` + `WindowController`):** Physical `CGEvent` clicks (`left`/`right`/`middle`/`double`), smooth interpolated drags (+ modifiers for 3D apps like Blender), scrolling, window tiling/resizing, and `.privateState` ANSI virtual-keycode typing + hotkey chains (`["cmd+t","type:url","return"]`).
- **Semantic App Frecency Registry (`AppFrecencyRegistry`):** Indexes `/Applications`, `/System/Applications`, `/System/Applications/Utilities`, and Chrome PWAs with exponential-decay frecency and LaunchServices Space-switching activation.
- **Sub-2ms Non-Occluding Callout Layout (`NonOccludingLayoutEngine` + `VisionAnalyzer`):** Combines ANE Vision OCR, saliency, caret reading corridors, and live mouse exclusion bubbles into a `64×36` integral image solved at 20 Hz with 120 Hz spring-retreat callout cards for `explain` requests.

## Prerequisites
- macOS 15+ on Apple Silicon (tested on M4 Max 64 GB)
- Swift 6 toolchain (`swift build`)
- Local `oMLX` environment + `mlx-community/Inkling-2-Mini-oQ4e-mtp` model:
  - `oMLX` binary at `~/Library/Application Support/Helldive/omlx-env/bin/omlx` (or `/opt/homebrew/bin/omlx`)
  - Model directory at `~/Library/Application Support/Helldive/Models/Inkling-2-Mini-oQ4e-mtp`
- macOS **Screen Recording** and **Accessibility** permissions granted to `Helldive.app`

## Build & Run
```bash
./scripts/bundle.sh
open dist/Helldive.app
```

## Controls
- **`⌥Space`** (`Option + Space`): Toggle floating glass command bar (supports native `⌘V`/`⌘C`/`⌘X`/`⌘A`/`⌘Z`)
- **Click / move physical mouse** while Helldive is acting: Instant cooperative pause (`⌥Space` → `"resume"`, `"continue"`, or `"steer …"`)
- **`Esc × 2`** (within 0.65 s): Hard emergency stop (cancels active run + clears overlays)
- **`Mask` pill** (or `HD` menu → `Show Layout Cost Mask`): Visualize live OCR boxes, saliency heat, caret corridor, and mouse bubble
- **Logs:** `~/Library/Logs/Helldive.log`, `~/Library/Logs/Helldive-oMLX.log`, and `~/Library/Logs/Helldive-last-frame.jpg`
