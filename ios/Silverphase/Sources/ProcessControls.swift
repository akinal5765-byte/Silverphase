import SwiftUI

struct ProcessControls: View {
    @MainActor enum Copy {
        static var method: String { T("Method", "方式", "方式") }
        static var scanExposure: String { T("Scan Exposure · EV", "扫描曝光 · EV", "掃描曝光 · EV") }
        static var scanContrast: String { T("Contrast", "反差", "反差") }
        static var scanTransition: String { T("Highlight Transition", "高光过渡", "高光過渡") }
        static var scanWarmth: String { T("Warmth", "冷暖", "冷暖") }
        static var scanTint: String { T("Tint", "色偏", "色偏") }
        static var edgeFormat: String { T("Format", "画幅", "畫幅") }
        static var edgeRendering: String { T("Edge Rendering", "片边呈现", "片邊呈現") }
        static var edgeGate: String { T("Gate", "片门", "片門") }
        static var edgeHoles: String { T("Sprocket holes", "齿孔", "齒孔") }
        static var edgeCarrier: String { T("Carrier", "片夹", "片夾") }
        static var edgeFrameNumber: String { T("Frame number · 0 = auto", "帧号 · 0 为自动", "幀號 · 0 為自動") }
        static var edgeFog: String { T("Edge fog", "边缘雾化", "邊緣霧化") }
        static var edgeLeaks: String { T("Edge Leaks", "边缘漏光", "邊緣漏光") }
        static var edgeBody: String { T("Change Body", "更换机身", "更換機身") }
        static var edgeAdvance: String { T("Advance Film", "重新过片", "重新過片") }
        static var scannerStrength: String { T("Sharpening Strength · ×", "锐化强度 · 倍率", "銳化強度 · 倍率") }
        static var paperGlareStrength: String { T("Glare Strength", "耀光强度", "耀光強度") }
        static var matchCameraPreview: String { T("Match Camera Preview Brightness", "匹配相机预览亮度", "比對相機預覽亮度") }
        static var basicExposure: String { T("Exposure", "曝光", "曝光") }
        static var basicContrast: String { T("Contrast", "对比度", "對比度") }
        static var basicHighlights: String { T("Highlights", "高光", "高光") }
        static var basicShadows: String { T("Shadows", "阴影", "陰影") }
        static var basicWhites: String { T("Whites", "白色色阶", "白色色階") }
        static var basicBlacks: String { T("Blacks", "黑色色阶", "黑色色階") }
        static var prepExposure: String { T("Prep Exposure · EV", "入片曝光 · EV", "入片曝光 · EV") }
        static var brights: String { T("Brights", "亮部", "亮部") }
        static var darks: String { T("Darks", "暗部", "暗部") }
        static var contrast: String { T("Contrast", "对比度", "對比度") }
        static var lift: String { T("Lift", "低端提升", "低端提升") }
        static var gain: String { T("Gain", "高端增益", "高端增益") }
        static var midtones: String { T("Midtone Detail", "中间调细节", "中間調細節") }
        static var colourBoost: String { T("Colour Boost", "色彩增强", "色彩增強") }
        static var saturation: String { T("Saturation", "饱和度", "飽和度") }
        static var legacyTone: String { T("Legacy Tone", "旧影调", "舊影調") }
        static var whiteBalance: String { T("White Balance", "白平衡", "白平衡") }
        static var colourFilter: String { T("Colour Filter", "光谱滤镜", "光譜濾鏡") }
        static var cameraDiffusion: String { T("Shooting Diffusion", "拍摄柔光", "拍攝柔光") }
        static var filmColour: String { T("Film Colour", "胶片色彩", "膠片色彩") }
        static var metering: String { T("Metering Mode", "测光模式", "測光模式") }
        static var filmExposure: String { T("Film Exposure · EV", "胶片曝光 · EV", "膠片曝光 · EV") }
        static var filmFormat: String { T("Film Format", "胶片规格", "膠片規格") }
        static var grain: String { T("Grain", "颗粒", "顆粒") }
        static var halation: String { T("Film Halation", "胶片光晕", "膠片光暈") }
        static var scatter: String { T("Scatter", "散射", "散射") }
        static var developmentContrast: String { T("Development Contrast", "显影反差", "顯影反差") }
        static var dirEffect: String { T("DIR Effect", "DIR 效应", "DIR 效應") }
        static var paper: String { T("Paper", "相纸", "相紙") }
        static var enlargerExposure: String { T("Enlarger Exposure · EV", "放大曝光 · EV", "放大曝光 · EV") }
        static var paperContrast: String { T("Paper Contrast", "相纸反差", "相紙反差") }
        static var paperGrade: String { T("Paper Grade", "相纸等级", "相紙等級") }
        static var yellow: String { T("Yellow (Y)", "黄滤色（Y）", "黃濾色（Y）") }
        static var magenta: String { T("Magenta (M)", "品红滤色（M）", "品紅濾色（M）") }
        static var printEffects: String { T("Print Effects", "相纸效果", "相紙效果") }
        static var preflash: String { T("Pre-flash", "相纸预闪", "相紙預閃") }
        static var enlargerDiffusion: String { T("Soft-Focus Enlargement", "柔光放大", "柔光放大") }
        static var scannerSharpening: String { T("Scan Sharpening", "扫描锐化", "掃描銳化") }
        static var paperGlare: String { T("Paper Glare", "相纸眩光", "相紙眩光") }
        static var highlightExpansion: String { T("Highlight Expansion", "高光层次展开", "高光層次展開") }
#if SILVERPHASE_FILM_DAMAGE_LAB
        static var filmDamage: String { T("Film Damage", "胶片瑕疵", "膠片瑕疵") }
        static var damageDust: String { T("Dust & Fibres", "灰尘与毛发", "灰塵與毛髮") }
        static var damageCleanliness: String { T("Scan Cleanliness", "扫描洁净度", "掃描潔淨度") }
        static var damageScratches: String { T("Scratches", "划痕", "刮痕") }
        static var damageAdvance: String { T("Film Advance", "过片方向", "過片方向") }
#endif
        static var filmEdge: String { T("Show Film Edge", "显示片边", "顯示片邊") }
        static var dateBack: String { T("Date Back", "日期背", "日期背") }
    }

    @State private var gradeTool = GradeTool.hsl
    @State private var gradeZone = GradeZone.shadows
    @State private var band = MixerBand.red
    @Bindable var document: MobileDocument
    @Environment(MobileOverlays.self) private var overlays
    let stage: MobileStage
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch stage {
            case .camera:
                captureControls
                basicControls
                if usesColour {
                    if (document.value("_placementHighlight")?.doubleValue ?? 0) > 0 ||
                        (document.value("_placementShadow")?.doubleValue ?? 0) > 0 {
                        Button(T("Clear old scene placement", "清除旧场景置位", "清除舊場景置位")) {
                            document.resetKeys(["_placementHighlight", "_placementShadow"])
                        }.buttonStyle(.plain).font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
                    }
                }
                if MobileProcessContract.prepToneKeys.contains(where: { (document.current?.recipe[$0]?.doubleValue ?? 0) != 0 }) {
                    prepControls
                }
                section(Copy.whiteBalance)
                if document.value("_raw")?.boolValue == true {
                    choice(T("White Balance Preset", "白平衡预设", "白平衡預設"), "_whiteBalancePreset", [("asShot", T("As Shot", "拍摄时", "拍攝時")), ("daylight", T("Daylight", "日光", "日光")), ("cloudy", T("Cloudy", "多云", "多雲")), ("shade", T("Shade", "阴影", "陰影")), ("tungsten", T("Tungsten", "钨丝灯", "鎢絲燈")), ("fluorescent", T("Fluorescent", "荧光灯", "螢光燈")), ("custom", T("Custom", "自定", "自定"))])
                    number(T("Temperature · K", "色温 · K", "色溫 · K"), "_temperature", 2000...12000)
                    asShotAxis(T("Temperature as shot", "色温使用拍摄时设置", "色溫使用拍攝時設定"), key: "_temperature")
                    number(T("Tint", "色调", "色調"), "_tint", -150...150)
                    asShotAxis(T("Tint as shot", "色调使用拍摄时设置", "色調使用拍攝時設定"), key: "_tint")
                    Button(document.pickingNeutral ? T("Cancel neutral pick", "取消中性点取样", "取消中性點取樣") : T("Pick neutral", "取中性点", "取中性點"), systemImage: "eyedropper") { document.beginNeutralPick() }
                        .buttonStyle(.plain).font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
                    if document.pickingNeutral { Text(T("Tap a neutral area on the full original", "在完整原图上轻点中性色区域", "在完整原圖上輕點中性色區域")).font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText) }
                    Button(T("Restore as-shot white balance", "恢复拍摄时白平衡", "恢復拍攝時白平衡")) { document.resetKeys(["_temperature", "_tint"]) }
                        .buttonStyle(.plain).font(EditorDesign.parameter).frame(minHeight: 44)
                } else {
                    Text(T("White balance is baked into this file. A RAW capture allows the as-shot temperature and tint to be changed.", "此文件已完成白平衡；RAW 可调整拍摄色温与色调。", "此檔案已完成白平衡；RAW 可調整拍攝色溫與色調。")).font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText).padding(.vertical, 8)
                }
                section(T("Lens & Diffusion", "镜头与柔光", "鏡頭與柔光"))
                if document.value("_lensSupported")?.boolValue == true {
                    Button { document.setDiscrete("_lens", .bool(!(document.value("_lens")?.boolValue ?? false))) } label: {
                        HStack { Text(T("Lens Correction", "镜头校正", "鏡頭校正")).foregroundStyle(MobileStyle.secondaryText); Spacer(); Image(systemName: document.value("_lens")?.boolValue == true ? "checkmark.square.fill" : "square") }.font(EditorDesign.parameter).frame(minHeight: 44)
                    }.buttonStyle(.plain)
                }
                if usesColour {
                    choice(Copy.colourFilter, "camera_filter", [("", T("Off", "关闭", "關閉")), ("w8", T("No. 8 · Yellow", "8号 · 黄", "8號 · 黃")), ("w11", T("No. 11 · Yellow-Green", "11号 · 黄绿", "11號 · 黃綠")), ("w12", T("No. 12 · Deep Yellow", "12号 · 深黄", "12號 · 深黃")), ("w15", T("No. 15 · Deep Yellow", "15号 · 深黄", "15號 · 深黃")), ("w21", T("No. 21 · Orange", "21号 · 橙", "21號 · 橙")), ("w25", T("No. 25 · Red", "25号 · 红", "25號 · 紅")), ("w47", T("No. 47 · Blue", "47号 · 蓝", "47號 · 藍")), ("w58", T("No. 58 · Green", "58号 · 绿", "58號 · 綠"))])
                    diffusion(Copy.cameraDiffusion, prefix: "camera")
                }
            case .film:
                flag(Copy.filmColour, "film_colour_active")
                number(T("Simulation Strength · %", "模拟强度 · %", "模擬強度 · %"), "film_strength", 0...100, fractionDigits: 0)
                    .disabled(diActive || document.value("film_colour_active")?.boolValue == false)
                if !usesColour {
                    Text(T("Grain, halation and film edge still work without a film or paper look.", "不套用胶片或相纸色调，仍可独立使用颗粒、光晕和片边。", "不套用膠片或相紙色調，仍可獨立使用顆粒、光暈和片邊。"))
                        .font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText)
                }
                if usesColour && !filmIsMonochrome { emulsionControls }
                section(T("Physical Film Size", "胶片物理尺寸", "膠片物理尺寸"))
                if document.value("overscan_active")?.boolValue == true {
                    Text(T("Film size follows Film Appearance → Film Edge → Format.", "胶片尺寸跟随「胶片外观 → 片边 → 画幅」。", "膠片尺寸跟隨「膠片外觀 → 片邊 → 畫幅」。"))
                        .font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText)
                } else {
                    choice(Copy.filmFormat, "_filmFrame", MobileProcessContract.frames.map { ($0.id, $0.id == "Custom" ? T("Custom", "自定", "自定") : $0.id) })
                    choice(T("Size Basis", "尺寸基准", "尺寸基準"), "_filmSide", [("short", T("Short", "短边", "短邊")), ("long", T("Long", "长边", "長邊"))])
                    choice(T("Length Unit", "长度单位", "長度單位"), "_sideUnit", [("mm", "mm"), ("cm", "cm"), ("inch", "inch")])
                    sideLength
                        .disabled(document.value("_filmFrame")?.stringValue != "Custom")
                }
                section(T("Grain & Halation", "颗粒与光晕", "顆粒與光暈"))
                flag(Copy.grain, "grain_active")
                Group {
                    number(T("Grain Strength · ×", "颗粒强度 · 倍率", "顆粒強度 · 倍率"), "_grainAmount", 0...2)
                    flag(T("Sub-layers", "分层颗粒", "分層顆粒"), "grain_sublayers_active").disabled(MobileProcessContract.ownGrain(document.value("film_stock")?.stringValue ?? "") != 1)
                    number(T("Grain Size", "颗粒尺度", "顆粒尺度"), "grain_size_scale", 0.5...2)
                    number(T("Grain Softness · ×", "颗粒柔化 · 倍率", "顆粒柔化 · 倍率"), "_grainSoftness", 0...2)
                }.disabled(document.value("grain_active")?.boolValue == false)
                choice(Copy.halation, "_halation", [("profile", T("Follow film", "跟随胶片", "跟隨膠片")), ("none", T("High", "高", "高")), ("weak", T("Medium", "中", "中")), ("strong", T("Low", "低", "低")), ("off", T("Off", "关闭", "關閉"))])
                Group {
                    number(T("Halation Strength", "光晕强度", "光暈強度"), "halation_amount", 0...4)
                    if document.value("film_stock")?.stringValue == "cinestill_800t" {
                        number(T("Highlight Headroom · EV", "高光余量 · EV", "高光餘量 · EV"), "halation_headroom_ev", 0...8)
                            .disabled(document.value("_halation")?.stringValue != "profile" || document.value("halation_amount")?.doubleValue == 0)
                    }
                    number(Copy.scatter, "halation_scatter_amount", 0...1)
                }.disabled(document.value("halation_active")?.boolValue == false)
            case .print:
                if usesColour {
                    if routeOptions.count > 1 {
                        section(T("Imaging Process", "成像工艺", "成像工藝"))
                        choice(T("Method", "方式", "方式"), "_darkroom", routeOptions, identifier: "editor.darkroom.method")
                    } else if let only = routeOptions.first {
                        section(only.1).accessibilityIdentifier("editor.darkroom.fixed")
                    }
                    developmentControls
                    if document.value("_darkroom")?.stringValue == DarkroomRoute.direct.rawValue {
                        Text(positive
                             ? T("Scans the positive directly without paper.", "直接扫描正像，不经相纸。", "直接掃描正像，不經相紙。")
                             : T("Scans the negative without inversion. Any film mask is retained.",
                                 "直接扫描负像，不反转；若有色罩则保留。", "直接掃描負像，不反轉；若有色罩則保留。"))
                            .font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText)
                            .fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                    }
                    if digitalActive {
                        digitalControls
                    } else if !printBypassed {
                        section(T("Exposure & Filtration", "曝光与滤色", "曝光與濾色"))
                        printBrightness
                        number(Copy.paperContrast, "print_contrast", 0.7...1.3)
                        if document.value("print_stock")?.stringValue == "ilford_multigrade_iv_rc" {
                            paperGrades
                        } else {
                            number(Copy.yellow, "y_filter_shift", -50...50)
                            number(Copy.magenta, "m_filter_shift", -50...50)
                        }
                        flag(Copy.printEffects, "_printEffects")
                        number(Copy.preflash, "preflash_exposure", 0...0.05, entryRange: 0...1).disabled(document.value("_printEffects")?.boolValue == false)
                        diffusion(Copy.enlargerDiffusion, prefix: "enlarger")
                        flag(Copy.paperGlare, "glare_active")
                        number(Copy.paperGlareStrength, "glare_amount", 0...4)
                            .disabled(document.value("glare_active")?.boolValue == false)
                        if paper?.supportsHighlightExpansion != false || paper?.isMonochrome == true {
                            flag(Copy.highlightExpansion, "extended_dynamic_range").disabled(paper?.isMonochrome == true)
                        }
                    }
                    if !diActive {
                        section(T("Scan Rendering", "扫描呈现", "掃描呈現"))
                        flag(Copy.scannerSharpening, "_scannerActive")
                        number(Copy.scannerStrength, "_scannerStrength", 0...2)
                            .disabled(document.value("_scannerActive")?.boolValue == false)
                    }
                } else {
                    Text(T("Enable Film Colour and raise simulation strength to use this stage.", "在「胶片」中开启胶片色彩，并将模拟强度调至 0 以上即可使用暗房。", "在「膠片」中開啟膠片色彩，並將模擬強度調至 0 以上即可使用暗房。")).font(EditorDesign.help)
                }
            case .grading:
                GradePicker(tool: $gradeTool)
                gradingControls.disabled(diActive)
            case .filmEdge:
                section(T("Film Edge", "片边", "片邊"))
                let format = document.value("overscan_format")?.stringValue ?? "135"
                let full = format == "135_full_67"
                let central = full && document.value("_fullScan")?.stringValue == "center24"
                let showEdge = document.value("overscan_active")?.boolValue == true
                flag(Copy.filmEdge, "overscan_active")
                let perforated = !format.hasPrefix("120_")
                if showEdge {
                    choice(Copy.edgeFormat, "overscan_format", [("135", "135"), ("135_half", T("135 half-frame", "135 半格", "135 半格")), ("120_645", "645"), ("120_6x6", "6×6"), ("120_6x7", "6×7"), ("120_6x8", "6×8"), ("120_6x9", "6×9"), ("135_full_67", T("135 Full Width 6×7", "135 全宽 6×7", "135 全寬 6×7")), ("135_xpan", "XPan"), ("120_6x12", "6×12"), ("120_6x17", "6×17")])
                    if full {
                        choice(T("Scan Area", "扫描范围", "掃描範圍"), "_fullScan", [("strip", T("Full Strip", "完整片宽", "完整片寬")), ("center24", T("Central 24 mm", "中央 24 mm", "中央 24 mm"))])
                    } else {
                        choice(Copy.edgeRendering, "overscan_mode", [("strip", T("Film strip", "胶片条", "膠片條")), ("filed", T("Filed carrier", "打磨片夹", "打磨片夾"))])
                        choice(Copy.edgeGate, "overscan_gate", [("auto", T("Auto", "自动", "自動")), ("square", T("Square", "方角", "方角")), ("rounded", T("Rounded", "圆角", "圓角")), ("eared", T("Eared", "耳形", "耳形")), ("shouldered", T("Shouldered", "肩形", "肩形")), ("kicked", T("Kicked", "偏角", "偏角"))])
                    }
                    if perforated && !central {
                        choice(Copy.edgeHoles, "overscan_holes", [("white", T("White", "白", "白")), ("black", T("Black", "黑", "黑"))])
                    }
                    if !central {
                        number(Copy.edgeFrameNumber, "overscan_frame_number", 0...99)
                    }
                    number(Copy.edgeFog, "overscan_fog", 0...4)
                    number(T("Edge Leaks", "边缘漏光", "邊緣漏光"), "overscan_leaks", 0...4)
                    if perforated && !central {
                        number(T("Sprocket Wear", "齿孔磨损", "齒孔磨損"), "overscan_perf_wear", 0...1)
                        number(T("Sprocket Rim Light", "齿孔亮边", "齒孔亮邊"), "overscan_perf_rim", 0...2)
                        number(T("Sprocket Halo", "齿孔柔晕", "齒孔柔暈"), "overscan_perf_halo", 0...2)
                        Button(T("Shuffle Sprocket Light", "更换齿孔漏光", "更換齒孔漏光")) { document.setDiscrete("overscan_perf_seed_light", .double(Double(Int.random(in: 1...999999)))) }
                            .disabled((document.value("overscan_perf_rim")?.doubleValue ?? 0) == 0 && (document.value("overscan_perf_halo")?.doubleValue ?? 0) == 0)
                    }
                    if !central && (full || document.value("overscan_mode")?.stringValue != "filed") {
                        choice(Copy.edgeCarrier, "overscan_carrier", [("none", T("None", "无", "無")), ("black", T("Black", "黑色", "黑色")), ("open", T("Open", "透光", "透光"))])
                    }
                    HStack {
                        Button(Copy.edgeBody) { document.setDiscrete("overscan_camera_seed", .double(Double(Int.random(in: 1...999)))) }
                        Spacer()
                        Button(Copy.edgeAdvance) { document.setDiscrete("overscan_frame_seed", .double(Double(Int.random(in: 1...999999)))) }
                    }.font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize).buttonStyle(.borderless)
                }
                dateControls
                section(T("Full-frame Leak", "全片漏光", "全片漏光"))
                flag(T("Enable Leak", "启用全片漏光", "啟用全片漏光"), "_wideEnabled")
                if document.value("_wideEnabled")?.boolValue == true {
                    number(T("Strength", "强度", "強度"), "overscan_wide_light", 0...2)
                    number(T("Leak Angle · °", "漏光方向 · °", "漏光方向 · °"), "overscan_wide_angle", 0...360)
                    number(T("Leak Reach", "漏光侵入范围", "漏光侵入範圍"), "overscan_wide_depth", 0...1)
                    number(T("Leak Softness", "漏光柔化", "漏光柔化"), "overscan_wide_soft", 0...1)
                    Button(T("Shuffle Full-frame Leak", "更换全片漏光", "更換全片漏光")) { document.setDiscrete("overscan_wide_seed", .double(Double(Int.random(in: 1...999999)))) }
                }
#if SILVERPHASE_FILM_DAMAGE_LAB
                filmDamageControls
#endif
            case .geometry:
                section(T("Composition", "构图", "構圖"))
                MobileCropControls(document: document)
            }
        }.disabled(document.current == nil || document.resolved.isEmpty || document.delivering)
    }
#if SILVERPHASE_FILM_DAMAGE_LAB
    private var filmDamageControls: some View {
        let recipe = document.current?.recipe ?? [:]
        let settings = MobileFilmDamageRecipe.settings(recipe)
        let supplied = MobileFilmDamageSource.source(for: settings.effectiveAtlasVersion) != nil
        let frame = document.value("film_stock")?.stringValue.flatMap { StockCatalog.shared.stock($0) }
        let controlsEnabled = supplied && (try? MobileProcessContract.wire(recipe, aspect: 1))
            .map { MobileFilmDamageRecipe.eligible(recipe: recipe, wire: $0, stock: frame) } == true
        return VStack(alignment: .leading, spacing: 0) {
            ToolSectionTitle(title: Copy.filmDamage,
                             status: T("Experimental", "实验", "實驗"))
            Group {
                flag(Copy.damageDust, MobileFilmDamageRecipe.dust)
                    .accessibilityIdentifier("filmDamageDust")
                if settings.dust {
                    choice(Copy.damageCleanliness, MobileFilmDamageRecipe.cleanliness,
                        [("clean", T("Clean", "洁净", "潔淨")), ("standard", T("Standard", "标准", "標準")),
                         ("moreTraces", T("More Traces", "保留更多痕迹", "保留更多痕跡"))], identifier: "filmDamageCleanliness")
                }
                flag(Copy.damageScratches, MobileFilmDamageRecipe.scratches)
                    .accessibilityIdentifier("filmDamageScratches")
                if settings.scratches {
                    choice(Copy.damageAdvance, MobileFilmDamageRecipe.transport,
                        [("automatic", T("Automatic", "自动", "自動")), ("horizontal", T("Horizontal", "横向", "橫向")),
                         ("vertical", T("Vertical", "纵向", "縱向"))], identifier: "filmDamageTransport")
                }
                Button {
                    var next = UInt32.random(in: 1...UInt32.max)
                    while next == settings.seed { next = UInt32.random(in: 1...UInt32.max) }
                    document.setDiscrete(MobileFilmDamageRecipe.seed, .double(Double(next)))
                } label: {
                    Label(T("Regenerate", "重新生成", "重新產生"), systemImage: "arrow.clockwise")
                        .font(EditorDesign.parameter)
                }
                .buttonStyle(.bordered)
                .disabled(!settings.dust && !settings.scratches)
                .frame(maxWidth: .infinity, minHeight: EditorDesign.hitSize, alignment: .trailing)
                .accessibilityIdentifier("filmDamageRegenerate")
            }.disabled(!controlsEnabled)
            if !controlsEnabled {
                Text(supplied
                    ? T("Available for positive images without a film edge.", "只适用于未加片边的正像。", "只適用於未加片邊的正像。")
                    : T("Film damage resources are missing or invalid.", "缺少有效的胶片瑕疵素材。", "缺少有效的膠片瑕疵素材。"))
                    .font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
#endif

    @ViewBuilder private var emulsionControls: some View {
        section(T("Emulsion", "乳剂特性", "乳劑特性"))
        flag(T("DIR Couplers", "DIR 成色剂", "DIR 成色劑"), "dir_couplers_active")
        number(Copy.dirEffect, "dir_couplers_amount", 0...1.4)
            .disabled(document.value("dir_couplers_active")?.boolValue == false)
        Button(T("Reset Emulsion", "重置乳剂特性", "重設乳劑特性")) {
            document.resetKeys(MobileProcessContract.emulsionKeys)
        }.buttonStyle(.plain).font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
    }

    @ViewBuilder private var developmentControls: some View {
        section(T("Development", "显影", "顯影"))
        number(Copy.developmentContrast, "density_curve_gamma", 0.5...1.5)
        Button(T("Reset Development", "重置显影", "重設顯影")) {
            document.resetKeys(MobileProcessContract.developmentKeys)
        }.buttonStyle(.plain).font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
    }

    @ViewBuilder private var captureControls: some View {
        section(T("Metering & Exposure", "测光与曝光", "測光與曝光"))
        choice(Copy.metering, "_meter", meterOptions).disabled(!usesColour)
        if usesColour, let status = document.cameraBrightnessStatus {
            Text(status).font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText)
        }
        number(Copy.basicExposure + " · EV", "basic_exposure_ev", -5...5, fractionDigits: 2)
        if let offset = document.current?.recipe["exposure_compensation_ev"]?.doubleValue, offset != 0 {
            let ev = String(format: "%+.2f EV", offset)
            Text(T("Film exposure offset: \(ev)", "另有胶片曝光补偿 \(ev)", "另有膠片曝光補償 \(ev)"))
                .font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText)
        }
    }

    @ViewBuilder private var dateControls: some View {
        let format = document.value("overscan_format")?.stringValue ?? "135"
        let showEdge = document.value("overscan_active")?.boolValue == true
        let perforated = !format.hasPrefix("120_")
        if MobileFilmGate.supportsDate(format, edge: showEdge) {
            section(Copy.dateBack)
            flag(Copy.dateBack, "date_imprint_active")
            if document.value("date_imprint_active")?.boolValue == true {
                if !showEdge && (document.value("date_imprint_placement")?.stringValue == "rebate" || document.value("date_imprint_style")?.stringValue == "data") {
                    Text(T("Show the film edge to see inter-frame printing.", "开启显示片边才能看到片间打印。", "開啟顯示片邊才能看到片間列印。"))
                        .font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText)
                }
                text(T("Date Text", "日期文字", "日期文字"), "date_imprint_text")
                choice(T("Date Style", "日期样式", "日期樣式"), "date_imprint_style", [("lcd", T("LCD", "数码管", "數碼管")), ("dots", T("Dot matrix", "点阵", "點陣")), ("data", T("Data back", "数据后背", "數據後背"))].filter { showEdge || $0.0 != "data" || document.value("date_imprint_style")?.stringValue == "data" })
                number(T("Date Exposure · EV", "日期曝光 · EV", "日期曝光 · EV"), "date_imprint_ev", -2...8)
                number(T("Date Size", "日期尺寸", "日期尺寸"), "date_imprint_size", 0.4...3)
                if document.value("date_imprint_style")?.stringValue != "data" {
                    choice(T("Date Format", "日期格式", "日期格式"), "_dateOrder", [("japan", T("Y · M · D", "年 · 月 · 日", "年 · 月 · 日")), ("us", T("M · D · Y", "月 · 日 · 年", "月 · 日 · 年"))])
                    if showEdge {
                        flag(T("Also print capture data", "同时打印拍摄数据", "同時列印拍攝數據"), "_dateWithData")
                    }
                    if perforated {
                        if showEdge || document.value("date_imprint_placement")?.stringValue == "rebate" {
                            choice(T("Date Position", "日期位置", "日期位置"), "date_imprint_placement", [("frame", T("In frame", "画面内", "畫面內")), ("rebate", T("Film Edge", "片边", "片邊"))])
                        }
                        if document.value("date_imprint_placement")?.stringValue != "rebate" {
                            choice(T("Date Corner", "日期角落", "日期角落"), "date_imprint_corner", [("br", T("Bottom right", "右下", "右下")), ("bl", T("Bottom left", "左下", "左下")), ("tr", T("Top right", "右上", "右上")), ("tl", T("Top left", "左上", "左上"))])
                            number(T("Horizontal Inset · mm", "水平边距 · mm", "水平邊距 · mm"), "date_imprint_inset_x", 0...30)
                            number(T("Vertical Inset · mm", "垂直边距 · mm", "垂直邊距 · mm"), "date_imprint_inset_y", 0...30)
                        }
                    }
                }
                Text(T("Empty text uses the photo's EXIF capture date, and nothing is printed when there is none. A 120 date needs the rebate, and panoramic formats have no date back.", "未填文字时使用照片的 EXIF 拍摄日期；无拍摄日期时不打印。120 日期需要片边，全景画幅不支持日期背。", "未填文字時使用照片的 EXIF 拍攝日期；無拍攝日期時不列印。120 日期需要片邊，全景畫幅不支援日期背。"))
                    .font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText).fixedSize(horizontal: false, vertical: true).padding(.vertical, 8)
            }
        }
    }

    private var filmIsMonochrome: Bool {
        document.value("film_stock")?.stringValue.flatMap { StockCatalog.shared.stock($0) }?.isMonochrome == true
    }
    @ViewBuilder private var gradingControls: some View {
        switch gradeTool {
        case .hsl: mixerControls
        case .global:
            flag(gradeTool.title, "_globalColourEnabled")
            Group {
                number(GradeControl.vibrance, "grade_vibrance", -100...100, fractionDigits: 0)
                number(MixerAxis.saturation.title, "grade_saturation", -100...100, fractionDigits: 0)
            }.disabled(document.value("_globalColourEnabled")?.boolValue == false)
        case .wheels:
            flag(gradeTool.title, "_wheelsEnabled")
            VStack(spacing: 0) {
                GradeWheel(zone: $gradeZone, value: { document.value($0)?.doubleValue ?? 0 },
                           update: { document.setWheel(gradeZone, hue: $0, saturation: $1) },
                           interaction: document.parameterInteraction, reset: { document.resetKeys(gradeZone.keys) },
                           resetTint: { document.resetKeys(gradeZone.tintKeys) })
                ForEach(MixerAxis.allCases) { axis in
                    let key = gradeZone.key(axis)
                    number(axis.title, key, GradeControl.range(key), fractionDigits: 0)
                }.id(gradeZone)
                number(GradeControl.balance, "grade_balance", -100...100, fractionDigits: 0)
                number(GradeControl.blending, "grade_blending", -100...100, fractionDigits: 0)
            }.disabled(document.value("_wheelsEnabled")?.boolValue == false)
        }
    }

    private var mixerControls: some View {
        VStack(alignment: .leading, spacing: 0) {
            flag(T("HSL Colour Mixer", "HSL 色彩混合器", "HSL 色彩混合器"), "_hslEnabled")
            MixerBandPicker(selection: $band, modified: { colour in
                colour.keys.contains { (document.value($0)?.doubleValue ?? 0) != 0 }
            }, reset: { document.resetKeys(band.keys) })
            ForEach(MixerAxis.allCases) { axis in
                number(axis.title, band.key(axis), -100...100, fractionDigits: 0)
            }
            .id(band)
            .disabled(document.value("_hslEnabled")?.boolValue == false)
        }
    }

    private func section(_ title: String) -> some View {
        ToolSectionTitle(title: title)
    }
    private func diffusion(_ title: String, prefix: String) -> some View {
        Group {
            choice(title, "_" + prefix + "Diffusion", MobileDiffusionFilter.allCases.map { ($0.rawValue, $0.title) })
            Group {
                number(T("Diffusion Strength", "柔光强度", "柔光強度"), prefix + "_diffusion_strength", 0.125...2)
                number(T("Diffusion Spread", "扩散范围", "擴散範圍"), prefix + "_diffusion_range", 0.5...2)
            }.disabled(document.value(prefix + "_diffusion_active")?.boolValue != true)
        }
    }
    private var meterOptions: [(String, String)] {
        let selected = document.value("_meter")?.stringValue ?? "balanced"
        return EditorMeter.options(raw: document.canMatchCameraBrightness, current: selected).map { id in
            switch id {
            case EditorMeter.legacy: return (id, T("Legacy Match", "旧版匹配", "舊版比對"))
            case EditorMeter.original: return (id, T("Match Original", "匹配原图", "比對原圖"))
            case EditorMeter.manual: return (id, T("Manual", "手动", "手動"))
            default: return (id, MobileMeteringMode(rawValue: id)?.title ?? id)
            }
        }
    }

    @ViewBuilder private var basicControls: some View {
        section(T("Basic Tone", "基础影调", "基礎影調"))
        number(Copy.basicContrast, "basic_contrast", -100...100, fractionDigits: 0)
        number(Copy.basicHighlights, "basic_highlights", -100...100, fractionDigits: 0)
        number(Copy.basicShadows, "basic_shadows", -100...100, fractionDigits: 0)
        number(Copy.basicWhites, "basic_whites", -100...100, fractionDigits: 0)
        number(Copy.basicBlacks, "basic_blacks", -100...100, fractionDigits: 0)
        Button(T("Reset Basic Tone", "重置基础影调", "重設基礎影調")) {
            document.resetKeys(MobileProcessContract.basicToneKeys)
        }.buttonStyle(.plain).font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
    }

    private var prepControls: some View {
        let range = MobileProcessContract.cameraToneRange
        return Group {
            section(T("Legacy Prep", "旧版入片调整", "舊版入片調整"))
            number(Copy.brights, "camera_local_tone_brights", range, fractionDigits: 0)
            number(Copy.darks, "camera_local_tone_darks", range, fractionDigits: 0)
            number(Copy.contrast, "camera_prep_contrast", range, fractionDigits: 0)
            number(Copy.lift, "camera_prep_lift", range, fractionDigits: 0)
            number(Copy.gain, "camera_prep_gain", range, fractionDigits: 0)
            section(T("Prep Detail", "入片细节", "入片細節"))
            number(Copy.midtones, "camera_prep_detail", range, fractionDigits: 0)
            section(T("Prep Colour", "入片色彩", "入片色彩"))
            number(Copy.colourBoost, "camera_prep_vibrance", range, fractionDigits: 0)
            number(Copy.saturation, "camera_prep_saturation", range, fractionDigits: 0)
            Button(T("Reset Prep", "重置入片调整", "重設入片調整")) {
                document.resetKeys(MobileProcessContract.prepToneKeys)
            }.buttonStyle(.plain).font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
            if MobileProcessContract.legacyToneKeys.contains(where: { document.current?.recipe[$0] != nil }) {
                section(Copy.legacyTone)
                number(T("Highlights", "高光", "高光"), "camera_tone_highlights", range, fractionDigits: 0)
                number(T("Shadows", "阴影", "陰影"), "camera_tone_shadows", range, fractionDigits: 0)
                number(T("Whites", "白色色阶", "白色色階"), "camera_tone_whites", range, fractionDigits: 0)
                number(T("Blacks", "黑色色阶", "黑色色階"), "camera_tone_blacks", range, fractionDigits: 0)
                Button(T("Reset Legacy Tone", "重置旧影调", "重設舊影調")) {
                    document.resetKeys(MobileProcessContract.legacyToneKeys)
                }.buttonStyle(.plain).font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
            }
        }
    }

    private var usesColour: Bool { MobileProcessContract.rendersFilmColour(document.current?.recipe ?? [:]) }
    private var positive: Bool { document.value("film_stock")?.stringValue.flatMap { StockCatalog.shared.stock($0) }?.isPositive == true }
    private var diActive: Bool { usesColour && document.darkroomRoute == .cineon }
    private var digitalActive: Bool { document.darkroomRoute == .digital }
    private var routeOptions: [(String, String)] {
        let route = document.darkroomRoute
        return route.choices(positive: positive).map { mode in
            switch mode {
            case .paper: (mode.rawValue, T("Optical Print", "光学印放", "光學印放"))
            case .digital: (mode.rawValue, T("Digital Scan (Beta)", "数字冲扫（实验）", "數位沖掃（實驗）"))
            case .direct: (mode.rawValue, positive
                ? T("Reversal Scan", "反转片直扫", "反轉片直掃")
                : T("Direct Film Scan", "胶片直扫", "膠片直掃"))
            case .cineon: (mode.rawValue, T("Legacy Cineon", "旧版 Cineon", "舊版 Cineon"))
            }
        }
    }
    @ViewBuilder private var digitalControls: some View {
        number(Copy.scanExposure, "scan_exposure_ev", -3...3)
        number(Copy.scanContrast, "scan_contrast", -50...50, fractionDigits: 0)
        number(Copy.scanTransition, "scan_softness", -100...100, fractionDigits: 0)
        if !filmIsMonochrome {
            number(Copy.scanWarmth, "scan_warmth", -100...100, fractionDigits: 0)
            number(Copy.scanTint, "scan_tint", -100...100, fractionDigits: 0)
            Text(T("Negative shifts toward green; positive shifts toward magenta.",
                   "负值偏绿，正值偏品红。", "負值偏綠，正值偏洋紅。"))
                .font(EditorDesign.help).foregroundStyle(MobileStyle.secondaryText)
                .fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
        }
    }
    private var printBypassed: Bool { !document.darkroomRoute.usesPaper }
    private var paper: Stock? { document.value("print_stock")?.stringValue.flatMap { StockCatalog.shared.stock($0) } }
    private var sideLength: some View {
        let unit = document.value("_sideUnit")?.stringValue ?? "mm"
        let factor = unit == "inch" ? 25.4 : unit == "cm" ? 10.0 : 1.0
        return RulerParameterRow(title: T("Reference Size · ", "基准尺寸 · ", "基準尺寸 · ") + unit, value: Binding(get: { (document.value("_sideLengthMM")?.doubleValue ?? 24) / factor }, set: { document.set("_sideLengthMM", .double($0 * factor)) }), range: (4 / factor)...(200 / factor), defaultValue: (document.defaultNumber("_sideLengthMM") ?? 24) / factor, fractionDigits: unit == "inch" ? 3 : 1, onInteraction: document.parameterInteraction, onReset: { document.resetKeys(["_sideLengthMM"]) })
    }
    private func asShotAxis(_ title: String, key: String) -> some View {
        Button { document.resetKeys([key]) } label: {
            HStack { Text(title); Spacer(); Image(systemName: document.current?.recipe[key] == nil ? "checkmark.square.fill" : "square") }
                .font(EditorDesign.parameter).foregroundStyle(MobileStyle.secondaryText).frame(minHeight: EditorDesign.hitSize)
        }.buttonStyle(.plain)
    }
    private var printBrightness: some View {
        RulerParameterRow(title: Copy.enlargerExposure, value: Binding(get: { document.value("_printBrightnessStops")?.doubleValue ?? 0 }, set: { document.set("_printBrightnessStops", .double($0)) }), range: -3...3, defaultValue: 0, step: 0.25, onInteraction: document.parameterInteraction, onReset: { document.resetKeys(["_printBrightnessStops", "print_exposure"]) })
    }
    private var paperGrades: some View {
        Menu {
            Picker(Copy.paperGrade, selection: Binding(get: { document.value("_paperGrade")?.stringValue ?? "2" }, set: applyPaperGrade)) {
                ForEach(["00", "0", "1", "2", "3", "4", "5"], id: \.self) { Text($0).tag($0) }
            }
        } label: {
            HStack { Text(Copy.paperGrade).foregroundStyle(MobileStyle.secondaryText); Spacer(); Text(document.value("_paperGrade")?.stringValue ?? "2").font(EditorDesign.selectedValue).monospacedDigit(); Image(systemName: "chevron.up.chevron.down") }.font(EditorDesign.parameter).frame(minHeight: EditorDesign.hitSize)
        }.tint(.primary)
    }
    private func applyPaperGrade(_ grade: String) {
        document.setDiscrete("_paperGrade", .string(grade))
    }
    @ViewBuilder private func text(_ title: String, _ key: String) -> some View {
        if let value = document.value(key)?.stringValue {
            HStack { Text(title).foregroundStyle(MobileStyle.secondaryText); TextField(title, text: Binding(get: { document.value(key)?.stringValue ?? value }, set: { document.setDiscrete(key, .string($0)) })).textFieldStyle(.plain).font(EditorDesign.selectedValue).multilineTextAlignment(.trailing) }
                .font(EditorDesign.parameter).frame(minHeight: 44)
        }
    }
    @ViewBuilder private func number(_ title: String, _ key: String, _ range: ClosedRange<Double>, entryRange: ClosedRange<Double>? = nil, fractionDigits: Int? = nil) -> some View {
        if let value = document.value(key)?.doubleValue {
            let baseline = document.defaultNumber(key) ?? range.lowerBound
            let rulerRange = min(range.lowerBound, baseline)...max(range.upperBound, baseline)
            RulerParameterRow(title: title, value: Binding(get: { document.value(key)?.doubleValue ?? value }, set: { document.set(key, .double($0)) }), range: rulerRange, defaultValue: baseline, fractionDigits: fractionDigits ?? (key == "_temperature" || key == "overscan_frame_number" ? 0 : key == "preflash_exposure" ? 3 : 2), entryRange: entryRange, step: MobileProcessContract.steps[key], scalesToWidth: stage == .grading, onInteraction: document.parameterInteraction, onReset: { document.resetKeys([key]) })
        }
    }
    @ViewBuilder private func flag(_ title: String, _ key: String) -> some View {
        if let value = document.value(key)?.boolValue {
            Button { document.setDiscrete(key, .bool(!value)) } label: {
                HStack {
                    Text(title).font(EditorDesign.parameter).foregroundStyle(MobileStyle.secondaryText)
                    Spacer()
                    ZStack {
                        RoundedRectangle(cornerRadius: 3).strokeBorder(value ? MobileStyle.accent : .white.opacity(0.3), lineWidth: 1)
                        if value { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)).foregroundStyle(MobileStyle.accent) }
                    }.frame(width: 14, height: 14)
                }.frame(height: MobileStyle.row).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel(title).accessibilityValue(value ? T("On", "已开启", "已開啟") : T("Off", "已关闭", "已關閉"))
        }
    }
    @ViewBuilder private func choice(_ title: String, _ key: String, _ options: [(String, String)], identifier: String? = nil) -> some View {
        if let value = document.value(key)?.stringValue {
            HStack(spacing: 8) {
                Text(title).font(EditorDesign.parameter).foregroundStyle(MobileStyle.secondaryText)
                    .frame(width: EditorDesign.labelWidth, alignment: .leading)
                Menu {
                    Picker(title, selection: Binding(get: { document.value(key)?.stringValue ?? value }, set: { document.setDiscrete(key, .string($0)) })) {
                        ForEach(options, id: \.0) { option in Text(option.1).tag(option.0) }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(options.first { $0.0 == value }?.1 ?? value)
                            .font(EditorDesign.selectedValue).fixedSize(horizontal: false, vertical: true)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .medium))
                    }.font(EditorDesign.parameter).frame(maxWidth: .infinity, minHeight: EditorDesign.hitSize)
                }.accessibilityLabel(title).accessibilityValue(options.first { $0.0 == value }?.1 ?? value)
                    .modifier(ProcessChoiceIdentifier(identifier: identifier)).tint(.primary)
            }.frame(minHeight: EditorDesign.hitSize)
        }
    }
}

private struct ProcessChoiceIdentifier: ViewModifier {
    let identifier: String?
    func body(content: Content) -> some View {
        if let identifier { content.accessibilityIdentifier(identifier) }
        else { content }
    }
}
