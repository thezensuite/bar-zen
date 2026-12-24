<p align="center"><img src="Resources/AppIcon.png" width="108" alt="BarZen icon"></p>
<h1 align="center">BarZen</h1>
<p align="center">A quieter menu bar for macOS.</p>
<p align="center">macOS 15 and 26 · Apple silicon · English · GPL-3.0-only</p>

Move selected menu bar apps into a compact panel and open their own menus from there. BarZen uses an English interface. It targets macOS 15 and 26, with hands-on testing on macOS 15.1 on Apple silicon. macOS 27 hiding is disabled.

## Download and install

[Latest release and downloads](https://github.com/thezensuite/bar-zen/releases/latest)

**Upgrading from v0.6.1 or earlier?** Quit BarZen and install the latest notarized DMG manually once. The new bundle ID uses a separate signed update feed. Check Accessibility and login settings after launch.

<details>
<summary>Last release with the previous bundle ID</summary>


[Download BarZen 0.6.1 for Apple silicon](https://github.com/thezensuite/bar-zen/releases/download/v0.6.1/BarZen-0.6.1-arm64.dmg) · [SHA-256 checksum](https://github.com/thezensuite/bar-zen/releases/download/v0.6.1/BarZen-0.6.1-arm64.dmg.sha256) · [All releases](https://github.com/thezensuite/bar-zen/releases)

</details>

1. Open the DMG, drag BarZen into Applications, then launch it from Applications. Quit any previous version before replacing it.
2. Releases through v0.6.1 are ad hoc signed and have no Apple notarization. If macOS blocks an older release, verify the download and use **System Settings → Privacy & Security → Open Anyway** if you trust the app.

3. Allow BarZen in System Settings → Privacy & Security → Accessibility. This lets it move and click status items. No Screen Recording permission is needed. Replacing an ad hoc build can require removing and adding the app again in Accessibility.
4. Right-click BarZen and choose **Settings…**, or click the sliders in its popover. The separate settings window always opens on **Layout**. Drag icons between **Menu Bar** and **Hidden**, or right-click an icon to move it. Drop onto a neighbor to reorder. The BarZen button stays in the menu bar and can be used as an ordering reference. Click the status icon to open the hidden grid.
5. Click a tile to open its app’s menu. Right-click for secondary actions, individual items and **Restore to Menu Bar** to put the app back. Drag tiles within the panel to reorder them.

**Find an icon** — Open the panel and start typing a name. Use ↑ or ↓ to select a running match and Return to open its menu. Delete the search text to see and rearrange all icons again. Escape closes the panel and clears the search. Searches stay in the current panel and are never saved.

Adjust icon size in **Layout**. Open **System** for login, Accessibility and updates. Press Esc to dismiss the panel. Relaunch BarZen from Finder to reopen it if its icon is out of reach.

## Updates

After the one-time manual upgrade, [Sparkle](https://sparkle-project.org/) checks GitHub Releases daily and downloads verified updates for installation when you quit. You may also be prompted to restart. Use **Auto Update** to disable scheduled checks and downloads, or **Check Now** to check manually. An update can still require renewing Accessibility access.

## Build from source

With Xcode 15.4 or newer installed, run the following commands. The app and disk image in `dist/` target the build machine’s architecture. Set `SIGN_IDENTITY` to use your own signing identity.

```sh
git clone https://github.com/thezensuite/bar-zen.git
cd bar-zen
swift test
./build.sh
```

### Test a running build

See the [end-to-end test guide](Tests/E2E.md) for Smoke, Full and individual cases. Use `./Tests/Live/status-item.sh --fixture` for a temporary icon with its own menu.

On a Mac with BarZen running and at least one icon hidden, run `./Tests/Live/status-item.sh` from the repository root. Leave the menu bar alone for about 20 seconds. A temporary app adds and removes a checkmark icon three times. The test verifies that the new icon appears, previously hidden icons stay hidden, and visible icons stay visible. It makes no preference changes. A failed run on an older version may require **Resume Hiding**.

Forks must replace the feed URL, download base, bundle ID and public key before distributing builds.

### Shared interface

Left-click opens the hidden icon grid. Right-click or Control-click opens the menu. Press ⌘, from the panel or choose **Settings…**. Each settings session starts on **Layout** and ends with **System**. Press Escape to dismiss the panel without selecting anything.

The app pins [ZenKit](https://github.com/thezensuite/zen-kit) in Swift Package Manager. Follow the [design conventions](https://github.com/thezensuite/zen-kit/blob/4eb95e10f4e1dd7498ae991f3deb5f611bd3ff14/DESIGN.md) for shared controls and icon exports. Product behavior stays in this repository. See [ZenApp.json](ZenApp.json) and [the light and dark settings snapshots](Tests/References).

Run `swift test` for the logic and offscreen UI tests. CI runs on macOS 15, 26 and 27. Each host renders synthetic views and compares its reviewed [reference set](https://github.com/thezensuite/zen-kit/blob/4eb95e10f4e1dd7498ae991f3deb5f611bd3ff14/DESIGN.md#compatibility) when present. Run `python3 -B Tests/verify_app.py` after resolving dependencies to check metadata, the icon master and tracked text. [Device E2E](Tests/E2E.md) is separate.

### Bundle migration

This source uses `com.thezensuite.BarZen`. Quit the previous app before testing a replacement. The first launch imports missing preferences once and leaves the original domain intact. Check Accessibility and launch at login again in System Settings. macOS may require fresh approval.

Existing installations use the original signed feed and bundle ID. Quit the older app and install the first notarized release with the new ID manually. The CI release keeps the original appcast.xml and signs a separate appcast-v2.xml for subsequent updates. Keep the existing product key and account in ZenApp.json.

### Release automation

Releases are explicit. Follow the [release workflow](ci/README.md) to rehearse a signed and notarized build, then publish the same verified files. Merging into `main` does not publish an update.

For a local rehearsal, run `./release.py patch` on a clean feature branch with the existing Sparkle key. To submit a local candidate to Apple without publishing, set `SIGN_IDENTITY` to the full Developer ID Application identity and `NOTARY_PROFILE` to the name of a local notarytool Keychain profile, then run `./release.py patch --notarize`. The script verifies the stapled DMG before generating the checksum and Sparkle signatures. Keep local artifacts in `dist/releases/`. The legacy local publication command requires direct branch updates and is incompatible with protected main.

## Recovery

Choose **Pause Hiding** or press **Control + Option + Command + H** to expand the bar. That choice survives restarts and updates until you choose **Resume Hiding**. Earlier versions saved automatic and manual pauses together. The first upgrade from those versions retries the saved layout. If you had paused intentionally, choose **Pause Hiding** once more.

If Accessibility access is lost or the recovery shortcut is unavailable, BarZen waits for both to be available again. Restore access or free the shortcut. BarZen checks every two seconds and retries when input is idle unless you paused manually. You can edit your layout while paused with access enabled. The changes take effect when you resume. Use one menu bar manager at a time.

When BarZen verifies a layout, it saves one local copy of the hidden selections and icon order. If a change fails or you pause with unsaved placement changes, choose **Restore Last Working Layout…** and confirm. This keeps your pause state and other settings. Apps already offline at launch keep their saved slots. If an active app disappears or a move fails, BarZen keeps the previous copy.

The divider belongs to BarZen and disappears if the process exits. After a restart or an unexpected exit, BarZen checks the menu bar twice for a stable arrangement before restoring your layout. Two consecutive interruptions during startup placement on the same build put BarZen in safe mode. Choose **Resume Hiding** to try again. Updating BarZen or the Suite host resets this interruption count. Screen space, missing apps and changed window IDs can prevent exact restoration. Hold Command and drag items in the menu bar to adjust positions manually.

## Scope and limitations

- BarZen manages third-party app icons grouped by bundle identifier. The layout editor automatically discovers Control Center menu extras with distinct Accessibility identifiers and matching status windows. Choices are saved per module. Enable a missing module in macOS menu bar settings first. The clock, Control Center button, protected indicators and items without a usable identifier are excluded. Some modules only appear while active. Panel icons are static symbols or app icons and do not show live status.
- A status item acts as a spacer. BarZen requests Command-drags with Quartz events, checks placement and folds only after verifying the boundary. Event routing depends on undocumented macOS window behavior and can change with OS updates.
- Opening a tile temporarily brings just that item next to BarZen while the divider stays folded. BarZen tries the Accessibility press action first for primary menus. BarZen tracks windows belonging to the app to estimate when its menu closes. Apps with unusual popovers may behave differently. Use the recovery shortcut if needed.
- Menu bar space, multiple displays, full-screen apps and automatic menu bar hiding can affect item placement. After wake or display changes, BarZen waits for the bar to settle and reapplies your choices unless paused. The first manual visible reorder or drag back to the bar saves the relative order of managed icons. The editor omits unmanaged items, so spacing and absolute positions may vary.
- On launch or resume, BarZen can move its divider past a contiguous group of identified apps that should stay visible. If that fails, it tries individual icons, starting with the nearest one. When the bar is already folded, a new app can return to view without exposing the hidden group.
- During an in-app update, BarZen keeps a verified group together and checks the divider again on launch. A normal quit still attempts to return icons to their neighbors.
- BarZen schedules your saved layout when the app or Suite plugin starts. Adding an icon to Hidden keeps the existing group folded. During active input, BarZen waits quietly and resumes placement automatically. During the first five seconds of an input delay BarZen checks for a break every 100 ms, then returns to its regular two-second checks. These intervals are for starting a pass, not completing the entire layout.
- Automatic moves require a 0.2-second break in pointer movement and typing, and a 0.8-second break after clicks, drags, scrolling or modifier changes. Held buttons and modifiers block moves. Menu clicks go directly to the owner. To hide or reorder an icon, BarZen sends a neutral marker to a temporary event tap. The tap passes the Command-drag downstream without hiding or repositioning the pointer. It listens only for null events. If the tap cannot start, BarZen skips the drag and keeps the saved selection.
- If a hidden icon stays visible, BarZen retries it once after two matching idle checks. If it still refuses to move, use **Retry** next to the affected app in the panel or Layout. If a menu cannot fit beside BarZen, make room and select **Try Again**. An unavailable app keeps its slot until it returns or you choose **Remove from Layout**. An unknown item on the hidden side triggers a fresh divider and rescan. If the boundary still cannot be verified, hiding pauses to keep other icons accessible. BarZen can retry up to twice after two matching, safe scans. A manual pause stays in effect until you resume.
- Choices, order and recovery metadata stay in local preferences. BarZen has no accounts or analytics. Update checks and downloads contact GitHub Releases.

## License

Starting with v0.6.1, BarZen is licensed under the [GNU General Public License, version 3 only](LICENSE) (`GPL-3.0-only`). Earlier releases through v0.6.0 retain their MIT terms. The [notices](NOTICE) preserve the original copyright and permission notice.

For the corresponding source, open the [release for your version](https://github.com/thezensuite/bar-zen/releases) and download **Source code (zip)** or **Source code (tar.gz)**. The app includes the license and notices for BarZen, ZenKit and Sparkle in `Contents/Resources`.

---

Part of [Zen Suite](https://github.com/thezensuite).

## Standalone app and library

The BarZen executable and an embedding host use the same BarModule library product.
Import BarModule and ZenModule, then register BarModule() with ZenModuleHost.
Registration is inert. Start shared services once in the host, enable the module explicitly,
and await disable or shutdown before discarding it. Embedded settings use an isolated domain.
In Zen Suite, open BarZen from the main panel or enable **BarZen** under **Menu Bar → Extra icons for enabled apps**. The shortcut defaults to off on compatible hosts. With the BarZen shortcut off, hidden menus open beside the Zen Suite icon. If you turn both icons off, BarZen uses the edge of the hidden group without reserving a blank slot. Control-Option-Command-H still pauses hiding. Older hosts and the standalone app keep the BarZen button.
The standalone launcher retains the existing app identity, updater and settings.
Use the full ZenKit revision in Package.swift across all feature dependencies until the module API is tagged.

## Mac architectures

New builds produce one universal DMG for Apple silicon and Intel Macs.
Earlier downloads with `-arm64.dmg` require Apple silicon. The minimum macOS
version and existing update feed are unchanged.

### Optional product events

This build does not enable product events. If explicitly configured, BarZen reports a verified action directly through ZenKit with a standalone or plug-in label. Standalone launch is a separate event. The shared random ID comes from the signed host's local Keychain group. The legacy Suite notification path is mutually exclusive with direct delivery. See [ZenKit configuration](https://github.com/thezensuite/zen-kit/blob/4eb95e10f4e1dd7498ae991f3deb5f611bd3ff14/PRODUCT_EVENTS.md).
