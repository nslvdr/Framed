# Framed

A polished screenshot app for macOS 15+. It lives in the menu bar and every capture opens straight into an annotation editor.

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/nslvdr/Framed/main/scripts/install.sh | bash
```

This installs the latest release into `/Applications` (or `~/Applications`) and launches it. Run it again to update. Framed isn't notarized, so a browser-downloaded copy would be blocked by Gatekeeper; the script sidesteps that.

## Release

```sh
scripts/make-signing-cert.sh   # once per machine: creates the self-signed "Framed Release" identity
scripts/release.sh 0.2.0       # universal build → tag v0.2.0 → GitHub release with Framed.zip
```

Releases are signed with that self-signed identity: it carries no personal details and keeps users' Screen Recording permission across updates. Always use the same certificate (restore it from the `.p12` backup on a new machine); a new one makes every user re-grant the permission once.

## Build & run

```sh
scripts/bundle.sh --run   # builds build/Framed.app and launches it
scripts/test.sh           # runs the test suite
FRAMED_SNAPSHOTS=build/snapshots scripts/test.sh --filter SnapshotTests   # renders the UI to PNGs
```

On first capture, grant **Screen & System Audio Recording** permission in System Settings. The bundle script signs with your Apple Development identity when available so the permission survives rebuilds.

## Shortcuts

| Global | |
|---|---|
| ⇧⌘4 | Capture area |
| ⇧⌘3 | Capture the screen under the cursor |
| ⌃⇧⌘4 / ⌃⇧⌘3 | The same, straight to the clipboard (click the preview that appears to annotate after all) |

| While selecting | |
|---|---|
| Space | Before dragging: pick a whole window. While dragging: move the selection |
| ⇧ / ⌥ | Square / grow from the center |
| T | Copy the text in the area instead of its picture (recognized on your Mac) |
| Return | Capture the same area as last time |
| ⌃ | Hold while releasing to copy instead of opening the editor |
| Esc / right-click | Cancel |

These replace the macOS screenshot shortcuts.

On first launch a setup window walks through Screen Recording access and turning off the macOS screenshot shortcuts (both required; they can be re-enabled in System Settings → Keyboard → Keyboard Shortcuts… → Screenshots), plus optional Launch at Login. Each step ticks itself off once done, and the window stays until both required steps are. It comes back on launch if either is undone later.

The menu bar panel has a Capture button (click or Return to repeat your last method — Area, Window, Screen or Text; the chevron offers them all, including copying text), your three most recent captures, copied or saved (click to reopen in the editor, drag into any app, right-click for more), and Launch at Login. The icon flashes a checkmark after a copy or save.

| Editor | |
|---|---|
| ⌘C / ⌃C / Return | Copy to clipboard and close |
| ⌘S | Save PNG to `~/Pictures/Framed` and close |
| ⇧⌘C | Copy the text in the capture |
| ⌘P | Pin the capture above other windows (scroll to resize, double-click to take down) |
| F | Frame: a wall, some room around the picture, and a picture frame if you like |
| A R T P H B N C | Arrow or line, rectangle, ellipse or spotlight (dims everything around it), text or label (click existing text to edit), pen, highlighter, pixelate or cover, numbered step, crop. Again for the tool's other shape |
| 1 – 8 | Color |
| V | Select: drag to move, handles to resize, double-click text to edit |
| ⇧ | While drawing, resizing or cropping: straight lines and squares |
| Double-click / Return | Apply the crop |
| ⇧Return | New line in a text |
| Arrows / ⇧arrows | Nudge the selection by 1 / 10 points |
| Tab / ⇧Tab | Select the next / previous annotation |
| ⌥ drag | Drag a copy |
| Right-click | Duplicate, bring to front, send to back or delete an annotation |
| ⌘D / Delete | Duplicate / remove the selection |
| ⌘+ ⌘− ⌘0, pinch, ⌘scroll | Zoom; scroll or hold Space and drag to move around |
| ⌘Z / ⇧⌘Z | Undo / redo |
| ? | Show all of these in the editor |
| Esc | Step back: cancel drag → close popover → deselect → leave crop → close (asks first if you annotated) |

Drag the title ("Screenshot 1600 × 1000") to drop the finished picture into another app. Framed also opens existing images: use Open With in the Finder.

What you just drew stays selected, so you can adjust it without switching tools.

Exported files are flat, but the last ten edited captures reopen from the menu bar panel with their annotations still editable. For that, the original pictures (including anything you pixelated or covered) stay in `~/Library/Caches/app.framed.Framed` on your Mac.

## Roadmap

- Phase 2: screen recording / GIF
- Phase 3: scrolling capture
