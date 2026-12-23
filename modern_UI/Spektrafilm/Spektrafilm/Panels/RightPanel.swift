//  RightPanel.swift — parameters: one selected stage in Modern, the whole
//  process chain in Traditional.
//
//  The counterpart of `LeftPanel`, and the division is Lightroom Classic's:
//  the left rail holds the two catalogues (choose a film, choose a paper), and
//  this one holds every number that decides what the photograph looks like.
//  UI-SPEC §1.4.
//
//  **Why the split.** Swapping a film stock and nudging a halation slider are
//  two different acts — one replaces a recipe, the other edits it — and a
//  single rail holding both is where "the buttons have no logic" came from.
//  The stock lists went left; the sliders came here.
//
//  The toolbar selects one physical stage at a time, in pipeline order:
//  capture, film, darkroom and film appearance. Geometry groups
//  crop and (when enabled) masks outside that chain. This changes navigation,
//  not the parameter bindings or the engine.
//
//  **The section keys are not the left rail's.** `PanelSection` persists
//  whether a section is open under a key, and the two rails have one section
//  each called "Film": `filmList` / `printList` on the left, `film` / `print`
//  here, so folding one does not fold the other.

import SwiftUI

enum InspectorStage: String, CaseIterable, Identifiable {
    case camera, film, print, grading, filmEdge, geometry

    var id: String { rawValue }

    @MainActor var title: String {
        switch self {
        case .camera: T("Capture", "拍摄", "拍攝")
        case .film: L(.sectionFilm)
        case .print: T("Darkroom", "暗房", "暗房")
        case .grading: T("Grading", "调色", "調色")
        case .filmEdge: T("Film Appearance", "胶片外观", "膠片外觀")
        case .geometry: T("Crop", "构图", "構圖")
        }
    }

    var symbol: String {
        switch self {
        case .camera: "camera"
        case .film: "film"
        case .print: "flask"
        case .grading: "slider.horizontal.3"
        case .filmEdge: "photo.artframe"
        case .geometry: "crop"
        }
    }
}

struct RightPanel: View {
    @Bindable var session: Session
    /// Stage identity stays pinned; its operation blocks scroll below.
    var body: some View {
        VStack(spacing: 0) {
            // Keep the stage title visible while its content blocks scroll.
            StageHeader(title: session.inspectorStage.title) { EmptyView() }
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    switch session.inspectorStage {
                    case .camera:
                        FilmSection(session: session, part: .capture)
                        if session.halfFramePair != nil { LatitudeSection(session: session).disabled(!session.params.rendersFilmColour) }
                        if session.halfFramePair != nil { HalfFramePairSection(session: session) }
                        CameraSection(session: session)
                    case .film: FilmSection(session: session, part: .params)
                    case .print:
                        if session.params.rendersFilmColour {
                            PrintProfileSection(session: session, part: .params)
                        } else {
                            Text(T("Enable Film Colour and raise simulation strength to use this stage.", "在「胶片」中开启胶片色彩，并将模拟强度调至 0 以上即可使用暗房。", "在「膠片」中開啟膠片色彩，並將模擬強度調至 0 以上即可使用暗房。"))
                                .font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    case .grading: ColourMixerSection(session: session)
                    case .filmEdge: FilmEdgeSection(session: session)
                    case .geometry:
                        if session.halfFramePair == nil { CropSection(session: session) } else { HalfFramePairSection(session: session) }
                        if FeatureFlags.masks {
                            Hairline()
                            MasksSection(session: session)
                        }
                    }
                }
                .id(session.inspectorStage.rawValue)
                .padding(.horizontal, Theme.Metric.modernContentInset)
                .padding(.vertical, Theme.Metric.modernPanelVerticalInset)
            }
        }
        .environment(\.rulerInteraction, { session.parameterInteraction($0) })
        .disabled(session.batchExporting)
        .frame(maxHeight: .infinity)
        .modifier(EditorChromeSurface())
    }
}
