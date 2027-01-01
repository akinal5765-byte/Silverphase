#if DEBUG
import Foundation
import CoreImage
import ImageIO
import UniformTypeIdentifiers
import UIKit
import SwiftUI

/// Pure configuration checks plus synthetic file/engine checks. No camera,
/// lock-screen activation, Photos permission or private input is used.
enum MobileLockedCameraChecks {
    @MainActor static func run() async {
        var checks: [String] = []
        var maximumDifference = 0
        let folder = URL.temporaryDirectory.appendingPathComponent("LockedCamera-Checks-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let report = URL.documentsDirectory.appendingPathComponent("locked-camera-report.json")
        do {
            func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
                if !condition() { throw MobileFailure.message(message) }
            }
            for (turn, pose) in [(0.0, MobileCameraCapturePose.portrait), (90, .landscapeLeft),
                                 (-90, .landscapeRight), (180, .portraitUpsideDown),
                                 (360, .portrait), (450, .landscapeLeft), (-180, .portraitUpsideDown)] {
                try require(MobileCameraCapturePose(quarterTurn: turn) == pose, "Incorrect physical capture pose")
            }
            try require(MobileCameraCapturePose(quarterTurn: .nan) == .portrait, "Nonfinite pose must not crash")
            checks.append("physical shutter-pose normalization across all four orientations; no host-window input")
            for canonical in [CGSize(width: 393, height: 852), CGSize(width: 768, height: 1024),
                              CGSize(width: 834, height: 1194), CGSize(width: 600, height: 800)] {
                for turn in [0.0, 90, -90, 180] {
                    let swapped = abs(turn) == 90
                    let viewport = swapped ? CGSize(width: canonical.height, height: canonical.width) : canonical
                    let layout = MobileCameraCanvasGeometry(viewport: viewport, interfaceQuarterTurn: turn)
                    try require(layout.contentSize == canonical, "Host rotation changed the camera's canonical layout size")
                }
            }
            checks.append("same camera canvas across four host orientations and phone/tablet/foldable/window sizes")
            let policies: [(Bool, Bool, Bool?, Bool, UIInterfaceOrientationMask)] = [
                (true, false, nil, false, .portrait), (true, false, nil, true, .portrait),
                (true, true, true, false, .all), (true, true, true, true, .portrait),
                (true, true, false, false, .portrait), (true, true, false, true, .portrait),
                (true, true, nil, false, .all), (true, true, nil, true, .portrait),
                (false, true, nil, false, .all), (false, true, nil, true, .portrait)]
            for (phone, detects, hinge, camera, expected) in policies {
                try require(MobileDeviceLayout.supportedOrientations(isPhone: phone, detectsHinge: detects,
                    hasHinge: hinge, cameraPresented: camera) == expected, "Camera restriction leaked into another device/page policy")
            }
            let previousCameraState = MobileDeviceLayout.cameraPresentationForChecks
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 393, height: 852))
            window.rootViewController = UIViewController()
            do {
                defer { MobileDeviceLayout.setCameraPresented(previousCameraState, window: window) }
                let probe = MobileCameraOrientationObserver.Probe()
                window.addSubview(probe)
                try require(MobileDeviceLayout.cameraPresentationForChecks, "Camera observer did not acquire its scoped orientation policy")
                probe.removeFromSuperview()
                try require(!MobileDeviceLayout.cameraPresentationForChecks, "Camera observer did not release its scoped orientation policy")
            }
            checks.append("camera-only orientation policies and real UIView attachment/removal restore the workspace policy")

            for turn in [0.0, 90, -90, 180] {
                let viewport = CGSize(width: 720, height: 560)
                let layout = MobileCameraCanvasGeometry(viewport: viewport, interfaceQuarterTurn: turn, followsInterface: true)
                try require(layout.contentSize == viewport && layout.rotation == 0, "Unfolded camera must not counter-rotate the UIKit scene")
            }
            try require(MobileDeviceLayout.supportedOrientations(isPhone: true, detectsHinge: true,
                            hasHinge: true, cameraPresented: true, cameraFollowsInterface: true) == .all,
                        "Unfolded camera must allow UIKit landscape")
            let tabletop = MobileWaistCameraGeometry(viewport: CGSize(width: 720, height: 560),
                divisionFrames: [CGRect(x: 0, y: 263, width: 720, height: 14)])
            try require(tabletop?.upper.maxY == 263 && tabletop?.lower.minY == 277,
                        "Tabletop layout must keep the two panels out of the hinge")
            try require(MobileWaistCameraGeometry(viewport: CGSize(width: 720, height: 560),
                            divisionFrames: [CGRect(x: 354, y: 0, width: 12, height: 560)]) == nil,
                        "Book posture must not enter tabletop camera")
            try require(MobileWaistCameraGeometry(viewport: CGSize(width: 720, height: 560), divisionFrames: []) == nil,
                        "Flat posture must not enter tabletop camera")
            checks.append("unfolded Duo orientation selection and system division geometry for tabletop vs book/flat")

            var browse = MobileCameraFilmPreviewSelection()
            let beforePicker = browse.generation
            browse.browse("grain", from: beforePicker)
            try require(browse.browsingID == "grain", "A drag can preview its current detent")
            browse.reset()
            let whilePickerVisible = browse.generation
            try require(browse.browsingID == nil && !browse.accepts(beforePicker),
                        "Opening the picker revokes the old carousel and clears its preview")
            browse.reset()
            let afterPicker = browse.generation
            browse.browse("mono", from: beforePicker)
            browse.browse("blue", from: whilePickerVisible)
            try require(browse.browsingID == nil, "Delayed scroll events cannot override a catalogue choice")
            browse.browse("new stock", from: afterPicker)
            browse.browse(nil, from: beforePicker)
            try require(browse.browsingID == "new stock", "Old animation cleanup cannot clear a newer drag")
            browse.browse(nil, from: afterPicker)
            try require(browse.browsingID == nil, "Current carousel can return control to the committed film")
            checks.append("camera film preview ownership across picker and wheel handoff")

            let wheel = MobileWaistFilmTrack(count: 27)
            let last = 26
            try require(wheel.index(at: last + 1) == 0 && wheel.index(at: last + 2) == 1 &&
                        wheel.index(at: -1) == 26,
                        "The film track must wrap through adjoining physical slots in both directions")
            try require(wheel.closestSlot(of: 0, to: last) == last + 1 &&
                        wheel.closestSlot(of: 26, to: last + 1) == last,
                        "Film choices from the lower picker should travel the shortest path around the track")
            let asymmetricPanel = MobileWaistCameraGeometry(
                viewport: CGSize(width: 627, height: 820),
                divisionFrames: [CGRect(x: -42, y: 410, width: 669, height: 12)]
            )
            let upperWheel = asymmetricPanel?.upperWheelFrame(leading: 42, trailing: 0) ?? .null
            try require(upperWheel.midX + 42 == 334.5,
                        "The upper wheel must share the physical screen axis with asymmetric safe insets")
            let settle = MobileWaistFilmTrack.Settle(origin: 26.42, destination: 28, velocity: 3, startedAt: 5)
            try require(abs(settle.position(at: 5) - 26.42) < 0.00001 && settle.position(at: 6) == 28,
                        "A release must begin at its dragged position and end exactly on the snapped slot")
            let pitch = MobileWaistFilmTrack.Aperture(size: CGSize(width: 669, height: 410)).pitch
            let smallStep: TimeInterval = 0.00001
            let releases = [300.0, 800.0, 1500.0].map {
                wheel.release(from: 26.21, velocity: $0 / pitch, startedAt: 5)
            }
            try require(zip(releases.map(\.destination), [26, 27, 28]).allSatisfy(==),
                        "A slow drag stays near its stock; a fast flick should coast over multiple slots")
            let extendedReleases = [-16.0, -8, 8, 16].map { velocity in
                wheel.release(from: 26.21, velocity: velocity, startedAt: 5, coastGain: 1.35)
            }
            for longer in extendedReleases {
                let prior = wheel.release(from: longer.origin, velocity: longer.velocity, startedAt: longer.startedAt)
                let priorTravel = abs(prior.position(at: prior.startedAt + prior.coastDuration) - prior.origin)
                let newTravel = abs(longer.position(at: longer.startedAt + longer.coastDuration) - longer.origin)
                try require(priorTravel > 0 && abs(newTravel / priorTravel - 1.35) < 0.00001 &&
                            abs(longer.destination - wheel.nearestSlot(to: longer.origin)) <= 5,
                            "The tabletop coast is longer in either direction but still bounded")
            }
            try require(MobileWaistFilmTrack.compactCoastGain(for: 4) == 1.35 &&
                        MobileWaistFilmTrack.compactCoastGain(for: 12) > 1.7 &&
                        MobileWaistFilmTrack.compactCoastGain(for: 18) > 2.1 &&
                        MobileWaistFilmTrack.compactCoastGain(for: -18) == MobileWaistFilmTrack.compactCoastGain(for: 18),
                        "Slow flicks keep their precision, while fast flicks get more symmetrical coasting")
            let fastReleases = [-30.0, -18, 18, 30].map { speed in
                wheel.release(from: 26.21, velocity: speed, startedAt: 5,
                              coastGain: MobileWaistFilmTrack.compactCoastGain(for: speed))
            }
            for fast in fastReleases {
                let prior = wheel.release(from: fast.origin, velocity: fast.velocity, startedAt: fast.startedAt, coastGain: 1.35)
                let pastTravel = abs(prior.position(at: prior.startedAt + prior.coastDuration) - prior.origin)
                let newTravel = abs(fast.position(at: fast.startedAt + fast.coastDuration) - fast.origin)
                try require(newTravel > pastTravel * 1.5 && abs(fast.destination - wheel.nearestSlot(to: fast.origin)) <= 8,
                            "A strong flick travels noticeably farther but stays bounded")
            }
            for motion in releases + extendedReleases + fastReleases {
                let seam = motion.startedAt + motion.coastDuration
                let initialSlope = (motion.position(at: 5 + smallStep) - motion.origin) / smallStep
                let coastSlope = (motion.position(at: seam) - motion.position(at: seam - smallStep)) / smallStep
                let springSlope = (motion.position(at: seam + smallStep) - motion.position(at: seam)) / smallStep
                let finish = motion.startedAt + motion.duration
                try require(abs(initialSlope - motion.velocity) < 0.002 && abs(coastSlope - springSlope) < 0.002 &&
                            motion.position(at: finish + smallStep) == CGFloat(motion.destination) &&
                            abs(motion.position(at: finish - smallStep) - CGFloat(motion.destination)) < 0.000001,
                            "Inertia, detent spring and final rest must share continuous position and speed")
            }
            for width: CGFloat in [390, 627, 669, 820] {
                let aperture = MobileWaistFilmTrack.Aperture(size: CGSize(width: width, height: 410))
                let center = aperture.cover(of: 28, at: settle.position(at: 6), reduceMotion: false).centerX
                let left = aperture.cover(of: 27, at: 28, reduceMotion: false).centerX
                let right = aperture.cover(of: 29, at: 28, reduceMotion: false).centerX
                try require(center == width / 2 && abs((left + right) / 2 - center) < 0.00001,
                            "Resizing the aperture must preserve the center of the settled group")
            }
            let wheelAperture = MobileWaistFilmTrack.Aperture(size: CGSize(width: 669, height: 410))
            let centeredCover = wheelAperture.cover(of: 0, at: 0, reduceMotion: false).pose
            let leftCover = wheelAperture.cover(of: -1, at: 0, reduceMotion: false).pose
            let rightCover = wheelAperture.cover(of: 1, at: 0, reduceMotion: false).pose
            let farCover = wheelAperture.cover(of: 2, at: 0, reduceMotion: false).pose
            let flatCover = wheelAperture.cover(of: 1, at: 0, reduceMotion: true).pose
            let corner = CGPoint(x: 83, y: 45)
            let leftCorner = leftCover.project(CGPoint(x: -corner.x, y: corner.y))
            let rightCorner = rightCover.project(corner)
            try require(centeredCover.project(corner) == corner && centeredCover.perspective == 0 &&
                        abs(leftCorner.x + rightCorner.x) < 0.00001 &&
                        abs(leftCorner.y - rightCorner.y) < 0.00001 &&
                        rightCover.verticalScale > farCover.verticalScale && flatCover.perspective == 0 &&
                        rightCover.contains(rightCorner, width: wheelAperture.width, height: wheelAperture.height),
                        "Keep the center cover flat, mirror peers about a common horizon, and hit-test the actual projection")
            for size in [CGSize(width: 390, height: 410), CGSize(width: 627, height: 410),
                         CGSize(width: 669, height: 410), CGSize(width: 820, height: 125)] {
                let aperture = MobileWaistFilmTrack.Aperture(size: size)
                func edge(_ slot: Int, at position: CGFloat, side: CGFloat, flat: Bool) -> CGFloat {
                    let cover = aperture.cover(of: slot, at: position, reduceMotion: flat)
                    return cover.centerX + cover.pose.project(CGPoint(x: side * aperture.width / 2, y: 0)).x
                }
                for step in -32...32 {
                    let position = CGFloat(step) / 32
                    for slot in -3..<3 {
                        for flat in [false, true] {
                            let gap = edge(slot + 1, at: position, side: -1, flat: flat)
                                - edge(slot, at: position, side: 1, flat: flat)
                            try require(gap > 5.9, "Tabletop covers must not touch while sliding or at rest")
                        }
                    }
                }
            }
            try require(wheelAperture.cover(of: 2, at: 0, reduceMotion: false).centerX
                            + farCover.project(CGPoint(x: -wheelAperture.width / 2, y: 0)).x
                            < wheelAperture.size.width - 12,
                        "Keep the next cover peeking at the Duo edge")
            checks.append("tabletop film wheel wraps continuously and chooses the nearest centered stock")

            // Measure the screen silhouette, including placement. A positive
            // perspective coefficient alone can describe an almost rectangular row.
            func silhouette(_ aperture: MobileWaistFilmTrack.Aperture, slot: Int, at position: CGFloat,
                            fold: CGFloat) -> (left: CGPoint, right: CGPoint) {
                let card = aperture.cover(of: slot, at: position, reduceMotion: false, fold: fold)
                func edge(_ x: CGFloat) -> CGPoint {
                    let p = card.pose.project(CGPoint(x: x, y: aperture.height / 2))
                    return CGPoint(x: p.x + card.centerX, y: p.y)
                }
                return (edge(-aperture.width / 2), edge(aperture.width / 2))
            }
            let hero = silhouette(wheelAperture, slot: 0, at: 0, fold: 1)
            let heroWidth = hero.right.x - hero.left.x
            let spinePitch = wheelAperture.compactPitch
            try require(heroWidth > 0.33 * spinePitch && heroWidth < 0.5 * spinePitch &&
                        abs(hero.left.y / hero.right.y - 0.75) < 0.00001 &&
                        abs(max(hero.left.y, hero.right.y) * 2 - wheelAperture.height) < 0.00001 &&
                        wheelAperture.dragPitch(reduceMotion: false) < wheelAperture.pitch * 0.5 &&
                        wheelAperture.dragPitch(reduceMotion: true) == wheelAperture.pitch,
                        "The folded center keeps a readable face, with the receding edge shorter")
            for step in -12...12 {
                let phase = CGFloat(step) / 32
                let pass = silhouette(wheelAperture, slot: 0, at: phase, fold: 1)
                try require(abs(pass.left.y / pass.right.y - 0.75) < 0.00001,
                            "The far edge stays shorter on both sides of the center crossing")
            }
            for phase: CGFloat in [-0.4, 0, 0.4] {
                for sign in [-1, 1] {
                    let inner = silhouette(wheelAperture, slot: 2 * sign, at: phase, fold: 1)
                    let outer = silhouette(wheelAperture, slot: 3 * sign, at: phase, fold: 1)
                    let near = sign < 0 ? outer.left : outer.right
                    let far = sign < 0 ? outer.right : outer.left
                    let preceding = sign < 0 ? inner.left : inner.right
                    try require(abs(abs(near.x - preceding.x) - spinePitch) < 1 &&
                                near.y < preceding.y && near.y * 2 < wheelAperture.height &&
                                far.y / near.y < 0.68 && outer.right.x - outer.left.x > 2 * heroWidth,
                                "Both banks taper in height away from the hinge while keeping opposing perspective")
                }
            }
            let opening = MobileWaistFilmTrack.Fold(origin: 1, destination: 0, began: 1, duration: 0.24)
            try require(opening.amount(at: 1) == 1 && opening.amount(at: 2) == 0 &&
                        abs(opening.amount(at: 1.12) - 0.5) < 0.00001,
                        "The cover reveal starts at the folded pose and reaches the front without overshoot")
            for release in fastReleases {
                let now = release.startedAt + 0.09
                let moving = release.position(at: now)
                let initialDrag: CGFloat = release.velocity > 0 ? 11 : -9
                let grab = MobileWaistFilmTrack.Grab(position: moving, translation: initialDrag, pitch: spinePitch)
                let partial = opening.amount(at: 1.12)
                let reversal = MobileWaistFilmTrack.Fold(origin: partial, destination: 1, began: now, duration: 0.11)
                try require(grab.position(at: initialDrag) == moving &&
                            abs(grab.position(at: initialDrag + spinePitch) - (moving - 1)) < 0.00001 &&
                            reversal.amount(at: now) == partial,
                            "Taking over a coast or a reveal preserves the displayed slot and fold at recognition")
            }
            for size in [CGSize(width: 390, height: 160), CGSize(width: 669, height: 410),
                         CGSize(width: 820, height: 125)] {
                let aperture = MobileWaistFilmTrack.Aperture(size: size)
                for foldIndex in 0...8 {
                    let amount = CGFloat(foldIndex) / 8
                    let lane = aperture.laneHeight
                    let hero = silhouette(aperture, slot: 0, at: 0, fold: amount)
                    try require(abs((hero.left.x + hero.right.x) / 2 - size.width / 2) < 0.00001 &&
                                lane + 28 <= size.height + 0.00001 &&
                                abs(max(hero.left.y, hero.right.y) * 2 - aperture.height) < 0.00001,
                                "Center the silhouette in the upper panel and leave room for the caption")
                    for phase in 0...24 {
                        let position = CGFloat(phase) / 24
                        for slot in -4..<4 {
                            let cover = aperture.cover(of: slot, at: position, reduceMotion: false, fold: amount)
                            let flat = aperture.cover(of: slot, at: position, reduceMotion: true, fold: amount)
                            try require(flat == aperture.cover(of: slot, at: position, reduceMotion: true),
                                        "Reduce Motion always uses the resting layout")
                            let face = silhouette(aperture, slot: slot, at: position, fold: amount)
                            let next = silhouette(aperture, slot: slot + 1, at: position, fold: amount)
                            try require(max(face.left.y, face.right.y) * 2 <= aperture.height + 0.00001,
                                        "Projected film graphics never grow taller than the native 16:9 cover")
                            try require(next.left.x - face.right.x > 2.8 && face.right.x > face.left.x,
                                        "Adjacent projected faces stay upright and separated during a drag")
                            let transform = cover.pose.transform(width: aperture.width, height: aperture.height)
                            for x in [-aperture.width / 2, aperture.width / 2] {
                                for y in [-aperture.height / 2, aperture.height / 2] {
                                    let p = cover.pose.project(CGPoint(x: x, y: y))
                                    let drawn = CGPoint(x: x + aperture.width / 2, y: y + aperture.height / 2)
                                        .applying(transform)
                                    try require(abs(drawn.x - aperture.width / 2 - p.x) < 0.00001 &&
                                                abs(drawn.y - aperture.height / 2 - p.y) < 0.00001 &&
                                                abs(p.y) < lane / 2 - 0.9,
                                                "All four rendered corners agree with the model and clear the clip")
                                }
                            }
                            let clippedCorner = CGPoint(x: aperture.width / 2 - 0.1, y: aperture.height / 2 - 0.1)
                            try require(!cover.pose.contains(cover.pose.project(clippedCorner),
                                                             width: aperture.width, height: aperture.height),
                                        "A tap outside the rounded artwork corner misses even inside the projected quad")
                            // Probe the sloping edge midway between its vertical ends.
                            let x = (face.left.x + face.right.x) / 2 - cover.centerX
                            let y = (face.left.y + face.right.y) / 2
                            try require(cover.pose.contains(CGPoint(x: x, y: y - 1), width: aperture.width, height: aperture.height) &&
                                        !cover.pose.contains(CGPoint(x: x, y: y + 1), width: aperture.width, height: aperture.height),
                                        "Touch follows the projected face boundary")
                        }
                    }
                }
            }
            checks.append("tabletop stack silhouette, spine spacing, fold/regrab continuity, clip and projected touch boundary")

            for size in [CGSize(width: 390, height: 125), CGSize(width: 669, height: 260),
                         CGSize(width: 820, height: 410)] {
                let stack = MobileWaistFilmTrack.Wallet(size: size)
                let hero = stack.card(at: 0, reveal: 1)
                let selected = hero.frame
                let retracted = stack.card(at: 0, reveal: 0).frame
                let preceding = stack.card(at: -1, reveal: 1).frame
                try require(selected.midX - retracted.midX >= 40 && selected.midY < retracted.midY &&
                            selected.intersects(preceding) && hero.angle > 0.08 &&
                            stack.card(at: 0, reveal: 1, reduceMotion: true).angle == 0 &&
                            stack.card(at: 1, reveal: 1).opacity == 0,
                            "The opaque forefront sleeve lifts up-right with a restrained turn and keeps overlapping its deck")
                let path = MobileWaistFilmTrack.CoverPose.outline.path(in: CGRect(origin: .zero, size: selected.size)).cgPath
                let pivot = CGPoint(x: selected.maxX, y: selected.maxY)
                let inset = min(15, selected.width * 0.2)
                let inside = CGPoint(x: pivot.x - inset * cos(hero.angle) + inset * sin(hero.angle),
                                     y: pivot.y - inset * sin(hero.angle) - inset * cos(hero.angle))
                let outside = CGPoint(x: pivot.x + inset * cos(hero.angle),
                                      y: pivot.y + inset * sin(hero.angle))
                try require(hero.contains(inside, outline: path) && !hero.contains(outside, outline: path),
                            "Hit testing follows a clockwise turn around the bottom-right corner")
                for slot in -6...3 {
                    let card = stack.card(at: CGFloat(slot), reveal: 1)
                    try require(card.opacity == ((-4...0).contains(slot) ? 1 : 0),
                                "Stationary sleeves show opaque faces, with no ghost in front or behind")
                }
                let farOpen = stack.card(at: -4, reveal: 0)
                let frontOpen = stack.card(at: -1, reveal: 0)
                let farClosed = stack.card(at: -4, reveal: 1)
                let frontClosed = stack.card(at: -1, reveal: 1)
                let openSpan = frontOpen.frame.minY - farOpen.frame.minY
                let closedSpan = frontClosed.frame.minY - farClosed.frame.minY
                try require(closedSpan / openSpan < 0.32 &&
                            farOpen.shade > 0.30 && farOpen.frame.width < selected.width * 0.50,
                            "Closed mode is visibly denser than the expanded moving deck")
                for step in -32...32 {
                    let coordinate = CGFloat(step) / 32
                    for count in [1, 2, 5, 9, 14] {
                        let slots = stack.slots(at: coordinate, count: count)
                        let model = MobileWaistFilmTrack(count: count)
                        try require(Set(slots.map { model.index(at: $0) }).count == slots.count,
                                    "Wallet stack never duplicates films when the catalog is short")
                        for slot in slots {
                            let card = stack.card(at: CGFloat(slot) - coordinate, reveal: 1)
                            let right = card.frame.maxX + card.frame.height * sin(card.angle)
                            let top = card.frame.maxY - card.frame.width * sin(card.angle) - card.frame.height * cos(card.angle)
                            try require(right <= size.width + 0.00001 && top >= -0.00001 &&
                                        card.frame.minY >= 0 && card.frame.maxY <= stack.laneHeight &&
                                        card.frame.minX >= 0 && card.frame.maxX <= size.width &&
                                        abs(card.frame.width / card.frame.height - 16.0 / 9.0) < 0.00001,
                                        "Wallet sleeves stay within the wide panel and preserve the film cover ratio")

                        }
                    }
                }
            }
            checks.append("tabletop wallet stacked sleeves adapt to the panel and reveal the foreground selection")

            for viewport in [CGSize(width: 540, height: 255), CGSize(width: 669, height: 410),
                             CGSize(width: 860, height: 610)] {
                let panel = CGRect(origin: .zero, size: viewport)
                let full = MobileCameraViewfinderGeometry.outerViewport(safeSize: viewport, top: 0,
                                                                        leading: 0, bottom: 16, trailing: 48)
                guard let layout = MobileDuoLandscapeCameraLayout(panel: panel, viewport: full) else {
                    try require(false, "Missing landscape split")
                    continue
                }
                let rail = layout.rail
                try require(layout.chrome.contains(rail) && rail.maxX < layout.finder.minX && rail.minY >= 60 &&
                            abs(layout.finder.minX - full.width * 0.48) < 0.00001 &&
                            layout.finder.maxX == full.maxX && layout.finder.height == full.height,
                            "Wallet and finder use separate lanes; the finder extends to the physical screen edges")
                try require(layout.statusTrailingInset == 48 &&
                            layout.chrome.maxX - layout.statusTrailingInset == panel.maxX,
                            "Only the right status rail must recover the actual side safe area")
                guard let bank = MobileCameraViewfinderGeometry.unfoldedCaptureBankFrame(
                    panel: panel, landscapeFinder: layout.finder, isInner: true, hasDivision: false) else {
                    try require(false, "Fully unfolded landscape camera must have a bottom bank")
                    continue
                }
                try require(layout.chrome.contains(bank) && layout.finder.contains(bank) &&
                            bank.minX == layout.finder.minX && bank.maxX == layout.finder.maxX &&
                            bank.minX > rail.maxX && bank.minY == panel.minY && bank.maxY == panel.maxY && bank.width >= 232,
                            "Landscape bottom controls use the whole finder lane with the original vertical system bounds")
                for (leading, trailing) in [(48.0, 0.0), (24.0, 24.0)] {
                    let mirrored = MobileCameraViewfinderGeometry.outerViewport(safeSize: viewport, top: 0,
                        leading: leading, bottom: 16, trailing: trailing)
                    guard let split = MobileDuoLandscapeCameraLayout(panel: panel, viewport: mirrored),
                          let bank = MobileCameraViewfinderGeometry.unfoldedCaptureBankFrame(
                            panel: panel, landscapeFinder: split.finder, isInner: true, hasDivision: false) else {
                        try require(false, "Missing asymmetric landscape split")
                        continue
                    }
                    try require(split.chrome.minX == mirrored.minX && split.chrome.maxX == mirrored.maxX &&
                                split.rail.minX == mirrored.minX + 12 &&
                                split.statusTrailingInset == trailing &&
                                split.chrome.maxX - split.statusTrailingInset == panel.maxX &&
                                bank.minX == split.finder.minX && bank.maxX == mirrored.maxX &&
                                bank.minY == panel.minY && bank.maxY == panel.maxY,
                                "Swapping the sidebar must not shift the physical shutter/wallet layout")
                }
                for aspect in [CGFloat(3.0 / 4.0), 4.0 / 3.0] {
                    let image = MobileCameraViewfinderGeometry.imageSize(in: layout.finder.size, aspect: aspect, fillsPanel: false)
                    try require(image.width <= layout.finder.width + 0.00001 &&
                                image.height <= layout.finder.height + 0.00001 &&
                                abs(image.width / image.height - aspect) < 0.00001,
                                "The right finder keeps the whole capture frame in either orientation")
                }
                let wallet = MobileWaistFilmTrack.Wallet(size: rail.size, expandedDepth: true, restingAxis: layout.wheelAxis)
                let resting = (-4...0).map { wallet.card(at: CGFloat($0), reveal: 1).verticalBounds }
                let top = resting.map(\.lowerBound).min() ?? 0
                let bottom = resting.map(\.upperBound).max() ?? 0
                let deckMidY = rail.minY + (rail.height - wallet.laneHeight) / 2 + (top + bottom) / 2
                try require(abs(deckMidY - full.midY) <= 1.5,
                            "The visible resting deck including the rotated card centers on the full screen")
                let pixels = wallet.artworkPixelLimit(displayScale: 3) ?? 0
                let tabletopPixels = MobileWaistFilmTrack.Wallet(size: CGSize(width: 669, height: 360))
                    .artworkPixelLimit(displayScale: 3) ?? 0
                try require([pixels, tabletopPixels].allSatisfy { (384...1280).contains($0) && $0.isMultiple(of: 128) },
                            "Both camera stacks request a stable high-resolution artwork bucket")
                let back = wallet.card(at: -4, reveal: 0)
                let front = wallet.card(at: 0, reveal: 0)
                let hero = wallet.card(at: 0, reveal: 1)
                let oldRailWidth = min(248, panel.width * 0.36)
                let oldCoverWidth = min(192, oldRailWidth * 0.72, (panel.height - 98) * 0.93)
                let restingSpan = wallet.card(at: -1, reveal: 1).frame.minY - wallet.card(at: -4, reveal: 1).frame.minY
                let openSpan = wallet.card(at: -1, reveal: 0).frame.minY - back.frame.minY
                try require(hero.frame.width >= oldCoverWidth * 1.27 && back.frame.width / front.frame.width < 0.36 &&
                            openSpan > restingSpan * 3 && wallet.pitch > 26,
                            "The split wallet has larger cards, a deeper moving deck and a more deliberate drag pitch")
                for step in -48...24 {
                    for phase in [CGFloat(0), 0.25, 0.5, 0.75, 1] {
                        let card = wallet.card(at: CGFloat(step) / 8, reveal: phase)
                        let right = card.frame.maxX + card.frame.height * sin(card.angle)
                        let top = card.frame.maxY - card.frame.width * sin(card.angle) - card.frame.height * cos(card.angle)
                        try require(card.frame.minX >= 0 && top >= -0.00001 && right <= rail.width + 0.00001 &&
                                    card.frame.maxY <= wallet.laneHeight &&
                                    abs(card.frame.width / card.frame.height - 16.0 / 9.0) < 0.00001,
                                    "Moving, resting and rotated landscape cards preserve 16:9 and fit inside the rail")
                    }
                }
            }
            let portrait = CGRect(x: 0, y: 0, width: 514, height: 820)
            try require(MobileDuoLandscapeCameraLayout(panel: portrait, viewport: portrait) == nil,
                        "The split layout is not shown in portrait")
            try require(MobileCameraViewfinderGeometry.unfoldedCaptureBankFrame(
                panel: portrait, landscapeFinder: nil, isInner: true, hasDivision: false) == portrait,
                "Fully unfolded portrait camera mounts its upright bottom bank across the safe screen")
            try require(MobileCameraViewfinderGeometry.unfoldedCaptureBankFrame(
                panel: portrait, landscapeFinder: nil, isInner: false, hasDivision: false) == nil &&
                MobileCameraViewfinderGeometry.unfoldedCaptureBankFrame(
                    panel: portrait, landscapeFinder: nil, isInner: true, hasDivision: true) == nil,
                "Folded, standard, tabletop and book-fold layouts must retain their original controls")
            checks.append("landscape film lane and right finder geometry, including asymmetric safe areas")

            // Pixel dimensions transcribed from the reported right lane;
            // its 4:3 portrait feed was about ten pixels short at each edge.
            let reportedLane = CGSize(width: 1067, height: 1442)
            let feed: CGFloat = 3.0 / 4.0
            try require(MobileCameraViewfinderGeometry.rightLaneCanFillVerticalGap(canvas: reportedLane, aspect: feed) &&
                        MobileCameraViewfinderGeometry.imageSize(in: reportedLane, aspect: feed, fillsPanel: true) == reportedLane,
                        "The reported right-lane hairlines are filled without changing aspect ratio")
            try require(!MobileCameraViewfinderGeometry.rightLaneCanFillVerticalGap(canvas: reportedLane, aspect: 4.0 / 3.0) &&
                        !MobileCameraViewfinderGeometry.rightLaneCanFillVerticalGap(canvas: reportedLane, aspect: 0.60),
                        "Larger vertical bars and side bars retain fit")
            let rightPrint = MobileCameraViewfinderGeometry.aspectSize(
                in: CGSize(width: reportedLane.height, height: reportedLane.width), aspect: 4.0 / 3.0, cover: true)
            try require(rightPrint.height >= reportedLane.width - 0.00001 && rightPrint.width >= reportedLane.height - 0.00001,
                        "A rotated developed print can cover those same right-lane edges")

            let captureAspect: CGFloat = 4.0 / 3.0
            for canvas in [CGSize(width: 528, height: 386), CGSize(width: 408, height: 258),
                           CGSize(width: 402, height: 778)] {
                for turn in [CGFloat(0), 90, 180, 270] {
                    let expected = turn == 90 || turn == 270 ? 1 / captureAspect : captureAspect
                    let aspect = MobileCameraViewfinderGeometry.orientedAspect(captureAspect, angle: turn)
                    let image = MobileCameraViewfinderGeometry.imageSize(in: canvas, aspect: aspect, fillsPanel: false)
                    try require(abs(image.width / image.height - expected) < 0.001 &&
                                    image.width <= canvas.width + 0.001 && image.height <= canvas.height + 0.001 &&
                                    (abs(image.width - canvas.width) < 0.001 || abs(image.height - canvas.height) < 0.001),
                                "The viewfinder should fit the entire oriented capture, not crop it to the panel")
                }
            }
            checks.append("Duo inner, outer, and tabletop preview sizing keeps the full oriented still-photo aspect")

            let innerLandscape = CGSize(width: 640, height: 452)
            let lowerPanel = CGSize(width: 409, height: 258)
            let innerPortrait = CGSize(width: 409, height: 580)
            let extendedLandscape = MobileCameraViewfinderGeometry.previewCanvas(
                panel: innerLandscape, bottomSafeArea: 24, isInner: true, isTabletop: false)
            let extendedTabletop = MobileCameraViewfinderGeometry.previewCanvas(
                panel: lowerPanel, bottomSafeArea: 20, isInner: true, isTabletop: true)
            try require(extendedLandscape == CGSize(width: 640, height: 476) &&
                        extendedTabletop == CGSize(width: 409, height: 278),
                        "Only the Duo photographic canvas extends by the measured bottom system inset")
            try require(MobileCameraViewfinderGeometry.previewCanvas(
                panel: innerPortrait, bottomSafeArea: 24, isInner: true, isTabletop: false) == innerPortrait &&
                        MobileCameraViewfinderGeometry.previewCanvas(
                panel: innerLandscape, bottomSafeArea: 24, isInner: false, isTabletop: false) == innerLandscape,
                        "Duo inner portrait and the outer/folded layout must retain the existing preview canvas")
            let composed = MobileCameraViewfinderGeometry.imageSize(
                in: extendedLandscape, aspect: 0.75, fillsPanel: false)
            try require(composed == CGSize(width: 357, height: 476),
                        "Portrait capture in a landscape Duo scene should reach the lower edge without cropping")
            checks.append("Duo landscape and tabletop camera backdrop extends under the bottom system area without cropping")

            for (inner, closed, selfie, expected) in [
                (false, true, false, true), (false, false, true, true),
                (true, false, false, false), (true, false, true, false), (false, false, false, false)
            ] {
                try require(MobileCameraViewfinderGeometry.usesFullOuterAperture(
                    isInner: inner, hingeClosed: closed, rearSelfie: selfie) == expected,
                    "Only folded and rear-selfie outer viewing use the full outer aperture")
            }
            let outer = MobileCameraViewfinderGeometry.outerViewport(
                safeSize: CGSize(width: 390, height: 760), top: 46, leading: 2, bottom: 34, trailing: 6)
            try require(outer == CGRect(x: -2, y: -46, width: 398, height: 840),
                        "Outer camera and its animation should extend behind all safe insets, not move the controls")
            let outerFinder = MobileCameraViewfinderGeometry.imageSize(in: outer.size, aspect: 0.75, fillsPanel: true)
            for stillAspect in [0.75, 4.0 / 3.0] {
                for swapsAxes in [false, true] {
                    let unrotated = swapsAxes ? CGSize(width: outer.height, height: outer.width) : outer.size
                    let printSize = MobileCameraViewfinderGeometry.aspectSize(in: unrotated, aspect: stillAspect, cover: true)
                    try require(printSize.width >= unrotated.width - 0.001 && printSize.height >= unrotated.height - 0.001
                                 && abs(printSize.width / printSize.height - stillAspect) < 0.001,
                                "The animation should cover the same aperture without stretching the source")
                }
            }
            try require(outerFinder == outer.size, "The viewfinder must cover the full outer frame")
            checks.append("outer rear selfie uses one full-screen viewport for preview and development")

            for capture in [CGFloat(0), 90, 180, 270] {
                let ahead = (capture + 90).truncatingRemainder(dividingBy: 360)
                let behind = (capture + 270).truncatingRemainder(dividingBy: 360)
                try require(MobileCameraViewfinderGeometry.previewAngle(layer: ahead, capture: capture, rearSelfie: true) == behind,
                            "Only rear selfies invert the relative display offset")
                try require(MobileCameraViewfinderGeometry.previewAngle(layer: ahead, capture: capture, rearSelfie: false) == ahead,
                            "Ordinary finder orientation should be untouched")
                try require(MobileCameraViewfinderGeometry.previewAngle(layer: capture, capture: capture, rearSelfie: true) == capture,
                            "Matching still and layer orientations don't need an offset")
                try require(MobileCameraViewfinderGeometry.developmentRotation(capture: capture, preview: behind) == -90,
                            "The developed image must share the finder transform without changing the saved image")
            }
            try require(MobileCameraViewfinderGeometry.developmentRotation(capture: 270, preview: 0) == 90 &&
                        MobileCameraViewfinderGeometry.previewAngle(layer: 90, capture: .nan, rearSelfie: true) == 90,
                        "Development must follow the finder, and invalid capture angles must fall back")
            checks.append("Duo rear-selfie preview and print share the inverse display offset")

            for (pose, expected) in [(0.0, 0.0), (90, -90), (180, -180), (270, 90)] {
                try require(MobileCameraViewfinderGeometry.outerControlRotation(scene: 0, device: pose) == expected,
                            "Outer glyphs must follow gravity when the host stays fixed in portrait")
                try require(MobileCameraViewfinderGeometry.outerControlRotation(scene: pose, device: pose) == 0,
                            "If the scene follows the roll, outer glyphs must not rotate twice")
            }
            checks.append("outer rear-selfie icons follow device orientation relative to the scene")

            let pinsFolded = MobileCameraViewfinderGeometry.pinsFoldedControls(
                isInner: false, hingeClosed: true, rearSelfie: false)
            try require(pinsFolded, "Folded Duo controls must use device-fixed portrait coordinates")
            let unaffected: [(Bool, Bool?, Bool)] = [
                (false, nil, false), (true, false, false), (false, false, true), (false, true, true)
            ]
            for (inner, closed, selfie) in unaffected {
                try require(!MobileCameraViewfinderGeometry.pinsFoldedControls(
                    isInner: inner, hingeClosed: closed, rearSelfie: selfie),
                    "Standard, unfolded and rear-selfie layouts must retain their existing orientation")
            }
            let portraitChrome = CGSize(width: 393, height: 800)
            for pose in [0.0, 90, -90, 180] {
                let swapped = abs(pose) == 90
                let viewport = swapped ? CGSize(width: portraitChrome.height, height: portraitChrome.width) : portraitChrome
                let layout = MobileCameraCanvasGeometry(viewport: viewport, interfaceQuarterTurn: pose)
                try require(layout.contentSize == portraitChrome,
                    "Folded shutter and header must retain the existing portrait control layout")
                let glyph = MobileCameraViewfinderGeometry.outerControlRotation(scene: 0, device: pose)
                try require((layout.rotation + glyph).remainder(dividingBy: 360) == 0,
                    "In-place glyph orientation must compensate a rotated outer host exactly once")
            }
            checks.append("folded Duo fixes the control bank and rotates only the glyphs relative to it")

            // Render the *production print surface*, not just a 4:3 bounding
            // box: an inverted 90-degree turn has exactly the same bounds.
            let finder = CGSize(width: 40, height: 76)
            func red(at point: CGPoint, in cg: CGImage) throws -> Bool {
                guard let pixel = cg.cropping(to: CGRect(origin: point, size: CGSize(width: 1, height: 1))) else {
                    throw MobileFailure.message("Missing orientation landmark")
                }
                var rgba = [UInt8](repeating: 0, count: 4)
                let ok = rgba.withUnsafeMutableBytes { bytes in
                    guard let ctx = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                        bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                    ctx.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
                    return true
                }
                try require(ok && rgba[3] > 245, "Transparent edge in framed print at \(point): \(rgba)")
                try require(abs(Int(rgba[0]) - Int(rgba[2])) > 96,
                            "Missing red/blue contrast at print landmark \(point): \(rgba)")
                return rgba[0] > rgba[2]
            }
            for capture in [0.0, 180.0] { // same portrait-locked window, opposite physical landscapes
                for mirrored in [false, true] {
                    let shot = MobileCameraShutterPresentation(shutterTurn: 0, outerFinderAngle: 90,
                        captureAngle: capture, mirrored: mirrored)
                    let view = MobileCameraPrintSurface(envelope: finder, aspect: 4.0/3.0,
                        rotation: shot.rotation(in: 0), sharedAperture: true, cover: true, squareCorners: true) {
                        HStack(spacing: 0) {
                            Color(.sRGB, red: 1, green: 0, blue: 0)
                            Color(.sRGB, red: 0, green: 0, blue: 1)
                        }
                    }
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 1
                    guard let image = renderer.cgImage else { throw MobileFailure.message("No rendered print") }
                    try require(image.width == 40 && image.height == 76, "Develop in the original finder aperture")
                    let redOnTop = (capture == 0) != mirrored
                    for x in [1, 38] {
                        let top = try red(at: CGPoint(x: x, y: 1), in: image)
                        let bottom = try red(at: CGPoint(x: x, y: 74), in: image)
                        try require(top == redOnTop && bottom != redOnTop, "Printed pixels must keep finder direction")
                    }
                    try require((shot.rotation(in: 90) - shot.rotation(in: 0) - 90).remainder(dividingBy: 360) == 0,
                                "A post-shutter window rotation compensates only once")
                }
            }
            let unmodified = MobileCameraShutterPresentation(shutterTurn: 90, outerFinderAngle: nil, captureAngle: 270)
            try require(unmodified.rotation(in: 90) == 0, "Inner Duo and regular cameras retain their previous rotation")
            checks.append("folded Duo: asymmetric print covers the finder's four corners in both landscapes, with and without mirroring")

            for pose in [0.0, 90, 180, -90] {
                for scene in [0.0, 90, -90] {
                    let glyph = MobileCameraViewfinderGeometry.outerControlRotation(scene: 0, device: pose)
                    let angle = MobileCameraFocusOrientation.rotation(chrome: glyph, pinnedChromeMount: scene)
                    let radians = (scene - pose) * .pi / 180
                    let up = CGPoint(x: sin(radians) * 12, y: -cos(radians) * 12)
                    let across = CGPoint(x: -up.y, y: up.x)
                    try require(MobileCameraFocusOrientation.acceptsDrag(up, rotation: angle)
                        && !MobileCameraFocusOrientation.acceptsDrag(across, rotation: angle)
                        && abs(MobileCameraFocusOrientation.verticalDrag(up, rotation: angle) + 12) < 0.0001,
                        "EV must increase toward the reticle's rotated top even if the folded window turns")
                }
            }
            checks.append("folded Duo focus and EV share the shutter glyph direction in portrait and both landscape hosts")

            let evRange = MobileCameraRecipe.exposureCompensationRange
            var smallDeltas = MobileCameraExposureControl.Drag(exposure: 0)
            var dragValue = 0.0
            for _ in 0..<9 { dragValue = smallDeltas.advance(movement: -1, range: evRange) }
            try require(dragValue == 0.1, "Sub-step pan motion must accumulate to a tenth")
            for _ in 0..<9 { dragValue = smallDeltas.advance(movement: 1, range: evRange) }
            try require(dragValue == 0, "Reversing the drag returns to exact zero")
            var bound = MobileCameraExposureControl.Drag(exposure: 3.9)
            try require(bound.advance(movement: -1000, range: evRange) == 4
                        && bound.advance(movement: 9, range: evRange) == 3.9,
                        "Reversing at the limit must not consume overscroll")
            try require(MobileCameraExposureControl.fine(0.05, range: evRange) == 0.05
                        && MobileCameraExposureControl.fine(-0.004, range: evRange) == 0,
                        "Fine input retains hundredths but never hides sub-hundredth state")
            checks.append("quick focus EV uses tenths, accumulates fractional gestures, clamps and reverses; ruler preserves hundredths")

            for device in [0.0, 90, -90, 180] {
                for scene in [0.0, 90, -90] {
                    let chrome = MobileCameraViewfinderGeometry.outerControlRotation(scene: 0, device: device)
                    let finder = MobileCameraFocusOrientation.rotation(chrome: chrome, pinnedChromeMount: scene)
                    for tilt in [-6.0, 0, 6] {
                        // Core Motion emits a wrapped roll, including the ±180° crossing.
                        let roll = (device + tilt).remainder(dividingBy: 360)
                        let level = MobileCameraLevelPresentation.finder(roll: roll, deviceQuarterTurn: device,
                                                                         finderRotation: finder)
                        try require(level.baseRotation == finder && level.needleRotation == -tilt
                                    && level.aligned == (tilt == 0),
                                    "The folded level must align and indicate the same signed tilt as the finder pose")
                    }
                }
            }
            for turn in [0.0, 90] {
                let before = MobileCameraLevelPresentation.finder(roll: 52, deviceQuarterTurn: turn, finderRotation: -turn)
                try require(before.baseRotation + before.needleRotation == -52,
                            "A folded finder quarter-turn must not also turn the gravity-based needle")
            }
            let legacyLevel = MobileCameraLevelPresentation.legacy(roll: -92, toolRotation: -90)
            try require(legacyLevel.baseRotation == 90 && legacyLevel.needleRotation == 2,
                        "Non-folded composition guides retain their previous rotation")
            checks.append("folded Duo level follows the finder; signed tilt is stable across window/quarter-turn changes")

            // Simulate the layer's aspect-fill projection on the same 4:3
            // portrait sensor. The UI consumes the returned layer point rather
            // than reusing the original tap percentage or pinning an off-frame
            // subject to the nearest edge. Actual conversion is AVFoundation's.
            let bounds = CGSize(width: 393, height: 524)
            let cinema = MobileCameraViewfinderGeometry.imageSize(in: bounds, aspect: 0.75,
                                                                  fillsPanel: false, outputAspect: .cinema)
            let panorama = MobileCameraViewfinderGeometry.imageSize(in: bounds, aspect: 0.75,
                                                                    fillsPanel: false, outputAspect: .xpan)
            let tapX = bounds.width * 0.25
            let cinemaX = tapX - (bounds.width - cinema.width) / 2
            let panoramaX = tapX - (bounds.width - panorama.width) / 2
            let y = bounds.height / 2
            let projected = MobileCameraFocusProjection.visiblePoint(CGPoint(x: cinemaX, y: y),
                                                                      in: CGRect(origin: .zero, size: cinema))
            try require(projected != nil && abs(projected!.x * cinema.width - cinemaX) < 0.0001 && cinemaX < 20,
                        "Cinema focus marker must move to the actual subject near the edge")
            try require(MobileCameraFocusProjection.visiblePoint(CGPoint(x: panoramaX, y: y),
                        in: CGRect(origin: .zero, size: panorama)) == nil,
                        "Panorama must hide an off-frame focus point rather than clamp it")
            for viewport in [CGSize(width: 393, height: 524), CGSize(width: 524, height: 393)] {
                let rect = CGRect(origin: CGPoint(x: 5, y: 7), size: viewport)
                for uv in [CGPoint(x: 0.25, y: 0.75), CGPoint(x: 0.75, y: 0.25),
                           CGPoint(x: 0.125, y: 0.875), CGPoint(x: 0.875, y: 0.125)] {
                    let zoomed = CGPoint(x: rect.minX + uv.x * viewport.width, y: rect.minY + uv.y * viewport.height)
                    let mapped = MobileCameraFocusProjection.visiblePoint(zoomed, in: rect)
                    try require(mapped != nil && abs(mapped!.x - uv.x) < 0.0001 && abs(mapped!.y - uv.y) < 0.0001,
                                "Projected orientation, mirror and zoom positions must use the current bounds")
                }
                try require(MobileCameraFocusProjection.visiblePoint(CGPoint(x: rect.maxX + 1, y: rect.midY), in: rect) == nil &&
                            MobileCameraFocusProjection.visiblePoint(CGPoint(x: CGFloat.nan, y: rect.midY), in: rect) == nil,
                            "Off-frame/invalid projected coordinates must not show an indicator")
            }
            checks.append("camera focus follows projected layer coordinates through aspect/rotation/zoom and hides outside crop")

            var thumbnail = CameraThumbnailPresentation<String>()
            let firstShot = UUID(), firstPhoto = UUID(), secondShot = UUID(), secondPhoto = UUID(), failedShot = UUID()
            thumbnail.begin(firstShot)
            thumbnail.land("first finder", captureID: firstShot)
            try require(thumbnail.landedPreview == "first finder" && thumbnail.latestPhotoID == nil,
                        "A landing before import must stay provisional, without a fake photo ID")
            thumbnail.imported(firstPhoto, captureID: firstShot, snapshot: "first finder")
            try require(thumbnail.landedPreview == nil && thumbnail.latestPreview == "first finder" &&
                        thumbnail.latestPhotoID == firstPhoto, "Import must hand off the same image without blanking")
            thumbnail.developed("first print", photoID: firstPhoto)
            thumbnail.begin(secondShot)
            thumbnail.land("late first frame", captureID: firstShot)
            thumbnail.land("second finder", captureID: secondShot)
            thumbnail.developed("first re-render", photoID: firstPhoto)
            try require(thumbnail.landedPreview == "second finder" && thumbnail.latestPhotoID == firstPhoto,
                        "Previous work must not overwrite the next capture's landed frame")
            thumbnail.imported(secondPhoto, captureID: secondShot, snapshot: nil)
            thumbnail.developed("stale first print", photoID: firstPhoto)
            thumbnail.captureFailed(firstShot)
            try require(thumbnail.latestPhotoID == secondPhoto && thumbnail.latestPreview == "second finder",
                        "Only the current photo may replace its provisional image")
            thumbnail.developed("second print", photoID: secondPhoto)
            thumbnail.begin(failedShot)
            thumbnail.land("failed finder", captureID: failedShot)
            thumbnail.captureFailed(failedShot)
            thumbnail.land("late failed finder", captureID: failedShot)
            try require(thumbnail.landedPreview == nil && thumbnail.latestPreview == "second print" &&
                        thumbnail.latestPhotoID == secondPhoto, "Failed import must withdraw its provisional thumbnail")
            thumbnail.developed(nil, photoID: secondPhoto)
            try require(thumbnail.latestPreview == nil && thumbnail.latestPhotoID == secondPhoto,
                        "Failed development clears the provisional image but keeps the imported original")
            let thirdShot = UUID(), thirdPhoto = UUID()
            thumbnail.begin(thirdShot)
            thumbnail.imported(thirdPhoto, captureID: thirdShot, snapshot: "third finder")
            thumbnail.developed("third print", photoID: thirdPhoto)
            thumbnail.land("late landing", captureID: thirdShot)
            try require(thumbnail.landedPreview == nil && thumbnail.latestPreview == "third print",
                        "A finished import/development must not be overwritten by a late animation completion")
            checks.append("camera thumbnail: delayed import/preview, successive shots, stale callbacks, capture/development failure")

            // Exercise the exact presentation token used by the root task,
            // fallback renderer and delayed freeze completion. File identity
            // stays in its independent thumbnail import/commit lifecycle.
            for interruptedAfterFrame in [false, true] {
                var lifetime = CameraRevealLifetime()
                var display = CameraThumbnailPresentation<String>()
                let shot = UUID(), photo = UUID(), following = UUID()
                lifetime.begin(shot, animated: true)
                display.begin(shot)
                if interruptedAfterFrame {
                    try require(lifetime.permits(shot), "Current finder was not allowed to start")
                    display.land("finder", captureID: shot)
                }
                try require(lifetime.end(shot), "Runtime error/interruption must end the current animation")
                try require(!lifetime.permits(shot) && lifetime.captureID == nil && !lifetime.end(shot),
                            "Late freeze/fly completion or fallback must not revive an interrupted animation")
                try require(display.pendingCaptureID == shot, "Cancelling presentation must not cancel original import")
                display.imported(photo, captureID: shot, snapshot: "original finder")
                display.developed("developed photo", photoID: photo)
                try require(display.latestPhotoID == photo && display.latestPreview == "developed photo",
                            "Successful file work must complete after losing the preview")
                lifetime.begin(following, animated: true)
                try require(!lifetime.end(shot) && lifetime.permits(following),
                            "A stale disappearance/animation completion must not stop the next shutter")
                try require(lifetime.end(following), "The next shutter must independently finish")
                lifetime.begin(UUID(), animated: false)
                try require(lifetime.captureID == nil, "Reduced motion must not authorize a delayed reveal")
            }
            checks.append("camera reveal lifetime: interruption before/after freeze, late callbacks, unaffected save and next shutter")

            do {
                // An asymmetric real bitmap with edge stripes and interior landmarks.
                // Compare the display-only CGImage crop against the actual still
                // geometry after all EXIF directions and mirrors; sample pixels in
                // the center square (the round thumbnail's content).
                let testW = 400, testH = 300
                var pixels = [UInt8](repeating: 255, count: testW * testH * 4)
                for row in 0..<testH {
                    for col in 0..<testW {
                        let edge = row < 20 || col < 20 || row >= testH - 20 || col >= testW - 20
                        let marker = edge || ((row / 37 + col / 53) % 2 == 0)
                        let offset = (row * testW + col) * 4
                        pixels[offset] = marker ? 255 : 0
                        pixels[offset + 1] = 0
                        pixels[offset + 2] = marker ? 0 : 255
                    }
                }
                guard let provider = CGDataProvider(data: Data(pixels) as CFData),
                      let bitmap = CGImage(width: testW, height: testH, bitsPerComponent: 8, bitsPerPixel: 32,
                        bytesPerRow: testW * 4, space: CGColorSpaceCreateDeviceRGB(),
                        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
                else { throw MobileFailure.message("Cannot construct finder test image") }
                let cropContext = CIContext(options: [.cacheIntermediates: false])
                for orientation in 1...8 {
                    let ci = CIImage(cgImage: bitmap).oriented(forExifOrientation: Int32(orientation))
                    guard let orientedImage = cropContext.createCGImage(ci, from: ci.extent) else {
                        throw MobileFailure.message("Cannot orient finder test image")
                    }
                    let ratio = CGFloat(orientedImage.width) / CGFloat(orientedImage.height)
                    for preset in [MobileCameraAspect.original, .square, .cinema, .xpan] {
                        guard let temporary = CameraFinderSnapshot.cropped(orientedImage, aspect: preset, finderAspect: ratio) else {
                            throw MobileFailure.message("Cannot crop finder snapshot")
                        }
                        let stillGeometry = MobileCameraRecipe(outputAspect: preset).captureGeometry(sourceAspect: ratio)
                        let expected = try stillGeometry.apply(to: orientedImage)
                        try require(temporary.width == expected.width && temporary.height == expected.height,
                                    "The landed snapshot aperture must match the selected still aperture")
                        let side = min(temporary.width, temporary.height)
                        for dx in [-0.29, 0.0, 0.29] {
                            for dy in [-0.29, 0.0, 0.29] {
                                let point = CGPoint(x: (Double(temporary.width) / 2 + Double(side) * dx).rounded(.down),
                                                    y: (Double(temporary.height) / 2 + Double(side) * dy).rounded(.down))
                                let a = try red(at: point, in: temporary), b = try red(at: point, in: expected)
                                try require(a == b, "The square thumbnail landmark must not jump between finder and print")
                            }
                        }
                    }
                }
                try require(CameraFinderSnapshot.cropped(bitmap, aspect: .original, finderAspect: 4.0 / 3) === bitmap,
                            "Original-ratio animation must keep the same image")
                checks.append("camera landed snapshot uses selected aperture and matches still landmarks for all 8 EXIF directions/mirrors")
            }

            // Data-driven strip: render the actual interactive structure at
            // both normal and narrow widths without altering the camera.
            let statusItems: [CameraStatusItem] = [
                .init(destination: .diffusion, identifier: "camera.status.diffusion", title: "Diffusion", value: "Black Pro-Mist",
                      glyph: .symbol("camera.filters"), active: true, priority: .creative),
                .init(destination: .aperture, identifier: "camera.status.aperture", title: "Aperture", value: "ƒ/1.8",
                      glyph: .text("ƒ/1.8"), active: true, priority: .aperture),
                .init(destination: .halation, identifier: "camera.status.halation", title: "Halation", value: "Follow film",
                      glyph: .halation(enabled: true), detail: "Film", priority: .halationDefault),
                .init(destination: .exposure, identifier: "camera.status.exposure", title: "Exposure", value: "+1.0 EV",
                      glyph: .text("+1.0"), detail: "EV", active: true, priority: .exposure),
                .init(destination: .preview, identifier: "camera.look-status", title: "Preview", value: "Unavailable",
                      glyph: .symbol("exclamationmark.triangle"), active: true, priority: .previewFailure),
                .init(destination: .flash, identifier: "camera.status.flash", title: "Flash", value: "Auto",
                      glyph: .symbol("bolt.badge.automatic"), active: true, priority: .flash),
                .init(destination: .aspect, identifier: "camera.status.aspect", title: "Ratio", value: "2.35:1",
                      glyph: .text("2.35:1"), active: true, priority: .aspect),
                .init(destination: .format, identifier: "camera.status.format", title: "Capture format", value: "ProRAW · 12MP",
                      glyph: .text("ProRAW"), detail: "12MP", priority: .format)
            ]
            try require(Set(statusItems.map(\.id)).count == statusItems.count,
                        "Status items must identify their existing destinations uniquely")
            try require(CameraStatusItem.visible(statusItems, limit: 100).map(\.destination) == statusItems.map(\.destination) &&
                        CameraStatusItem.visible(statusItems, limit: 6).map(\.destination) == [.halation, .exposure, .preview, .flash, .aspect, .format] &&
                        CameraStatusItem.visible(statusItems, limit: 2).map(\.destination) == [.aspect, .format] &&
                        CameraStatusItem.visible(statusItems, limit: 1).map(\.destination) == [.format],
                        "Choose the fitting priority cutoff without a fixed item maximum; retain stable display order")
            let creativeStates = statusItems.filter { [.diffusion, .aperture, .halation, .aspect, .format].contains($0.destination) }
            try require(CameraStatusItem.visible(creativeStates, limit: 3).map(\.destination) == [.halation, .aspect, .format],
                        "Film halation should outrank optional aperture and diffusion while preserving ratio and format")
            for width in [CGFloat(40), 100, 124, 235, 320, 500, 680] {
                let strip = CameraStatusStrip(items: statusItems, rotation: 0, animated: false, select: { _ in })
                    .frame(width: width)
                let renderer = ImageRenderer(content: strip)
                renderer.scale = 1
                guard let image = renderer.cgImage else {
                    throw MobileFailure.message("Camera status strip could not fit its viewport")
                }
                try require(image.width == Int(width) && image.height == Int(MobileCameraDockMetrics.controlDiameter),
                            "Camera status strip must remain one row in narrow and wide viewports")
            }
            checks.append("camera status strip: priority ordering, all fitting candidates, adaptive one-row bounds")

            let legacy = try JSONDecoder().decode(MobileCameraRecipe.self,
                from: Data(#"{"metering":"center_weighted","diffusion":"off"}"#.utf8))
            try require(legacy.filmID == nil, "Legacy captures must not invent a film")
            try require(legacy.captureGeometry(sourceAspect: 4.0 / 3).value.isIdentity, "Legacy captures must remain uncropped")
            let zoomed = MobileCameraRecipe(cropZoom: 2)
            let restoredZoom = try JSONDecoder().decode(MobileCameraRecipe.self, from: JSONEncoder().encode(zoomed))
            try require(restoredZoom.captureGeometry(sourceAspect: 4.0 / 3).value.crop == CropRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
                        "The lock-screen handoff must preserve the centered 2× Bayer crop")
            for aspect in MobileCameraAspect.allCases {
                let recipe = MobileCameraRecipe(cropZoom: 2, outputAspect: aspect)
                let restored = try JSONDecoder().decode(MobileCameraRecipe.self, from: JSONEncoder().encode(recipe))
                for source in [4.0 / 3, 3.0 / 4, 1.0] {
                    let rect = restored.captureGeometry(sourceAspect: source).value.crop
                    let target = aspect.ratio(for: source)
                    try require(abs(rect.rect.midX - 0.5) < 1e-8 && abs(rect.rect.midY - 0.5) < 1e-8 &&
                                max(rect.width, rect.height) == 0.5 && abs(source * rect.width / rect.height - target) < 1e-8,
                                "Camera framing lost the zoom, center or output aspect")
                    for panel in [CGSize(width: 390, height: 844), CGSize(width: 760, height: 360),
                                  CGSize(width: 834, height: 1194), CGSize(width: 540, height: 350)] {
                        for fill in [false, true] {
                            let frame = MobileCameraViewfinderGeometry.imageSize(in: panel, aspect: source,
                                                                                 fillsPanel: fill, outputAspect: aspect)
                            let base = MobileCameraViewfinderGeometry.imageSize(in: panel, aspect: source, fillsPanel: fill)
                            try require(frame.width <= base.width + 1e-6 && frame.height <= base.height + 1e-6 &&
                                        (aspect == .original ? frame == base : abs(frame.width / frame.height - target) < 1e-8),
                                        "Output crop changed the panel bounds or lost the composed ratio")
                        }
                    }
                }
            }
            let square = MobileCameraRecipe(outputAspect: .xpan, squareSourceSwapsAxes: true)
            try require(square.captureGeometry(sourceAspect: 1).outputSize(for: CGSize(width: 650, height: 650)) ==
                        CGSize(width: 240, height: 650), "Quarter-turn of a square front capture changed the XPan crop")
            try require(MobileCameraAspect.cinema.ratio(for: 1.5) == 2.35, "Cinema must use 2.35:1")
            checks.append("camera output ratios, centered zoom, landscape/portrait/square handoff and panel containment")
            var legacyValues: [String: WireValue] = ["film_stock": .string("kodak_portra_400")]
            try MobileDocument.applyCapturedRecipe(legacy, to: &legacyValues)
            try require(legacyValues["film_stock"]?.stringValue == "kodak_portra_400", "Legacy import changed its film")
            try require(legacyValues["exposure_compensation_ev"] == nil, "Legacy import invented an EV override")
            try require(legacy.preferredFlash == nil, "Legacy contexts should inherit the off default")
            for preferred in MobileCameraFlashPreference.allCases {
                for supported in [[MobileCameraFlashPreference.off], [.off, .auto], [.off, .on], [.off, .auto, .on]] {
                    for hardwareAvailable in [false, true] {
                        let wanted = hardwareAvailable && supported.contains(preferred) ? preferred : .off
                        try require(preferred.effective(supported: supported, hardwareAvailable: hardwareAvailable) == wanted,
                                    "Flash capability fallback must never change the last explicit choice")
                        // A newly attached compatible lens immediately restores it.
                        try require(preferred.effective(supported: MobileCameraFlashPreference.allCases) == preferred,
                                    "Flash preference did not recover after a temporary fallback")
                    }
                }
                let context = MobileCameraRecipe(preferredFlash: preferred)
                let imported = try JSONDecoder().decode(MobileCameraRecipe.self, from: JSONEncoder().encode(context))
                try require(imported.preferredFlash == preferred && imported.viewfinderRecipe(native: true).preferredFlash == nil &&
                            imported.viewfinderRecipe(native: false).preferredFlash == nil,
                            "Lock-screen context must retain flash preference without invalidating live film previews")
            }
            checks.append("flash preference: old context compatibility, capability/thermal fallback and lock-screen context round-trips")
            try require(legacyValues["halation_active"] == nil && legacyValues["_grainAmount"] == nil &&
                        legacyValues["camera_diffusion_strength"]?.doubleValue == 0.5, "Legacy effects changed")
            checks.append("old lock-screen sidecars remain readable and preserve their original film policy")

            let sharedFilmFrames = FilmFrame.all
            try require(sharedFilmFrames.count == MobileProcessContract.frames.count &&
                        zip(sharedFilmFrames, MobileProcessContract.frames).allSatisfy {
                            $0.0.id == $0.1.id && $0.0.short == $0.1.short && $0.0.long == $0.1.long
                        }, "Camera physical film presets must match the editor's desktop contract")
            try require(legacy.filmSize == nil && legacyValues["_filmFrame"] == nil,
                        "Legacy captures must retain their existing physical film defaults")
            for frame in sharedFilmFrames {
                for side in FilmSide.allCases {
                    let size = MobileCameraFilmSize(frameID: frame.id, side: side.rawValue,
                        lengthMM: frame.id == FilmFrame.custom.id ? 42 : frame.side(side), unit: .inch)
                    var shot = MobileCameraRecipe(filmID: "kodak_portra_400", outputAspect: .xpan, filmSize: size)
                    let frozen = try JSONDecoder().decode(MobileCameraRecipe.self, from: JSONEncoder().encode(shot))
                    var values: [String: WireValue] = [:]
                    try MobileDocument.applyCapturedRecipe(frozen, to: &values)
                    try require(frozen.filmSize == size &&
                                values["_filmFrame"]?.stringValue == frame.id &&
                                values["_filmSide"]?.stringValue == side.rawValue &&
                                values["_sideLengthMM"]?.doubleValue == size.lengthMM &&
                                values["_sideUnit"]?.stringValue == "inch",
                                "Captured physical size must use the editor's four recipe fields")
                    for aspect in [4.0 / 3, 3.0 / 4, 1.0] {
                        let wire = try MobileProcessContract.wire(values, aspect: aspect)
                        let expected = min(200, max(4, size.lengthMM * (side == .short ? max(aspect, 1 / aspect) : 1)))
                        try require(wire["film_format_mm"]?.doubleValue == expected,
                                    "Physical emulsion size does not reach the engine")
                    }
                    let crop = shot.captureGeometry(sourceAspect: 4.0 / 3)
                    shot.filmID = "kodak_ektachrome_100"
                    shot.filmSize?.lengthMM = 18
                    try require(frozen.filmSize == size && shot.captureGeometry(sourceAspect: 4.0 / 3) == crop &&
                                frozen.viewfinderRecipe(native: true).filmSize?.unit == .mm &&
                                frozen.viewfinderRecipe(native: false).filmSize == nil,
                                "Film size must freeze independently of stock, crop, and display units")
                }
            }
            checks.append("physical film size presets equal editor, legacy and locked handoff round-trip, engine reference size, independent output crop")

            try require(MobileCameraRecipe().metering == .sourceBrightness && legacy.metering == .center_weighted,
                        "Only fresh capture recipes default to original brightness")
            for raw in [false, true] {
                for mode in MobileMeteringMode.allCases {
                    let shot = MobileCameraRecipe(metering: mode)
                    var state = shot.values
                    MobileDocument.applyOriginalBrightnessIfNeeded(raw: raw, capture: shot, legacyFilmOnly: false, to: &state)
                    try require(MobileCameraPrep.enabled(state) == (raw && mode == .sourceBrightness), "Wrong per-shot RAW reference")
                    try require(state["auto_exposure"]?.boolValue == mode.usesFilmMeter, "Changed explicit capture meter")
                    try require(state[MobileCameraPrep.baseline] == nil, "Copied a fitted EV into a new photo")
                }
            }
            let films = ["kodak_portra_400", "ilford_hp5_plus_400", "kodak_ektachrome_100"]
            for id in films {
                var selection = MobileCameraRecipe(filmID: id, diffusion: .pro_mist, exposureCompensationEV: 1,
                    outputAspect: .xpan, halationEnabled: true, halationAmount: 1.6,
                    grainEnabled: false, grainMultiplier: 0.5, diffusionStrength: 0.75)
                let shutter = selection
                let context = try JSONEncoder().encode(selection.withoutExposureCompensation)
                let locked = try JSONDecoder().decode(MobileCameraRecipe.self, from: context)
                try require(context.count < 4096 && locked.exposureCompensationEV == nil &&
                            locked == shutter.withoutExposureCompensation, "Lock-screen effect inheritance failed")
                selection.grainEnabled = true
                let native = shutter.viewfinderRecipe(native: true)
                try require(selection.viewfinderRecipe(native: true) == native, "Grain restarted the native preview")
                selection.halationEnabled = false
                try require(selection.viewfinderRecipe(native: true) != native &&
                            selection.viewfinderRecipe(native: false) == shutter.viewfinderRecipe(native: false),
                            "A spatial effect changed the LUT request or missed the native preview")
                let saved = try JSONDecoder().decode(MobileCameraRecipe.self, from: JSONEncoder().encode(shutter))
                var values: [String: WireValue] = [:]
                try MobileDocument.applyCapturedRecipe(saved, to: &values)
                let wire = try MobileProcessContract.wire(values, aspect: 1)
                try require(wire["grain_active"]?.boolValue == false && wire["halation_active"]?.boolValue == true &&
                            wire["halation_amount"]?.doubleValue == 1.6 && wire["camera_diffusion_strength"]?.doubleValue == 0.75,
                            "Later controls leaked into the captured sidecar")
                let next = try MobileProcessContract.wire(selection.values.merging(["film_stock": .string(id)]) { _, v in v }, aspect: 1)
                try require(next["grain_active"]?.boolValue == true && next["halation_active"]?.boolValue == false &&
                            next["grain_amount"]?.doubleValue == MobileProcessContract.ownGrain(id) * 0.5,
                            "The new shot lost the stock-relative multiplier or switches")
            }
            var delivered: [MobileCameraRecipe] = []
            let writer = CameraContextWriter { delivered.append($0) }
            let firstChange = MobileCameraRecipe(grainMultiplier: 0.6)
            let lastChange = MobileCameraRecipe(grainMultiplier: 1.4)
            writer.submit(firstChange)
            writer.submit(lastChange)
            await writer.worker?.value
            try require(delivered == [lastChange], "A stale ruler value reached the lock-screen context")
            writer.submit(firstChange)
            await writer.worker?.value
            try require(delivered == [lastChange, firstChange], "The context writer did not restart")
            let invalid = MobileCameraRecipe(halationAmount: 100, grainMultiplier: -.infinity, diffusionStrength: -1)
            try require(invalid.resolvedHalation == 4 && invalid.resolvedGrain == 1 && invalid.resolvedDiffusion == 0.125,
                        "Invalid camera values reached the engine")
            checks.append("per-shot effects, stock multipliers, lock-screen context and finder invalidation")

            var combinations = 0
            for id in films {
                let stock = StockCatalog.shared.stock(id)!
                for mode in MobileMeteringMode.allCases { for diffusion in MobileDiffusionFilter.allCases {
                    let ev = [-1.25, 0, 1.5][combinations % 3]
                    let selected = MobileCameraRecipe(filmID: id, metering: mode, diffusion: diffusion, exposureCompensationEV: ev)
                    let encoded = try JSONEncoder().encode(selected)
                    try require(encoded.count < 4096, "CameraCaptureIntent context exceeds its size budget")
                    let restored = try JSONDecoder().decode(MobileCameraRecipe.self, from: encoded)
                    try require(restored == selected, "Per-shot recipe lost a setting")
                    var values: [String: WireValue] = [:]
                    try MobileDocument.applyCapturedRecipe(restored, to: &values)
                    try require(values["film_stock"]?.stringValue == id, "Selected film was not imported")
                    try require(values["auto_exposure"]?.boolValue == mode.usesFilmMeter, "Imported meter differs")
                    try require(values["camera_diffusion_active"]?.boolValue == (diffusion != .off), "Imported filter differs")
                    try require(values["exposure_compensation_ev"]?.doubleValue == ev, "Imported EV differs")
                    let wire = try MobileProcessContract.wire(values, aspect: 4.0 / 3)
                    try require(wire["exposure_compensation_ev"]?.doubleValue == ev, "Render EV differs")
                    try require(values["digital_intermediate"]?.boolValue == false, "Capture unexpectedly enabled DI")
                    if stock.isPositive { try require(values["scan_film"]?.boolValue == true, "Slide film must scan directly") }
                    if let paper = stock.targetPrint { try require(values["print_stock"]?.stringValue == paper, "Lost target paper") }
                    combinations += 1
                } }
            }
            try require(combinations == films.count * MobileMeteringMode.allCases.count * MobileDiffusionFilter.allCases.count, "Incomplete capture recipe coverage")
            checks.append("105 negative/B&W/slide x metering x diffusion round trips with signed EV; target paper, direct scan and app-context size")
            var original: [String: WireValue] = ["film_stock": .string("kodak_portra_400")]
            let unchanged = original
            for id in ["missing-film", "ilford_multigrade_iv_rc"] {
                var rejected = false
                do { try MobileDocument.applyCapturedRecipe(MobileCameraRecipe(filmID: id), to: &original) }
                catch { rejected = true }
                try require(rejected && original == unchanged, "Invalid film must reject without mutating the recipe")
            }
            checks.append("unknown/paper film IDs reject without mutating the recipe")

            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let width = 48, height = 32
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            for y in 0..<height { for x in 0..<width {
                let i = (y * width + x) * 4
                bytes[i] = x < width / 2 ? 220 : 60
                bytes[i + 1] = y < height / 2 ? 170 : 40
                bytes[i + 2] = (x + y) % 7 < 3 ? 150 : 80
            } }
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let provider = CGDataProvider(data: Data(bytes) as CFData)!
            let raw = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: width * 4, space: space,
                              bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                              provider: provider, decode: nil, shouldInterpolate: false, intent: .relativeColorimetric)!
            func write(_ image: CGImage, to url: URL, orientation: Int) throws {
                guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.tiff.identifier as CFString, 1, nil) else { throw MobileFailure.message("Cannot write orientation fixture") }
                CGImageDestinationAddImage(destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw MobileFailure.message("Cannot finish orientation fixture") }
            }
            let engine = MobileEngine()
            let recipe: [String: WireValue] = ["auto_exposure": .bool(false), "grain_active": .bool(false),
                "glare_active": .bool(false), "halation_active": .bool(false), "scene_latitude_active": .bool(false)]
            for orientation in [1, 3, 6, 8] {
                let tagged = folder.appendingPathComponent("tagged-\(orientation).tiff")
                let upright = folder.appendingPathComponent("upright-\(orientation).tiff")
                try write(raw, to: tagged, orientation: orientation)
                // Rotate integer pixels, not a colour-managed CI render: the
                // two fixtures must contain precisely the same RGB samples.
                let targetWidth = [6, 8].contains(orientation) ? height : width
                let targetHeight = [6, 8].contains(orientation) ? width : height
                var rotated = [UInt8](repeating: 0, count: bytes.count)
                for y in 0..<height { for x in 0..<width {
                    let dx: Int, dy: Int
                    switch orientation {
                    case 3: dx = width - 1 - x; dy = height - 1 - y
                    case 6: dx = height - 1 - y; dy = x
                    case 8: dx = y; dy = width - 1 - x
                    default: dx = x; dy = y
                    }
                    for channel in 0..<4 {
                        rotated[(dy * targetWidth + dx) * 4 + channel] = bytes[(y * width + x) * 4 + channel]
                    }
                } }
                let expected = CGImage(width: targetWidth, height: targetHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                    bytesPerRow: targetWidth * 4, space: space,
                    bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                    provider: CGDataProvider(data: Data(rotated) as CFData)!, decode: nil,
                    shouldInterpolate: false, intent: .relativeColorimetric)!
                try write(expected, to: upright, orientation: 1)
                let metadata = MobileImageMetadata.read(tagged)
                try require(abs(metadata.aspect - Double(expected.width) / Double(expected.height)) < 1e-6, "Metadata aspect ignored capture orientation")
                let a = try await engine.render(url: tagged, recipe: recipe, megapixels: 0.01)
                let b = try await engine.render(url: upright, recipe: recipe, megapixels: 0.01)
                try require(a.image.width == expected.width && a.image.height == expected.height, "Portrait capture decoded sideways")
                try require(a.image.width == b.image.width && a.image.height == b.image.height, "Equivalent input dimensions differ")
                let ad = a.image.dataProvider!.data! as Data, bd = b.image.dataProvider!.data! as Data
                try require(ad.count == bd.count, "Equivalent input data sizes differ")
                let difference = ad.withUnsafeBytes { ap in bd.withUnsafeBytes { bp in
                    zip(ap.bindMemory(to: UInt16.self), bp.bindMemory(to: UInt16.self)).map { abs(Int($0) - Int($1)) }.max() ?? 0
                } }
                maximumDifference = max(maximumDifference, difference)
                try require(difference <= 1, "EXIF orientation \(orientation) changed the render by \(difference) counts")
            }
            await engine.close()
            checks.append("actual file reader + native engine: four EXIF orientations, portrait dimensions and representation-invariant rendering")
            try writeReport(report, checks: checks, passed: true, error: nil, difference: maximumDifference)
        } catch {
            try? writeReport(report, checks: checks, passed: false, error: error.localizedDescription, difference: maximumDifference)
        }
    }
    private static func writeReport(_ url: URL, checks: [String], passed: Bool, error: String?, difference: Int) throws {
        var values: [String: Any] = ["passed": passed, "checks": checks, "maxRepresentationDifference16Bit": difference,
            "scope": "synthetic configuration, handoff and tagged-file/native-render checks; no physical camera, sensor rotation, lock-screen host or Duo hinge acceptance"]
        if let error { values["error"] = error }
        try JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]).write(to: url, options: .atomic)
    }
}
#endif
