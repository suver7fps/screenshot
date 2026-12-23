# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

macOS screenshot tool with an annotation editor. It is a menu-bar app (Russian UI). Press ⌘⇧4, select an area, and the editor opens in a centered window. The editor has brush, marker, three arrow kinds, line, rect, ellipse and three text styles. Elements can be selected, moved, resized and recolored. «Копировать» and «Сохранить» close the window. Saves go to `~/Downloads/Screenshots`.

## Commands

```bash
./build.sh                                                        # builds Screenshot.app (swiftc, no Xcode project)
./Screenshot.app/Contents/MacOS/Screenshot --logictest            # interaction tests; prints OK/FAIL lines, ends with ALL PASSED
./Screenshot.app/Contents/MacOS/Screenshot --selftest out.png     # renders sample annotations to a PNG
./Screenshot.app/Contents/MacOS/Screenshot --translatetest out.png # translation: real OCR, canned translations; renders the result
DEMO=1 ./Screenshot.app/Contents/MacOS/Screenshot --ui-snapshot out.png [dark]   # renders the editor window (DEMO=1 adds sample elements + selection)
```

- **Tests:** there is no test framework and no way to run a single test. `--logictest` is one function, `logicTest()` at the end of `main.swift`. It synthesizes `NSEvent`s on a real `CanvasView` and runs sequentially, and later checks depend on the state left by earlier ones. Add new checks inside it with `check(cond, "name")`; filter output with `| grep -v '^OK'`.
- **Preview images:** the `editor-*.png` files in the root are previews made with `--ui-snapshot`. Use it to check UI changes visually, because there is no other way to see the window without a human.
- **Install / reinstall** (the app runs from /Applications and is a login item):
  ```bash
  pkill -x Screenshot; rm -rf /Applications/Screenshot.app && ditto Screenshot.app /Applications/Screenshot.app && open /Applications/Screenshot.app
  ```
- **Screen-recording permission after every rebuild:** the build is ad-hoc signed, so every rebuild changes the cdhash and invalidates the grant. The user must re-grant it in System Settings → Privacy & Security → Screen Recording: remove the old row with «−», press ⌘⇧4 and allow, then use the menu-bar item «Перезапустить». Do not reset TCC yourself.
- **System ⌘⇧4 is disabled:** it was turned off on this machine (`com.apple.symbolichotkeys` key 30) so the app can own the hotkey.

## Architecture

The app is `Sources/main.swift` plus `Sources/Translate.swift` (see below), compiled together in Swift 5 language mode with system frameworks only. The sections of `main.swift` are marked with `// MARK:` and appear in this order:

- **Model**
  - `Tool` is the toolbar button. It maps to `Kind`, the stored element type, plus `TextStyle` for the three text tools.
  - `Sizes` maps the size slider value to stroke width and font size, with an inverse for showing a selected element's size.
  - `ColorModel` contains:
    - the hue/brightness strip math;
    - `compound(_:)`, a 5-color harmony from the color wheel. New elements cycle through it (`CanvasView.nextColor` / `harmonyIndex`).
- **`Annotation`** is a value type: kind, color, width, points, text, fontSize, textStyle.
  - **Coordinates:** all geometry is in *image pixel* coordinates, never view points.
  - **Points per kind:**
    - pen/marker: the polyline;
    - line/arrows and rect/ellipse: two points;
    - text: one origin.
  - **Helpers:** an extension adds `bounds`, `handles`, `hitTest`, `offset` and `moveHandle`.
  - **Resizing from `dragOrigin`:** `scaledText` and `scaledStroke` scale from the element's state when the drag started, keeping the opposite corner fixed.
  - **Handles:** line-like kinds have 2 handles (the endpoints); every other kind has 4 corners.
- **`CanvasView`** is a flipped `NSView` and holds all editor state.
  - **State:** the `annotations` array, `selected`, and the `Drag` state machine (`draw` / `move` / `handle`).
  - **Undo:** the undo/redo stacks are whole-array snapshots. `pushUndo()` must be called before any mutation.
    - **Drags:** snapshot once per gesture via `snapshotOnce()`.
    - **Slider and color changes on a selected element:** coalesced into one undo step through `applyToSelected(coalesce:)` and `coalesceStamp`.
  - **Text editing:** an `NSTextView` overlay that `commitText()` turns into an annotation.
  - **Rendering:** `drawContent()` is shared by on-screen drawing and export. `renderCGImage()` draws into a full-resolution `CGContext` and skips `drawSelection()`, so selection UI never reaches the output. The logic test asserts this.
  - **Test hooks:** `addForTest`, `selectForTest`, `selectedForTest`.
- **`EditorController`** builds the window: 1/√2 of the screen sides, flat `HoverButton` toolbar, slider, `GradientStrip`s and `HarmonyView`. It wires the controls to `CanvasView`, and its copy/save actions close the window.
- **Capture flow**
  1. `AppDelegate` registers the global hotkey with Carbon `RegisterEventHotKey` and owns the status-bar menu.
  2. It checks permission (`CGPreflightScreenCaptureAccess`).
  3. It shows `OverlayWindow`/`SelectionView` for area selection. Only area selection exists; a tiny selection resets rather than capturing the full screen.
  4. `captureScreen` uses in-process ScreenCaptureKit, not the `screencapture` CLI.
  5. The editor opens with the cropped image.
- **Activation policy:** the app is `LSUIElement`/`.accessory` and switches to `.regular` only while an editor is open.
- **Login items:** a login-item launch, detected via `keyAELaunchedAsLogInItem`, does not trigger a capture.
- **Entry point:** the `CommandLine.arguments` dispatch at the bottom of the file selects the test modes before `NSApplication.run()`.

### Translation (`Sources/Translate.swift`, macOS only)

«Перевести» (⌘T) runs Vision OCR → `TextLayout.paragraphs` → `LanguageChoice.plan` → the system Translation framework, all on device. `CanvasView.setTranslations` inserts the results as text annotations below the user's drawings, in one undo step.

- Translated annotations have `cover` (opaque background sampled by `PixelSampler`) and `coverSize` (minimum frame, so the original text stays hidden). `cover != nil` is what marks an annotation as a translation; picking a text-style icon clears it.
- Direction: foreign text goes to the system language. If the capture is already in that language, it goes to English.
- The session must come from SwiftUI's `translationTask` (a 1×1 hosting view in the editor window), because only that kind can show the system's language-download prompt.
- Accurate OCR compiles a Neural Engine model the first time, which can take a minute or more with no output. Don't kill it, or it starts over. `warmUpRecognition` does this when the first editor opens.
- `--translatetest` does not call the Translation framework, since that needs downloaded languages.

`build.sh` writes the Info.plist inline (bundle id `local.screenshot.editor`) and copies `Icon/AppIcon.icns`. The `Icon/*.swift` files are standalone scripts that render icon PNGs; run them with `swift Icon/<file>.swift <out-dir>`. The other PNGs in `Icon/` are design option sheets and are not used by the build.

## Windows version (`windows/`)

A C# WinForms port with the same features. It targets .NET Framework 4.8, which ships with Windows 10/11, so the exe needs no runtime and no admin rights. It cross-compiles on this Mac with the user-level SDK at `~/.dotnet/dotnet` (NuGet `Microsoft.NETFramework.ReferenceAssemblies`). The GUI can't be run here, only compiled.

```bash
windows/build.sh                                  # runs tests, builds, packs windows/Screenshot-Windows.zip (exe + install/uninstall .cmd) and windows/Screenshot-Windows-Portable.zip (exe + portable.ini)
~/.dotnet/dotnet run --project windows/tests      # editor-logic tests only (net8.0, runs on macOS)
swift windows/make_icon.swift windows/AppIcon.ico # regenerate the Windows icon
```

- `Core.cs` is platform-neutral (no WinForms/GDI+): `Annotation` geometry with its own hit-testing math, `ColorModel`, and `Editor`, the port of `CanvasView`'s state machine, undo and coalescing. It also has its own on-canvas text editor: caret, `AllSelected` after a double-click, typing/Enter/arrows. The tests compile this file directly with a fake `ITextMeasurer`, so keep GDI+ out of it.
- `Drawing.cs`: P/Invoke, `Theme` (light/dark + accent read from HKCU), `Render.Draw` (GDI+ port of `Annotation.draw`), `GdiMeasurer`, hand-drawn toolbar `Icons`.
- `EditorWindow.cs`: owner-drawn `Bar` + `Widget`s (flat buttons, slider, gradient strips, harmony swatches), `Canvas`, and `EditorForm` (the copy/save actions close the window).
- `App.cs`: `OverlayForm` (selection over a frozen capture of the whole virtual screen), `HotkeyWindow` (Ctrl+Shift+4, plus PrtScn when Windows' Snipping Tool doesn't hold it), and `TrayApp`. The first run enables autostart (HKCU Run key, `--background`). Single instance: launching the exe again signals the running copy to capture.
- Coordinates: the process is Per-Monitor-V2 DPI aware, so everything is physical pixels. `imgScale` and the UI scale both come from the monitor's DPI/96. Draw bitmaps with explicit pixel rects, never `DrawImageUnscaled`, because bitmap DPI would rescale them.
- Portable mode: when `portable.ini` sits next to the exe (`TrayApp.Portable`), the app writes nothing to the registry. That means no first-run marker and no autostart, and the menu item is hidden.
