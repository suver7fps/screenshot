# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

macOS screenshot tool with an annotation editor. It is a menu-bar app (Russian UI). Press ⌘⇧4, select an area, and the editor opens in a centered window. The editor has brush, marker, three arrow kinds, line, rect, ellipse, blur and three text styles. Elements can be selected, moved, resized and recolored. «Копировать» and «Сохранить» close the window. Saves go to `~/Downloads/Screenshots`.

## Commands

```bash
./build.sh                                                        # builds Screenshot.app (swiftc, no Xcode project)
./Screenshot.app/Contents/MacOS/Screenshot --logictest            # interaction tests; prints OK/FAIL lines, ends with ALL PASSED
./Screenshot.app/Contents/MacOS/Screenshot --selftest out.png     # renders sample annotations to a PNG
./Screenshot.app/Contents/MacOS/Screenshot --translatetest out.png # translation: real OCR, canned translations; renders the result
DEMO=1 ./Screenshot.app/Contents/MacOS/Screenshot --ui-snapshot out.png [dark]   # renders the editor window (DEMO=1 adds sample elements + selection, DEMO=crop also opens the crop frame, DEMO=blur adds text lines and a blur over them)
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
    - line/arrows and rect/ellipse/blur: two points;
    - text: one origin.
  - **Helpers:** an extension adds `bounds`, `handles`, `hitTest`, `offset` and `moveHandle`.
  - **Resizing from `dragOrigin`:** `scaledText` and `scaledStroke` scale from the element's state when the drag started, keeping the opposite corner fixed.
  - **Handles:** line-like kinds have 2 handles (the endpoints); every other kind has 4 corners.
- **`CanvasView`** is a flipped `NSView` and holds all editor state.
  - **State:** the `annotations` array, `selected`, and the `Drag` state machine (`draw` / `move` / `handle`).
  - **Undo:** the undo/redo stacks hold whole `State` snapshots: the annotations array plus the `CGImage`, because cropping replaces the image. `pushUndo()` must be called before any mutation.
    - **Drags:** snapshot once per gesture via `snapshotOnce()`.
    - **Slider and color changes on a selected element:** coalesced into one undo step through `applyToSelected(coalesce:)` and `coalesceStamp`.
  - **Crop (Mac only, the user decided not to port it to Windows):** «Обрезать» (⌘K) sets `cropRect`; while it is non-nil, mouse and keys go to the crop code instead of the elements. `applyCrop()` cuts `cgImage`, shifts the annotations by the crop origin and drops those entirely outside. Picking a tool, translating, copying and saving apply an open frame; Esc and ⌘Z only close it. `onImageChange` updates the window title and cancels a running translation.
  - **Blur (Mac only):** `Annotation.draw()` does nothing for `.blur`; `CanvasView.drawBlur` renders the image plus every element below it, blurs that and caches the patch (`blurCache`, keyed by z-index and compared with everything it depends on). `width` is the blur radius, `color` is unused. With the blur tool the whole area is grabbable; with other tools only its edge, so that you can draw on top.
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
- **Spaces and full-screen apps:** the overlay and the editor must appear on the Space where the hotkey was pressed, even over another app's full-screen window and with older editors open on other Spaces. The order matters:
  1. `leaveDock()` switches to `.accessory` before the overlay is shown, because a `.regular` app can't show windows over a foreign full-screen Space.
  2. `OverlayWindow` is a non-activating panel. Activating the app earlier than the editor window makes macOS jump to the Space that holds an old editor.
  3. `EditorController.show()` orders the window front, then sets `.regular`, then activates. Cancelling goes through `returnToDock()`.
  4. `allowBackgroundCursor` (private `SetsCursorInBackground`, looked up with `dlsym`) is what keeps the crosshair cursor while the app is inactive.
- **Activation policy:** the app is `LSUIElement`/`.accessory` and switches to `.regular` only while an editor is open (back to `.accessory` during a selection, see above).
- **Login items:** a login-item launch, detected via `keyAELaunchedAsLogInItem`, does not trigger a capture.
- **Entry point:** the `CommandLine.arguments` dispatch at the bottom of the file selects the test modes before `NSApplication.run()`.

### Translation (`Sources/Translate.swift`; the Windows port has its own, see below)

«Перевести» (⌘T) runs Vision OCR → `TextLayout.paragraphs` → `LanguageChoice.plan` → the system Translation framework, all on device. `CanvasView.setRecognized` inserts the results as text annotations below the user's drawings, in one undo step.

- Translated annotations have `cover` (opaque background sampled by `PixelSampler`) and `coverSize` (minimum frame, so the original text stays hidden). `cover != nil` is what marks an annotation as a translation or recognized text, and `coverSource` says which; picking a text-style icon clears `cover`.
- Direction: only English is translated, to the system language (to Russian if the system is English). Other languages are recognized but left alone; the Windows port still auto-detects any language.
- «Текст» (⌘⇧T, Mac only) works the same way without translating: `recognizeText(languages: russianText)` → `TextLayout.russian` (paragraphs with at least one Russian word) → `ImageTranslator.build` without texts → `setRecognized`. The original line breaks are kept and the font size comes from the width of the lines (`TextLayout.original`). Pressing a button again replaces its own elements, and elements of the other button only where they overlap. `EditorController.textJob` discards results of an image that was cropped or closed meanwhile.
- No alerts from either button (the user asked for this): nothing found means nothing happens; a real error shows as «Не удалось» on the button for 4 s, with the reason in its tooltip (`showFailure`).
- OCR runs on the original image, so lines touching a blur are dropped (`TextLayout.visible`, `CanvasView.blurAreas`); otherwise the hidden text would reappear as an element.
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
- `Translate.cs`: platform-neutral like `Core.cs` and compiled by the tests. Holds paragraph grouping, `OcrChoice` (merges the results of the per-language Windows recognizers line by line), color sampling, placement, and `GoogleTranslate` (unofficial keyless endpoint, `sl=auto`). `Annotation.Cover`/`CoverSize` mean the same as on the Mac. `dotnet run --project windows/tests -- --live` adds one real request to Google.
- `Ocr.cs`: `Windows.Media.Ocr` through the `Microsoft.Windows.SDK.Contracts` package (compile-time only, so the exe stays a single file; an `AssemblyResolve` hook falls back to the in-box `System.Runtime.WindowsRuntime`). Never executed on real Windows from here. The user's drawings are rendered into the bitmap before OCR so that scribbled-over text is not sent to Google.
- «Google» button: copies the shot and opens translate.google.com's image page; the user pastes there.
- `App.cs`: `OverlayForm` (selection over a frozen capture of the whole virtual screen), `HotkeyWindow` (Ctrl+Shift+4, plus PrtScn when Windows' Snipping Tool doesn't hold it), and `TrayApp`. The first run enables autostart (HKCU Run key, `--background`). Single instance: launching the exe again signals the running copy to capture.
- Coordinates: the process is Per-Monitor-V2 DPI aware, so everything is physical pixels. `imgScale` and the UI scale both come from the monitor's DPI/96. Draw bitmaps with explicit pixel rects, never `DrawImageUnscaled`, because bitmap DPI would rescale them.
- Portable mode: when `portable.ini` sits next to the exe (`TrayApp.Portable`), the app writes nothing to the registry. That means no first-run marker and no autostart, and the menu item is hidden.
