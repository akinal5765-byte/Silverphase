//  SpektrafilmApp.swift — @main. One window, one session, one service.
//
//  `--snapshot WxH out.png [--open path] [--wait s] [--folded left|right|both]`
//  renders the window at
//  that size and writes a PNG: the harness `Tools/snapshot.sh` uses it to
//  compare the built interface against the drawing at three window sizes.

import AppKit
import SwiftUI

@main
struct SpektrafilmApp: App {
    /// One session for the app's lifetime; the delegate reaches it here.
    @MainActor static let session = Session()
    private var session: Session { Self.session }
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    private let snapshot = SnapshotRequest.parse(CommandLine.arguments)
    @AppStorage("ui2.lastAutomaticUpdateCheck") private var lastAutomaticUpdateCheck = 0.0
    @AppStorage("ui2.lastNotifiedUpdate") private var lastNotifiedUpdate = ""
    @State private var launchUpdate: DesktopGitHubRelease?
    @State private var showLaunchUpdate = false

    var body: some Scene {
        Window("Silverphase", id: "editor") {
            EditorWindow(session: session)
                .id(Theme.appearanceKey)
                .environment(\.snapshotMode, snapshot != nil)
                .frame(minWidth: Theme.Metric.minWindow.width, minHeight: Theme.Metric.minWindow.height)
#if !SILVERPHASE_FILM_DAMAGE_LAB
                .task { await checkForLaunchUpdate() }
#endif
                .alert(L(.setUpdates), isPresented: $showLaunchUpdate, presenting: launchUpdate) { release in
                    Button(L(.setUpdateDownload)) { NSWorkspace.shared.open(release.downloadURL) }
                    Button(L(.setUpdateLater), role: .cancel) {}
                } message: { release in
                    Text(String(format: L(.setUpdateAvailable), release.version))
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        .defaultSize(width: 1920, height: 1080)
        .commands { EditorCommands(session: session) }

        // Not decoration: two of the three licences the bundle carries
        // require something visible, and CC BY-SA 4.0 names an About screen
        // by example as a place the attribution has to survive. See
        // `AboutWindow`.
        Window("About Silverphase", id: "about") {
            AboutWindow()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        // **Not a `Settings` scene.** It is the obvious way to get the app
        // menu's "Settings…" item for free, and in this app it stops SwiftUI
        // from ever creating the *editor* window. Bisected: with a `Settings`
        // scene the app has one window at the boot handover (the boot window)
        // and the `Window("Silverphase", id: "editor")` scene's window is never
        // made; without it there are two, the second being SwiftUI's
        // `TUINSWindow`. The app launched to a boot screen that never went
        // away.
        //
        // So the page is an ordinary `Window` and the menu item is declared
        // by hand in `EditorCommands` via `CommandGroup(replacing: .appSettings)`,
        // which puts it in the same place with the same ⌘, shortcut.
        // `RFC-016 §6` is what the page itself is for.
        Window("Settings", id: "settings") {
            SettingsWindow(session: session)
                .id(Theme.appearanceKey)
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)

        // The export page, as a window rather than the sheet it used to be
        // (RFC-018 §6). Sizing is left free — the page is three cards and a
        // picture, and it has a minimum of its own — and the editor opens it
        // through `ExportWindowID.scene` when something asks for an export.
        Window("Export", id: ExportWindowID.scene) {
            ExportWindow(session: session)
                .id(Theme.appearanceKey)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unifiedCompact)
        // The drawing's own window size, so what opens is what was drawn.
        .defaultSize(width: Theme.Metric.Export.width, height: Theme.Metric.Export.height)
        .defaultPosition(.center)
    }
    private func checkForLaunchUpdate() async {
        let now = Date().timeIntervalSince1970
        guard snapshot == nil, now - lastAutomaticUpdateCheck >= 86_400 else { return }
        lastAutomaticUpdateCheck = now
        guard let release = try? await DesktopGitHubRelease.fetchLatest(),
              !Task.isCancelled,
              release.version.compare(Diagnostics.bundleInfo.version, options: .numeric) == .orderedDescending,
              release.version != lastNotifiedUpdate else { return }
        lastNotifiedUpdate = release.version
        launchUpdate = release
        showLaunchUpdate = true
    }
}

struct EditorCommands: Commands {
    let session: Session
    /// `openWindow` reaches the "about" scene declared above. A `Commands`
    /// struct can read the environment; a plain `Button` action cannot open a
    /// scene any other way.
    @Environment(\.openWindow) private var openWindow

    private func openAbout() { openWindow(id: "about") }

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(L(.menuAbout)) { openAbout() }
        }
        // Hand-declared because the page is a `Window` and not a `Settings`
        // scene — see the comment on that scene. Same slot, same shortcut.
        CommandGroup(replacing: .appSettings) {
            Button(L(.menuSettings)) { openWindow(id: "settings") }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandGroup(replacing: .newItem) {
            Button(L(.menuOpen)) { session.openPanel() }.keyboardShortcut("o").disabled(session.isLightroomEditing)
            Button(L(.menuExport)) { session.showExport = true }.keyboardShortcut("e").disabled(session.selection == nil || session.isLightroomEditing)
        }
        CommandGroup(replacing: .undoRedo) {
            Button(L(.menuUndo)) { session.undo() }.keyboardShortcut("z").disabled(!session.canUndo)
        }
        CommandGroup(replacing: .pasteboard) {
            Button(L(.menuCopySettings)) { session.requestCopySettings() }
                // Selective settings copy uses ⇧⌘C / ⇧⌘V. Keep
                // plain ⌘C / ⌘V available for the system pasteboard.
                .keyboardShortcut("c", modifiers: [.command, .shift]).disabled(!session.canRequestCopySettings)
            Button(L(.menuPasteSettings)) { session.pasteSettings() }
                .keyboardShortcut("v", modifiers: [.command, .shift]).disabled(!session.canPasteSettings)
            Button(EditPresetCopy.menu) { session.requestEditPresets() }
                .disabled(!session.canOpenEditPresets)
        }
        CommandMenu(L(.menuView)) {
            // Greyed out in the crop tool, where the view is fitted to the
            // whole turned photograph and the user cannot move it
            // (`Session.zoomLocked`). Disabled rather than silently ignored:
            // a shortcut that does nothing and says nothing reads as a bug.
            // These follow Capture One's Viewer shortcuts: ⌘+ / ⌘− step the
            // magnification, while comma and period are fit and 100%.
            Button(L(.menuZoomIn)) { session.zoomStep(1) }
                .keyboardShortcut("+", modifiers: .command).disabled(session.zoomLocked)
            Button(L(.menuZoomOut)) { session.zoomStep(-1) }
                .keyboardShortcut("-", modifiers: .command).disabled(session.zoomLocked)
            Button(L(.menuZoomFit)) { session.zoomToFit() }
                .keyboardShortcut(",", modifiers: []).disabled(session.zoomLocked)
            Button(L(.menuZoomHundred)) { session.zoomTo(fraction: 1) }
                .keyboardShortcut(".", modifiers: []).disabled(session.zoomLocked)
            Divider()
            Button(L(.menuDevelopRail)) {
                withAnimation(.easeOut(duration: 0.18)) {
                    session.leftCollapsed.toggle()
                }
            }.keyboardShortcut("b", modifiers: .command)
            Button(L(.menuFilmstrip)) { withAnimation { session.filmstripCollapsed.toggle() } }.keyboardShortcut("f", modifiers: [.command, .shift])
            Divider()
            // Capture One uses Y for its single Before/After toggle. The
            // split-view mode is a separate affordance in Capture One, but
            // SpektraLab exposes one comparison state, so Y owns that toggle.
            Button(L(session.comparing ? .menuHideBeforeAfter : .menuBeforeAfter)) { session.comparing.toggle() }
                .keyboardShortcut("y", modifiers: [])
                .disabled(!session.canCompare)
            Divider()
            Button(L(.menuRestartService)) { session.restartService() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(session.selection == nil)
        }
        CommandMenu(L(.menuFrame)) {
            // Capture One uses the unmodified arrow keys for adjacent images.
            // The canvas responder already routes the same keys to
            // `stepFrame`, so this remains usable when the viewer has focus.
            Button(L(.menuPrevious)) { session.selectRelative(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [])
            Button(L(.menuNext)) { session.selectRelative(1) }
                .keyboardShortcut(.rightArrow, modifiers: [])
            Divider()
            // These three were the left rail header's "•••" until the
            // 2026-09-17 drawing took the menu off that row. They are frame
            // commands rather than panel commands — each one is about the
            // open frame's settings — so this is where they belong anyway.
            Button(L(.menuResetAll)) { session.resetParams() }
            // Moved off the canvas (UI-SPEC §1.3): a one-shot action is not
            // an instrument, and the histogram's corner is for instruments.
            // Shown only when the open frame actually carries an old grade.
            if session.usesLegacyGrade {
                Button(L(.menuConvertLegacy)) {
                    session.convertLegacyGradeToPhysicalOnly()
                }
            }
            Button(L(.menuRevealSettings)) {
                guard let u = session.selection else { return }
                // The settings live in the app's store, not beside the image,
                // so this can be asked for a frame that has never been saved.
                // Show the folder in that case rather than selecting nothing.
                let sidecar = Sidecar.url(for: u)
                if FileManager.default.fileExists(atPath: sidecar.path) {
                    NSWorkspace.shared.activateFileViewerSelecting([sidecar])
                } else {
                    NSWorkspace.shared.open(Sidecar.storeDirectory)
                }
            }
            .disabled(session.selection == nil)
        }
        // Withdrawn with the rest of the mask system (`FeatureFlags.masks`):
        // a menu is a promise, and this one cannot be kept while the feature
        // is not on offer.
        if FeatureFlags.masks {
            CommandMenu("Mask") {
                Button("Add Linear Gradient") { session.addMask(.linearGradient) }
                    .keyboardShortcut("m", modifiers: [.shift])
                Button("Add Radial Gradient") { session.addMask(.radialGradient) }
                    .keyboardShortcut("m", modifiers: [.shift, .option])
                Button("Add Luminance Range") { session.addMask(.luminanceRange) }
                Button("Add Colour Range") { session.addMask(.colorRange) }
                Divider()
                Button("Show Mask Overlay") { session.maskOverlayVisible.toggle() }
                    .keyboardShortcut("o", modifiers: [.shift])
                Button("Invert Mask") {
                    if var m = session.selectedMask { m.inverted.toggle(); session.selectedMask = m }
                }.disabled(session.selectedMask == nil)
                Divider()
                Button("Delete Mask") { if let id = session.selectedMaskID { session.deleteMask(id) } }
                    .disabled(session.selectedMaskID == nil)
            }
        }
        CommandMenu(L(.menuCropSection)) {
            Button(L(.menuRotateLeft)) { session.geometry = session.geometry.turned(by: -1) }
                .keyboardShortcut("[", modifiers: [.command, .option])
            Button(L(.menuRotateRight)) { session.geometry = session.geometry.turned(by: 1) }
                .keyboardShortcut("]", modifiers: [.command, .option])
            Button(L(.menuFlipHorizontal)) { var g = session.geometry; g.flipH.toggle(); session.geometry = g }
            Button(L(.menuFlipVertical)) { var g = session.geometry; g.flipV.toggle(); session.geometry = g }
            Divider()
            Button(L(.menuResetCrop)) { session.geometry = .default }
        }
        CommandMenu(L(.menuTool)) {
            // **No Hand.** It did exactly what Select does — the canvas sent
            // both to the same branch, where a drag pans — so the menu carried
            // two items for one behaviour and the only difference was the
            // cursor. See `CanvasTool`.
            Button(L(.menuToolSelect)) { session.tool = .select }.keyboardShortcut("v", modifiers: [])
            Button(L(.menuToolCrop)) { session.tool = .crop }.keyboardShortcut("c", modifiers: [])
        }
    }
}

struct SnapshotRequest {
    var size: CGSize
    var output: URL
    var open: URL?
    var wait: Double = 1.5
    /// Optional zoom fraction (1 = 100 %). Drives the detail-tier path so the
    /// resolution escalation can be captured without a person at the keyboard.
    var zoom: CGFloat?
    /// `--geometry x,y,w,h,angle[,turns]` — a crop to apply before capturing,
    /// so the geometry path has a regression capture like everything else.
    /// Unlike the canvas itself, this one *is* visible offscreen: the
    /// geometry is applied while sampling, and `renderOffscreen` samples.
    var geometry: Geometry?
    /// `--mask kind,exposure[,overlay]` — add one mask before capturing, so
    /// the mask path has a regression capture. Like the geometry, this one is
    /// visible offscreen: it happens in the `layer2` kernel and
    /// `renderOffscreen` runs it.
    var mask: (kind: MaskComponentKind, exposure: Double, overlay: Bool)?
    /// `--compare [position]` — put the before/after split up before
    /// capturing. Like the geometry and the mask, this one *is* visible
    /// offscreen: the split happens in `canvasFragment` and `renderOffscreen`
    /// draws through it. Only the shader half is captured — the line, the
    /// handle and the labels are SwiftUI over the canvas, and `SnapshotCanvas`
    /// stands in for the Metal view — which is exactly the half that a test
    /// cannot otherwise see.
    var compare: Double?
    /// `--original` — hold "show original" (Space, or the Original pill)
    /// before capturing. Visible offscreen because `renderOffscreen` swaps in
    /// the original exactly as `draw` does; it did not, until the display
    /// decode made the original worth looking at.
    var original = false
    /// `--print S` — click Print on the negative ceremony and capture the
    /// develop S seconds in, so the one animation the product opens with can be
    /// looked at. It needs a flag for the reason the others do: the harness
    /// asks for the print itself (`session.requestPrint()` below), so the
    /// ceremony never arms and there is nothing to develop.
    ///
    /// `S` is *when*, not *how far*: the progress comes from
    /// `Renderer.applyDevelop`, the same curve the live animation runs through.
    /// A capture has no live draw to advance that clock — the stand-in canvas
    /// means `draw(in:)` never runs — so the harness advances it here rather
    /// than keeping a second copy of the curve.
    var printAfter: Double?
    /// `--settings` — capture the Settings page instead of the editor. The
    /// page is a `Window` and not a `Settings` scene (see the comment on that
    /// scene), so nothing else can photograph it: without this flag the page
    /// that holds every diagnostic readout in the app has no capture at all,
    /// which is how it spent a release with half its copy in English.
    var settings = false
    /// `--boot` — capture the boot window (and `--boot-phase` to choose which
    /// moment of it). It cannot be photographed any other way: the real one is
    /// up for a couple of seconds and `screencapture` needs Screen Recording
    /// permission this harness does not have.
    var boot = false
    var bootPhase: String?
    /// `--export` — capture the export page instead of the editor. It is its
    /// own window now (RFC-018 §6), so it is its own root view here; the soft
    /// proof in the centre is a render of the real recipe, which is the thing
    /// this flag exists to be able to look at. `--export-grid` is the same
    /// capture with the centre in Grid mode, so both halves of the mode
    /// transition have one.
    var export = false
    var exportGrid = false
    /// `--export-rail` — capture the Modern editor with its **export
    /// inspector** open, instead of the export page's own window.
    ///
    /// The same view serves two homes (`ExportPage(compact:)`), and the two
    /// are only comparable in one capture: the rail draws beside the
    /// parameter inspector and has to read as the same material, while the
    /// window draws alone. Nothing else can photograph that pair.
    var exportRail = false
    /// `--folded left|right|both` — capture with a rail folded.
    ///
    /// The 2026-09-17 PRD makes one requirement about state rather than
    /// layout: the two `sidebar` buttons "must also remain on the screen at
    /// any given time, but moves according to a good way". A folded rail has
    /// no header to hold its own button, so the bar takes it — and that is a
    /// thing that can only be *seen*, in the state the harness otherwise goes
    /// out of its way to reset (`session.leftCollapsed = false`, so that a
    /// panel folded days ago cannot silently remove a region from the
    /// measurement). This asks for the state on purpose.
    var foldLeft = false
    var foldRight = false
    /// `--stage film` captures the Modern material chooser and its histogram.
    var inspectorStage: InspectorStage?

    static func parse(_ args: [String]) -> SnapshotRequest? {
        guard let i = args.firstIndex(of: "--snapshot"), args.count > i + 2 else { return nil }
        let dims = args[i + 1].split(separator: "x").compactMap { Double($0) }
        guard dims.count == 2 else { return nil }
        var r = SnapshotRequest(size: CGSize(width: dims[0], height: dims[1]), output: URL(fileURLWithPath: args[i + 2]))
        if let j = args.firstIndex(of: "--open"), args.count > j + 1 { r.open = URL(fileURLWithPath: args[j + 1]) }
        if let j = args.firstIndex(of: "--wait"), args.count > j + 1, let w = Double(args[j + 1]) { r.wait = w }
        if let j = args.firstIndex(of: "--folded"), args.count > j + 1 {
            let which = args[j + 1]
            r.foldLeft = which == "left" || which == "both"
            r.foldRight = which == "right" || which == "both"
        }
        if let j = args.firstIndex(of: "--stage"), args.count > j + 1 {
            r.inspectorStage = InspectorStage(rawValue: args[j + 1])
        }
        if let j = args.firstIndex(of: "--zoom"), args.count > j + 1, let z = Double(args[j + 1]) { r.zoom = CGFloat(z) }
        if let j = args.firstIndex(of: "--mask"), args.count > j + 1 {
            let f = args[j + 1].split(separator: ",").map(String.init)
            if let kind = MaskComponentKind(rawValue: f[0]) {
                r.mask = (kind, f.count > 1 ? Double(f[1]) ?? -1 : -1, f.count > 2 && f[2] == "overlay")
            }
        }
        r.original = args.contains("--original")
        r.settings = args.contains("--settings")
        r.boot = args.contains("--boot")
        if let j = args.firstIndex(of: "--boot-phase"), args.count > j + 1 { r.bootPhase = args[j + 1] }
        if let j = args.firstIndex(of: "--print"), args.count > j + 1, let s = Double(args[j + 1]) {
            r.printAfter = s
        }
        r.exportGrid = args.contains("--export-grid")
        r.exportRail = args.contains("--export-rail")
        r.export = (r.exportGrid || args.contains("--export")) && !r.exportRail
        if let j = args.firstIndex(of: "--compare") {
            r.compare = args.count > j + 1 ? (Double(args[j + 1]) ?? 0.5) : 0.5
        }
        if let j = args.firstIndex(of: "--geometry"), args.count > j + 1 {
            let f = args[j + 1].split(separator: ",").compactMap { Double($0) }
            if f.count >= 5 {
                var g = Geometry()
                g.crop = CropRect(x: f[0], y: f[1], width: f[2], height: f[3])
                g.angle = f[4]
                if f.count > 5 { g.quarterTurns = Int(f[5]) }
                r.geometry = g
            }
        }
        return r
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    var session: Session? { SpektrafilmApp.session }
    var snapshot: SnapshotRequest?
    private let boot = BootWindowController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        // First statement, before anything else can want to log: `start()`
        // opens the session file, and records written before it (the static
        // session's own warm-up) land in the ring buffer only.
        Diagnostics.shared.start()
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Parsed here, not handed over from the scene: this fires before any
        // view's onAppear.
        guard let snapshot = SnapshotRequest.parse(CommandLine.arguments) else {
            openCommandLineArguments()
            // Not in snapshot mode: `Tools/snapshot.sh` builds its own window
            // and must not have a second one taking key, and a capture that
            // photographed a splash screen would be worthless.
            if let session { boot.present(session: session) }
            return
        }
        self.snapshot = snapshot
        Task { await runSnapshot(snapshot) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if LightroomInput.currentSenderIsLightroom() {
            session?.openFromLightroom(urls)
        } else {
            session?.open(urls: urls)
        }
    }

    /// A path passed on the command line opens too, so a capture or a script
    /// can launch one instance with a frame already in it rather than
    /// launching and then sending an open event to a second copy.
    func openCommandLineArguments() {
        let paths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        let urls = paths.map { URL(fileURLWithPath: $0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty {
            if CommandLine.arguments.contains("--lightroom-editor") { session?.openFromLightroom(urls) }
            else { session?.open(urls: urls) }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        // The session-end record. Its absence on the next launch is the only
        // evidence a hang, a jetsam kill or a panic leaves (§1.7), so this
        // must come before anything here that could itself fail.
        Diagnostics.shared.finish()
        session?.flushSave()
        if let c = session?.client { Task { await c.stop() } }
    }

    private var snapshotWindow: NSWindow?

    /// Leave the log honest on the way out.
    ///
    /// `runSnapshot` ends in `exit()`, which does not run
    /// `applicationWillTerminate` — so without this every capture leaves a
    /// session file with no end record, and RFC-016 §1.7 then reports an
    /// unclean exit on the *next* launch. The harness runs constantly, so
    /// that is a permanent false alarm in the user's own log. A snapshot that
    /// finished is a clean exit and must say so.
    private func snapshotExit(_ code: Int32) -> Never {
        Diagnostics.shared.finish()
        exit(code)
    }

    /// A compare or Original capture must not photograph the preview standing
    /// in for the native decode. Bounded so a failed render cannot hold the
    /// snapshot harness open.
    private func waitForNativeOriginal(_ session: Session) async {
        let deadline = Date().addingTimeInterval(5)
        while session.nativeOriginalInFlight, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    private func runSnapshot(_ req: SnapshotRequest) async {
        guard let session else { snapshotExit(2) }
        // Own window, own hosting view: the capture must not depend on when
        // (or whether) the SwiftUI scene's window is ordered in.
        let host = NSHostingView(rootView: req.boot
            ? AnyView(BootWindow(session: session, phase: req.bootPhase.flatMap {
                  switch $0 {
                  case "starting": .starting
                  case "warming": .warming
                  case "ready": .ready
                  default: nil
                  }
              }))
            : req.settings
            ? AnyView(SettingsWindow(session: session).environment(\.snapshotMode, true))
            : (req.export
               ? AnyView(ExportWindow(session: session, startIn: req.exportGrid ? .grid : .viewer))
               : AnyView(EditorWindow(session: session).environment(\.snapshotMode, true))))
        // Borderless, and never `center()`. A titled window is constrained to
        // the screen's visible frame, so asking for 1920×1080 on a smaller
        // display silently produced a 1800-point-wide capture — and every
        // measurement taken against it was then wrong by that ratio. The
        // capture must not depend on which display happens to be attached.
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: req.size),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        window.setFrame(CGRect(origin: .zero, size: req.size), display: true)
        host.frame = CGRect(origin: .zero, size: req.size)
        window.makeKeyAndOrderFront(nil)
        snapshotWindow = window
        // A capture must show the interface, not whatever panel the last
        // session happened to leave folded: the collapse flags persist in
        // UserDefaults, and a filmstrip collapsed days ago silently removed a
        // whole card from the measurement.
        session.leftCollapsed = req.foldLeft
        session.filmstripCollapsed = false
        // The same trap, one door along: a **rail width** persists too, and a
        // rail dragged to 328 in some earlier session makes every capture
        // measure 74 pt wide of the drawing. A capture is a check against the
        // drawing, so it has to be of a fresh install — which is exactly what
        // `PanelWidthRange.standard` is.
        session.snapshotPanelWidths = true
        // And one door further along again: a `PanelSection`'s expansion is
        // `@AppStorage` too, under `Session.uiKey + "section.<key>"`, and the
        // export page's collapse flag is its own key. Neither was reset, so
        // an export capture showed whichever sections a real run had last
        // left open — Summary is declared `initiallyExpanded: false` and
        // photographed expanded, which is precisely the kind of difference a
        // capture is supposed to be trusted about. Clearing the keys restores
        // every section's declared default rather than asserting a list of
        // them here, so a new section is covered the day it is written.
        let defaults = UserDefaults.standard
        for (k, _) in defaults.dictionaryRepresentation()
        where k.hasPrefix(Session.uiKey + "section.") {
            defaults.removeObject(forKey: k)
        }
        defaults.removeObject(forKey: Session.uiKey + "exportSettingsCollapsed")
        // `topCollapsed` is not reset here any more: the top bar is the
        // window's first row and cannot be collapsed, so no view reads that
        // flag. The stored property stays for one release so a preferences
        // file written by an older build still decodes.
        try? await Task.sleep(for: .milliseconds(300))
        if let open = req.open {
            session.open(urls: [open])
            // Opening a *folder* lands the app in Browse with nothing chosen,
            // which is right for a person and wrong for the one capture that
            // has to have a picture in it: the export page's centre pane is a
            // soft proof of the frame on the canvas.
            // A plain click, not `select`: the capture's export page reads its
            // batch off the picked set, and a frame put on the canvas without
            // being picked would export a folder of nothing.
            if req.export, session.selection == nil, let first = session.frames.first {
                session.click(first.id)
            }
            // A capture is of the *print*. The app itself opens onto the
            // decode and waits for a person to ask for the develop, and a
            // snapshot has nobody at the keyboard — so it asks here.
#if SILVERPHASE_FILM_DAMAGE_LAB
            if CommandLine.arguments.contains("--film-damage-proof-folder") {
                var p = session.params
                p.grainActive = CommandLine.arguments.contains("--film-damage-proof-with-grain")
                session.params = p
                let args = CommandLine.arguments
                func value(_ flag: String) -> String? {
                    guard let i = args.firstIndex(of: flag), args.indices.contains(i+1) else { return nil }
                    return args[i+1]
                }
                if let stock = value("--film-damage-proof-stock") {
                    session.selectFilmStock(stock)
                }
                if let format = value("--film-damage-proof-format") {
                    // 120 presets in the UI use their physical 56 mm short
                    // side. A proof of 645/6×6/6×7 must use that same anchor.
                    let side: FilmSide = value("--film-damage-proof-side") == "short" ? .short : .long
                    session.setFilmSide(side)
                    session.setFilmFrame(FilmFrame.named(format))
                    if let mm = value("--film-damage-proof-custom-mm").flatMap(Double.init) {
                        session.setSideLengthMM(mm)
                    }
                }
            }
#endif
            session.requestPrint()
        }
        session.rightCollapsed = req.foldRight
        if let stage = req.inspectorStage { session.inspectorStage = stage }
        if req.exportRail { session.showExport = true }
        let deadline = Date().addingTimeInterval(req.wait)
        while Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
            if req.open == nil { if Date() > deadline.addingTimeInterval(-req.wait + 1.0) { break } }
            // A live service session id, not the sidecar's `state`: a frame
            // edited in an earlier run is `.processed` on disk before this run
            // has rendered anything, and the loop used to exit on it.
            else if session.serviceSessionIDForExport != nil, !session.previewSoft,
                    let sel = session.selection, !session.busy,
                    session.frameStates[sel] == .processed { break }
        }
#if SILVERPHASE_FILM_DAMAGE_LAB
        if let flag = CommandLine.arguments.firstIndex(of: "--film-damage-proof-folder"),
           CommandLine.arguments.indices.contains(flag+1), let id = session.serviceSessionIDForExport {
            let folder = URL(filePath: CommandLine.arguments[flag+1],directoryHint:.isDirectory)
            do {
                try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
                let base = try await session.client.render(.export, RenderRequest(sessionID:id,tier:"full"))
                print("FILM_DAMAGE_PROOF_GRAIN", session.params.grainActive)
                let args = CommandLine.arguments
                func value(_ flag: String) -> String? {
                    guard let i = args.firstIndex(of: flag), args.indices.contains(i+1) else { return nil }
                    return args[i+1]
                }
                let target = value("--film-damage-proof-size").flatMap(Int.init) ?? 1200
                var probe = session.params
                probe.filmDamage.atlasVersion = args.contains("--film-damage-proof-fresh-recipe") ? .unified : .legacy
                session.params = probe
                guard target > 0, session.canApplyFilmDamage else { throw CocoaError(.fileReadCorruptFile) }
                let seed = value("--film-damage-proof-seed").flatMap(UInt32.init) ?? 125
                let densityTrial = value("--film-damage-proof-density").flatMap(Int.init)
                let scanCleanliness = value("--film-damage-proof-cleanliness").flatMap(Int.init)
                    .flatMap(FilmDamageSettings.Cleanliness.init(rawValue:))
                if args.contains("--film-damage-proof-square") {
                    let q = min(1, session.sourceImageSize.height / session.sourceImageSize.width)
                    let r = min(1, session.sourceImageSize.width / session.sourceImageSize.height)
                    var g = session.geometry
                    g.crop = .init(x:(1-q)/2,y:(1-r)/2,width:q,height:r)
                    if args.contains("--film-damage-proof-turn") { g.quarterTurns = 1 }
                    session.geometry = g.fitted(in:session.sourceImageSize)
                }
                for item in [("off", false, false), ("dust", true, false), ("scratches", false, true), ("both", true, true), ("replay", true, true)] {
                    var p=session.params
                    if args.contains("--film-damage-proof-fresh-recipe") {
                        var fresh = FilmDamageSettings(atlasVersion: .unified)
                        fresh.dust = item.1
                        fresh.scratches = item.2
                        fresh.seed = seed
                        p.filmDamage = fresh
                    } else {
                        p.filmDamage = .init(dust:item.1,scratches:item.2,seed:seed,densityTrial:densityTrial,scanCleanliness:scanCleanliness)
                    }
                    session.params=p
                    let recipe=ExportRecipe(format:.png,outputSize:.longEdge(target))
                    let out=try await Exporter.filePixels(session:session,recipe:recipe,sessionID:id,fixedTestInput:base)
                    try await Exporter.writeFinishedTexture(out.texture,scratch:out.scratch,space:out.target,
                               to:folder.appendingPathComponent(item.0+".png"),format:.png)
                }
                print("FILM_DAMAGE_PROOF_OK")
            } catch { print("FILM_DAMAGE_PROOF_ERROR",error.localizedDescription) }
        }
#endif
        try? await Task.sleep(for: .milliseconds(400))
        if let m = req.mask {
            session.addMask(m.kind)
            if var mask = session.selectedMask {
                mask.adjustments.exposure = m.exposure
                session.selectedMask = mask
            }
            session.maskOverlayVisible = m.overlay
            try? await Task.sleep(for: .milliseconds(300))
        }
        if let g = req.geometry {
            session.geometry = g.fitted(in: session.sourceImageSize)
            try? await Task.sleep(for: .milliseconds(300))
        }
        if let position = req.compare {
            session.comparePosition = position
            session.comparing = true
            await waitForNativeOriginal(session)
        }
        if req.original {
            session.toggledOriginal(true)
            await waitForNativeOriginal(session)
        }
        // The ceremony, if the capture asked for the wipe. Bounded, because a
        // film scan that never lands must leave a capture rather than a hang —
        // `printNegative` is a no-op guard, so the failure mode is a picture of
        // the print and an honest absence of the animation, not a wrong one.
        if let delay = req.printAfter {
            let deadline = Date().addingTimeInterval(20)
            while !session.negativePending, Date() < deadline {
                try? await Task.sleep(for: .milliseconds(50))
            }
            session.printNegative()
            session.renderer.applyDevelop(elapsed: delay)
            try? await Task.sleep(for: .milliseconds(120))
        }
        if let zoom = req.zoom {
            session.zoomTo(fraction: zoom)
            // A zoom no longer asks for a render, so this waits for the canvas
            // to be *settled* rather than for a tier: the native render of the
            // current grade, which the settle after the last edit started.
            let deadline = Date().addingTimeInterval(90)
            while Date() < deadline {
                try? await Task.sleep(for: .milliseconds(250))
                if !session.fullPending, session.canvasIsSettled { break }
            }
            try? await Task.sleep(for: .milliseconds(400))
        }
        host.frame = CGRect(origin: .zero, size: req.size)
        host.layoutSubtreeIfNeeded()
        let view: NSView = host
        guard view.bounds.size == req.size,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            FileHandle.standardError.write(Data("snapshot: wanted \(req.size), view is \(view.bounds.size)\n".utf8))
            snapshotExit(3)
        }
        view.cacheDisplay(in: view.bounds, to: rep)
        guard let png = rep.representation(using: .png, properties: [:]) else { snapshotExit(4) }
        try? png.write(to: req.output)
        print("snapshot \(Int(req.size.width))x\(Int(req.size.height)) → \(req.output.path)")
        snapshotExit(0)
    }
}
