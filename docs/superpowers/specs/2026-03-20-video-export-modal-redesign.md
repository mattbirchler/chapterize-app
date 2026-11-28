# Video Export Modal Redesign

## Overview

Redesign the `VideoExportView` modal from plain stock SwiftUI to a compact, polished layout. Remove the navigation bar, use a dense grid for settings, and transform the export button into a progress indicator during rendering.

## Current State

The modal uses a `NavigationStack` with toolbar buttons, stock `Picker`/`Toggle`/`ColorPicker` controls in a `.regularMaterial` card, and a separate `ProgressView` section. The layout is plain and vertically sprawling.

## Design

### Layout Structure (no NavigationStack, no toolbar)

Top to bottom, no scrolling needed:

1. **Video Preview** — the existing `VideoPreviewMockup` in a rounded rect with a subtle border (`rgba(255,255,255,0.08)` in dark mode). Aspect ratio 16:9, clipped with 12pt corner radius.

2. **Settings Grid** — a 2-column grid:
   - **Appearance** (Light/Dark) — `Picker` with `.segmented` style inside a rounded background cell
   - **Resolution** (720p/1080p) — same treatment
   - Each cell: label above, segmented control below, `rgba(255,255,255,0.06)` background, 8pt corner radius

3. **Accent + Subtitles Row** — two equal-width cells side by side:
   - **Accent Color** — label left, `ColorPicker` right (minimal style)
   - **Subtitles** — label left, `Toggle` right (only shown when subtitles exist)
   - If subtitles don't exist, accent color cell spans full width
   - Same background treatment as grid cells

4. **Action Button** — full-width rounded button that changes based on state (see States below)

5. **Cancel Link** — centered text button below the action button, subtle secondary color

### States

**Idle:**
- Action button: blue background, white text "Export Video"
- Cancel link: secondary gray "Cancel"
- All settings enabled

**Exporting:**
- Settings dim to ~40% opacity, interaction disabled (action button and cancel link remain interactive)
- Action button: transparent with blue border, filled from left with `accentColor.opacity(0.25)` proportional to progress. Text shows "Rendering... XX%" in accent color.
- Cancel link: red text "Cancel Export"

**Completed:**
- Settings remain dimmed
- Small green checkmark + "Video ready" text centered above button
- Action button: green background (#34C759), white text "Save Video"
- Cancel link: secondary gray "Close"
- Tapping "Save Video" triggers the file exporter; after save completes, the modal dismisses. If the user cancels the save dialog, the modal stays on the completed state.

**Failed:**
- Settings re-enable (full opacity)
- Error message shown above button with warning icon
- Action button returns to idle state (blue "Export Video") for retry
- Cancel link: secondary gray "Cancel"

### Sizing

- macOS: `frame(minWidth: 480, idealWidth: 520, minHeight: 400, idealHeight: 480)`
- iOS: uses default `.sheet` presentation; content fits naturally without scrolling on standard screen sizes
- Padding: 20pt around content
- Spacing: 12pt between major sections, 8pt between grid cells

### Accent Color Persistence

Already implemented — the user's accent color choice persists via UserDefaults.

### File Changes

Only `VideoExportView.swift` needs to change. The `VideoPreviewMockup`, `MP4Document`, and accent color persistence helpers remain as-is.

## Out of Scope

- Changes to the video renderer (`VideoFrameRenderer.swift`)
- Changes to `AppState` export logic
- New dependencies or custom controls
