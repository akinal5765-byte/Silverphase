import SwiftUI

struct FilmEdgeSection: View {
    @MainActor enum Copy {
        static var edge: String { T("Film Edge", "显示片边", "顯示片邊") }
        static var dateBack: String { T("Date Back", "日期背", "日期背") }
    }

    @Bindable var session: Session
    private func edge<V>(_ path: WritableKeyPath<FilmEdgeSettings, V>) -> Binding<V> {
        Binding(get: { session.params.filmEdge[keyPath: path] }, set: {
            var p = session.params; p.filmEdge[keyPath: path] = $0; session.params = p
        })
    }
    private func date<V>(_ path: WritableKeyPath<DateBackSettings, V>) -> Binding<V> {
        Binding(get: { session.params.dateBack[keyPath: path] }, set: {
            var p = session.params; p.dateBack[keyPath: path] = $0; session.params = p
        })
    }
    private func gateTitle(_ gate: FilmEdgeGate) -> String {
        switch gate {
        case .auto: T("Auto", "自动", "自動")
        case .square: T("Square", "直角", "直角")
        case .rounded: T("Rounded", "圆角", "圓角")
        case .eared: T("Eared", "耳形", "耳形")
        case .shouldered: T("Shouldered", "肩形", "肩形")
        case .kicked: T("Kicked", "斜角", "斜角")
        }
    }
    private func cornerTitle(_ corner: DateBackCorner) -> String {
        switch corner {
        case .br: T("Bottom Right", "右下", "右下")
        case .bl: T("Bottom Left", "左下", "左下")
        case .tr: T("Top Right", "右上", "右上")
        case .tl: T("Top Left", "左上", "左上")
        }
    }
    @ViewBuilder private var dateControls: some View {
        let settings = session.params.filmEdge
        let format = settings.format
        if format.group == .film135 || (settings.effective && format.group == .film120) {
            PanelSection(Copy.dateBack, key: "dateBack") {
                RailRows {
                    ToggleRow(label: T("Date Back", "日期背", "日期背"), isOn: date(\.active))
                    if session.params.dateBack.active {
                        if !settings.effective && (session.params.dateBack.placement != .frame || session.params.dateBack.face == .data) {
                            Text(T("Show the film edge to see inter-frame printing.", "开启显示片边才能看到片间打印。", "開啟顯示片邊才能看到片間列印。"))
                        }
                        PillMenu(label: T("Face", "字形", "字形"), options: DateBackFace.allCases.filter { settings.effective || $0 != .data || session.params.dateBack.face == .data }, title: { $0 == .lcd ? "LCD" : $0 == .dots ? T("Dot Matrix", "点阵", "點陣") : T("Shooting Data", "拍摄数据", "拍攝數據") }, selection: date(\.face))
                        if session.params.dateBack.face != .data {
                            PillMenu(label: T("Order", "日期格式", "日期格式"), options: DateBackOrder.allCases, title: { $0 == .japan ? T("Year · Month · Day", "年 · 月 · 日", "年 · 月 · 日") : T("Month · Day · Year", "月 · 日 · 年", "月 · 日 · 年") }, selection: date(\.order))
                            if format.isPerforated && (settings.effective || session.params.dateBack.placement != .frame) {
                                PillMenu(label: T("Placement", "位置", "位置"), options: DateBackPlacement.allCases, title: { $0 == .frame ? T("In Frame", "画面内", "畫面內") : T("Rebate", "片边", "片邊") }, selection: date(\.placement))
                            }
                            if format.isPerforated && session.params.dateBack.placement == .frame {
                                PillMenu(label: T("Corner", "角落", "角落"), options: DateBackCorner.allCases, title: { cornerTitle($0) }, selection: date(\.corner))
                                ScrubSlider(label: T("Horizontal", "水平边距", "水平邊距"), value: date(\.insetXMM), range: 0...30, zero: 3)
                                ScrubSlider(label: T("Vertical", "垂直边距", "垂直邊距"), value: date(\.insetYMM), range: 0...30, zero: 2.4)
                            }
                            if settings.effective {
                                ToggleRow(label: T("Shooting Data", "拍摄数据", "拍攝數據"), isOn: date(\.withData))
                            }
                        }
                        TextField(T("EXIF date, or custom text", "EXIF 日期或自定义文字", "EXIF 日期或自訂文字"), text: Binding(get: { session.params.dateBack.customText ?? "" }, set: { var p = session.params; p.dateBack.customText = $0.isEmpty ? nil : $0; session.params = p }))
                        ScrubSlider(label: T("Exposure", "曝光", "曝光"), value: date(\.brightnessEV), range: -2...8, zero: 3.5)
                        ScrubSlider(label: T("Size", "尺寸", "尺寸"), value: date(\.size), range: 0.4...3, zero: 1)
                    }
                }
                .help(T("120 dates require a visible film margin. Panoramic formats have no date back. An absent EXIF date prints nothing.", "120 日期印在片边，需要打开片边；全景画幅不支持日期背。没有 EXIF 日期时不虚构日期。", "120 日期印在片邊，需要開啟片邊；全景畫幅不支援日期背。沒有 EXIF 日期時不虛構日期。"))
            }
        }
    }

    var body: some View {
        let settings = session.params.filmEdge
        let format = settings.format
        PanelSection(T("Film Edge", "片边", "片邊"), key: "filmEdge") {
            RailRows {
                ToggleRow(label: Copy.edge, isOn: edge(\.active))
                if settings.effective {
                    PillMenu(label: T("Format", "画幅", "畫幅"), options: FilmEdgeFormat.allCases,
                             title: { $0 == .f135Half ? T("135 · Half-frame", "135 · 半格", "135 · 半格") : $0 == .fullWidth ? T("135 · Full Width 6×7", "135 · 全宽 6×7", "135 · 全寬 6×7") : $0 == .xpan ? "135 · XPan" : $0.rawValue.replacingOccurrences(of: "120_", with: "120 · ") }, selection: edge(\.format))
                        .disabled(session.halfFramePair != nil)
                    if format == .fullWidth {
                        PillMenu(label: T("Scan Area", "扫描范围", "掃描範圍"), options: [false, true],
                                 title: { $0 ? T("Central 24 mm", "中央 24 mm", "中央 24 mm") : T("Full Strip", "完整片宽", "完整片寬") },
                                 selection: edge(\.centerScan))
                    } else {
                        PillMenu(label: T("View", "范围", "範圍"), options: FilmEdgeView.allCases,
                                 title: { $0 == .strip ? T("Full Strip", "完整片宽", "完整片寬") : T("Filed Gate", "画框边缘", "畫框邊緣") }, selection: edge(\.view))
                        PillMenu(label: T("Gate", "画框", "畫框"), options: FilmEdgeGate.allCases,
                                 title: { gateTitle($0) }, selection: edge(\.gate))
                    }
                    if format.isPerforated && !settings.central {
                        PillMenu(label: T("Holes", "齿孔", "齒孔"), options: FilmEdgeHoles.allCases,
                                 title: { $0 == .white ? T("Scan Light", "扫描光源", "掃描光源") : T("Black", "黑色背板", "黑色背板") }, selection: edge(\.holes))
                    }
                    if settings.showsCarrier {
                        PillMenu(label: T("Carrier", "片夹", "片夾"), options: ["none", "black", "open"],
                                 title: { $0 == "none" ? T("None", "无", "無") : $0 == "black" ? T("Black", "黑色", "黑色") : T("Open", "透光", "透光") }, selection: edge(\.carrier))
                    }
                    if !settings.central {
                        ScrubSlider(label: T("Frame", "帧号", "幀號"), value: Binding(get: { Double(session.params.filmEdge.frameNumber) }, set: { var p = session.params; p.filmEdge.frameNumber = Int($0); session.params = p }), range: 0...99, snap: 1, format: { $0 == 0 ? T("Auto", "自动", "自動") : String(Int($0)) }, resolution: 1)
                        TextField(T("Edge Label", "片边文字", "片邊文字"), text: Binding(
                            get: { session.params.filmEdge.customLabel ?? "" },
                            set: { value in
                                let label = FilmEdgeSettings.editableLabel(value)
                                var p = session.params
                                p.filmEdge.customLabel = label.isEmpty ? nil : label
                                session.params = p
                            }),
                            prompt: Text(T("Automatic", "自动", "自動")))
                            .disabled(!session.params.filmEdge.effective)
                            .help(T("Up to 10 characters: A–Z, digits, spaces, + - . /. Clear to restore the stock name.",
                                    "最多 10 个字符：A–Z、数字、空格和 + - . /。清空后恢复胶片名称。",
                                    "最多 10 個字元：A–Z、數字、空格和 + - . /。清空後恢復底片名稱。"))
                    }
                    ScrubSlider(label: T("Edge Fog", "边缘灰雾", "邊緣灰霧"), value: edge(\.fog), range: 0...4, zero: 1)
                    ScrubSlider(label: T("Edge Leaks", "边缘漏光", "邊緣漏光"), value: edge(\.leaks), range: 0...4)
                    if format.isPerforated && !settings.central {
                        ScrubSlider(label: T("Sprocket Wear", "齿孔磨损", "齒孔磨損"), value: edge(\.perfWear), range: 0...1, zero: 0)
                        ScrubSlider(label: T("Sprocket Rim Light", "齿孔亮边", "齒孔亮邊"), value: edge(\.perfRim), range: 0...2, zero: 0)
                        ScrubSlider(label: T("Sprocket Halo", "齿孔柔晕", "齒孔柔暈"), value: edge(\.perfHalo), range: 0...2, zero: 0)
                        Button(T("Shuffle Sprocket Light", "更换齿孔漏光", "更換齒孔漏光")) { var p = session.params; p.filmEdge.perfSeed = Double.random(in: 1...999999).rounded(); session.params = p }
                            .disabled(settings.perfRim == 0 && settings.perfHalo == 0)
                    }
                    HStack {
                        Button(T("Another Body", "更换机身", "更換機身")) { var p = session.params; p.filmEdge.cameraSeed = Int.random(in: 1...999); session.params = p }
                        Button(T("Advance Film", "重新过片", "重新過片")) { var p = session.params; p.filmEdge.frameSeed = Int.random(in: 1...999999); session.params = p }
                    }.buttonStyle(.borderless)
                }
            }
            .help(T("The format sets the frame and film scale without changing metering.", "画幅决定取景范围和胶片尺寸，不改变测光。", "畫幅決定取景範圍和膠片尺寸，不改變測光。"))
        }
        dateControls
        PanelSection(T("Full-frame Leak", "全片漏光", "全片漏光"), key: "wideLeak") {
            RailRows {
                ToggleRow(label: T("Enable Leak", "启用全片漏光", "啟用全片漏光"), isOn: edge(\.wideEnabled))
                if session.params.filmEdge.wideEnabled {
                    ScrubSlider(label: T("Strength", "强度", "強度"), value: edge(\.wideLight), range: 0...2, zero: 0.7)
                    ScrubSlider(label: T("Leak Angle · °", "漏光方向 · °", "漏光方向 · °"), value: edge(\.wideAngle), range: 0...360, zero: 0)
                    ScrubSlider(label: T("Leak Reach", "漏光侵入范围", "漏光侵入範圍"), value: edge(\.wideDepth), range: 0...1, zero: 0.65)
                    ScrubSlider(label: T("Leak Softness", "漏光柔化", "漏光柔化"), value: edge(\.wideSoft), range: 0...1, zero: 0.5)
                    Button(T("Shuffle Full-frame Leak", "更换全片漏光", "更換全片漏光")) { var p = session.params; p.filmEdge.wideSeed = Double.random(in: 1...999999).rounded(); session.params = p }
                }
            }
        }
#if SILVERPHASE_FILM_DAMAGE_LAB
        FilmDamageSection(session: session)
#endif
        HalfFramePairSection(session: session)
    }
}
