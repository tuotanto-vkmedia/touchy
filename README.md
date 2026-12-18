# Touchy

A touchscreen driver for macOS. Plug in a USB multi-touch monitor (tested target: Philips 222B) and use it like an iPad: tap to click, drag to scroll with momentum, pinch to zoom, and swipe with 3–5 fingers for Mission Control and Spaces.

It runs as a small menu-bar app. Nothing is installed into the system: no kernel extension, no system extension, no admin password.

---

## Install (for anyone you share it with)

1. Open **Touchy-1.0.1.dmg** and drag **Touchy** into **Applications**.
2. In Applications, **right-click Touchy → Open → Open**.
   If macOS still blocks it: **System Settings → Privacy & Security**, scroll down, click **Open Anyway**.
   (This happens because the build isn't notarized by Apple. See *Releasing* below.)
3. A setup window walks you through two permissions:
   - **Input Monitoring**, so Touchy can read the touchscreen
   - **Accessibility**, so it can move the pointer and click
   Turn Touchy on in each list. If it asks, click **Relaunch**.
   On recent macOS, granting Accessibility also covers Input Monitoring. Touchy then **won't appear in the Input Monitoring list at all**. That's normal: the setup window shows a green check for it, and that's what counts.
4. Connect the monitor's **USB cable** (the touch part is a separate USB connection from the video cable).
5. Touchy shows a big number on each screen. Tap the screen you're touching, and it's bound. With a single touchscreen it usually binds by itself.

The hand icon in the menu bar has everything else. **⌥-click** the icon to pause or resume touch instantly.

## Gestures

| Gesture | Does |
|---|---|
| Tap | Click (double/triple tap = double/triple click) |
| Drag one finger | Scroll, with iOS-style momentum |
| Long-press, then drag | Mouse drag (select text, move windows, drag files) |
| Two-finger tap | Right-click |
| Two-finger double-tap | Smart zoom |
| Two-finger drag | Scroll |
| Pinch / rotate | Zoom / rotate |
| 3- or 4-finger swipe up | Mission Control |
| 3- or 4-finger swipe down | App Exposé |
| 3- or 4-finger swipe left / right | Next / previous Space |
| 4-finger pinch in | Launchpad / Apps |
| 4-finger spread | Show Desktop |

Everything is remappable in **Settings → Gestures** (including any keyboard shortcut, opening an app, or running a Shortcut).

**Direct press mode** (Settings → General, or per app in **Settings → Apps**): touch-down is an immediate mouse-down and dragging drags. That's better for drawing apps, DAWs and mixers. Logic Pro and DaVinci Resolve default to it.

## Multiple displays

Touchscreens are bound by the monitor's identity (EDID), so the binding survives reboots, rearranging displays, and swapping ports. Use **Identify displays** in the menu if it ever needs re-binding, and **Calibrate** if your touch lands a few millimetres off. Display rotation is handled automatically.

## Troubleshooting

- **Touch does nothing.** Open the menu. Under each device, a status line says where touches stop:
  - *No touch monitor connected*: macOS doesn't see the panel. Check the touch USB cable (the video cable alone isn't enough).
  - *Found, not used*: the panel describes itself as something other than a touch screen (a generic or pen digitizer, or mouse emulation). If it's your monitor, click **Use … as Touchscreen**.
  - *No data from the panel yet*: the device is open but sends nothing. Touch the screen. If that doesn't change it, unplug and replug the USB cable.
  - *Panel sends reports, but none are touch data*: the format isn't understood. Please open an issue with the output of `touchy-cli list` and `touchy-cli descriptor 0`.
  - *Receiving touches ✓*: if the pointer still doesn't move, run **Identify Displays** to bind the panel to its screen.
- **Another touch driver is installed** (for example UPDD Commander / Touch-Base, eGalax or vendor touch utilities). Only one driver can hold a touch panel at a time, so another driver makes Touchy fail to open the panel or receive nothing from it, even with every permission granted. Uninstall the other driver completely, including its background services, and restart the Mac.
- **Touchy isn't in the Input Monitoring list.** See install step 3. If the setup window still shows Input Monitoring unchecked, click **+** under the list and pick Touchy from Applications.
- **Device listed but "no permission".** Remove Touchy from Input Monitoring, add it again, then relaunch. Every rebuild of an ad-hoc signed copy needs this.
- **Pointer moves but doesn't click or scroll.** That's the Accessibility permission. Same fix.
- **Touch lands on the wrong screen.** Use Identify displays. Then Calibrate.
- **Scroll goes the wrong way.** Settings → Gestures → *Invert scroll*.
- **Pinch zoom.** Pinch zoom works by sending ⌘+ / ⌘− steps by default. Smooth, native trackpad-style pinch is experimental. It needs a one-time capture: `touchy-cli capture-gestures` while you use a trackpad.
- Send a bug report with **menu → Export diagnostics…**. It makes a zip on your Desktop.

## Uninstall

Double-click **Uninstall Touchy.command** on the DMG, or run `Scripts/uninstall.sh`. Either one removes the app, its settings, the login item and the permission entries. You can also use **Settings → General → Uninstall**.

---

## For developers

Requirements: macOS 13+, Xcode 15+ (Swift 6 toolchain). No third-party dependencies.

```bash
swift build                 # debug build of everything
swift test                  # descriptor, decoder, assembler, geometry, gesture property tests
./Scripts/build.sh          # dist/Touchy.app (universal, signed with the best identity found)
ARCHS=arm64 ./Scripts/build.sh   # faster, Apple Silicon only
./Scripts/make-dmg.sh       # dist/Touchy-1.0.1.dmg
```

Release builds are slow (whole-module optimization). Expect 20+ minutes for a universal build.

### Layout

| Path | What |
|---|---|
| `Sources/TouchCore` | Pure logic, fully tested: HID descriptor parser, report decoder, frame assembler, display geometry and calibration, gesture engine |
| `Sources/TouchyHID` | IOKit device matching, feature reports, the real-time HID thread |
| `Sources/Touchy` | The menu-bar app: devices, displays, event synthesis, UI |
| `Sources/Touchy/Synthesis/NativeGestures.swift` | The **only** file that touches private API (native pinch/rotate events, replayed from a captured profile) |
| `Sources/touchy-cli` | Diagnostic CLI |
| `Resources/quirks.json` | Per-device overrides, data only (no brand code paths) |

### CLI (also inside the app at `Touchy.app/Contents/MacOS/touchy-cli`)

```bash
touchy-cli list                    # every HID digitizer and what Touchy thinks of it
touchy-cli descriptor <device#>    # parsed report descriptor + layout
touchy-cli record <device#> out.ttrace   # raw reports to a trace file
touchy-cli replay out.ttrace       # run a trace through the pipeline, print actions
touchy-cli replay --synthetic tap|scroll|swipe3|pinch
touchy-cli bench [trace]           # hot-path latency (budget p99 < 0.5 ms)
touchy-cli capture-gestures        # record native trackpad gestures → gesture profile
```

**First time on new hardware** (e.g. the Philips 222B): run `list`, `descriptor`, then `record` while doing a few taps, drags and pinches. Then `replay` the trace. That trace and the diagnostics zip are what's needed to add a quirk.

### Quirks

`Resources/quirks.json` (bundled) and `~/Library/Application Support/Touchy/quirks.json` (user):

```json
{ "devices": [ { "vendorID": 1234, "productID": 5678, "swapXY": false, "invertX": false, "invertY": false,
                 "ignoreConfidence": false, "forceSingleTouch": false, "noSeize": false, "note": "why" } ] }
```

### Releasing (notarized, no Gatekeeper warning)

You need a paid Apple Developer account with a **Developer ID Application** certificate. Store the notary credentials once in the keychain:

```bash
xcrun notarytool store-credentials touchy-notary --apple-id you@example.com --team-id ABCDE12345
```

Then:

```bash
TEAM_ID=ABCDE12345 NOTARY_PROFILE=touchy-notary ./Scripts/release.sh
```

Never commit these values.

### Performance

The release bench on an M-series Mac (synthetic 10-finger stream, 100k reports) measured:

- decode + assemble: p99 0.21 µs
- full pipeline: p99 0.42 µs

The budget is 500 µs. The hot path doesn't allocate, take locks or log synchronously, and it runs on a time-constraint thread off the main thread.

### Known limits

- End-to-end feel is bounded by the panel's own report rate (often 60–120 Hz on monitors).
- Smooth pinch/rotate (Tier 2) uses private event fields. It's off unless a captured profile matches the running macOS version, and it falls back to ⌘+/⌘− automatically.
- Not yet verified on the physical Philips 222B. The first hardware run should follow the steps above.

## License

MIT. See [LICENSE](LICENSE).
