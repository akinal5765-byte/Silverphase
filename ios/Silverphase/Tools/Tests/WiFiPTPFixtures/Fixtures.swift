import Foundation

func data<T: FixedWidthInteger>(_ value: T) -> Data {
    var v = value.littleEndian
    return withUnsafeBytes(of: &v) { Data($0) }
}
func packet(_ op: UInt32, _ b: Data) -> Data { data(UInt32(8+b.count))+data(op)+b }
func result(_ id: UInt32, _ status: UInt16 = 0x2001) -> Data { packet(7, data(status)+data(id)) }
func transfer(_ id: UInt32, _ b: Data) -> Data {
    packet(9,data(id)+data(UInt64(b.count))) +
    packet(10,data(id)+b.prefix(1)) +
    packet(12,data(id)+b.dropFirst()) + result(id)
}
func array(_ values: UInt32...) -> Data { data(UInt32(values.count))+values.reduce(Data()) { $0+data($1) } }
func info(_ name: String, bytes: UInt32 = 10, kind: UInt16 = 0xB101) -> Data {
    var d = Data(repeating: 0, count: 52)
    d.replaceSubrange(4..<6, with: data(kind))
    d.replaceSubrange(8..<12, with: data(bytes))
    d.append(UInt8(name.utf16.count+1))
    for c in name.utf16 { d+=data(c) }
    d+=data(UInt16(0))
    return d
}
func check(_ cond: Bool, _ msg: String) { precondition(cond,msg) }
@MainActor func fails(_ f: () async throws -> Void) async {
    do { try await f(); preconditionFailure("expected error") } catch {}
}
func sonyCapabilities() -> Data {
    let operations: [UInt16] = [0x9201, 0x9202, 0x9210, 0x9216, 0x923a, 0x923b, 0x923c, 0x923d, 0x923e]
    var result = Data(repeating: 0, count: 11)
    result += data(UInt32(operations.count))
    for op in operations { result += data(op) }
    return result
}
func sonyList(identity: UInt8 = 1, slot: UInt32 = 1, size: UInt64 = 4, localCreated: UInt64 = 10, width: UInt32 = 9504, height: UInt32 = 6336, directName: String = "A.HIF", directKind: UInt32 = 0xb110) -> Data {
    var result = Data(repeating: 0, count: 12)
    result += Data(repeating: identity, count: 128)
    result += data(slot)
    result += data(UInt32(1)) // record count
    result += data(UInt32(0))
    result += data(UInt32(42))
    result += Data(repeating: 0, count: 20)
    result += data(UInt64(10)) + data(UInt64(11)) + data(localCreated)
    result += data(UInt64(0)) + data(UInt32(4)) + data(UInt32(1)) + data(UInt32(0)) + data(UInt32(0))
    result += data(UInt32(2))
    for (id, n, format): (UInt16, String, UInt32) in [(1, "DCIM/A.ARW", 0xb101), (2, "DCIM/" + directName, directKind)] {
        let path = Data(n.utf8)
        result += data(id) + data(UInt16(0)) + data(UInt32(path.count)) + path
        result += data(format) + data(size) + Data(repeating: 0, count: 32)
        result += data(UInt32(id == 1 ? 1 : 0))
        if id == 1 { result += data(width) + data(height) }
        result += Data(repeating: 0, count: 8)
    }
    return result
}
func sonyHandshake(version: String = "4.0") -> Data {
    let did = Data("<x:X_ServerVersion>\(version)</x:X_ServerVersion>".utf8)
    let vendor = packet(7, data(UInt16(0x2001)) + data(UInt32(6)) + data(UInt32(310)))
    return transfer(0, sonyCapabilities()) + transfer(1, Data("dd".utf8)) + transfer(2, did)
        + result(3) + transfer(4, Data([1])) + transfer(5, Data([2])) + vendor
        + transfer(7, Data([3])) + transfer(8, Data([4]))
}
@main struct Fixtures {
    static func main() async throws {
        for ip in ["10.15.0.7"," 172.16.1.1 ","172.31.255.255","192.168.1.8","169.254.2.3"] {
            _ = try MobileTetherWiFiSession.privateIPv4(ip)
        }
        for ip in ["8.8.8.8","0.0.0.0","127.0.0.1","224.0.0.1","172.32.0.1","192.169.1.1","host","localhost","10.2.1.1:15740","10.0.0/8"] {
            await fails { _ = try MobileTetherWiFiSession.privateIPv4(ip) }
        }
        let invalidSize = try MobileSonyCardCatalog.parse(sonyList(width: .max), localTime: false)
        check(invalidSize.entries[0].pixelWidth == 0 && invalidSize.entries[0].pixelHeight == 0,
              "Unusable optional size leaves the rest of the catalogue intact")
        let declared = sonyList()
        let geometry = data(UInt32(9504)) + data(UInt32(6336))
        let cut = declared.range(of: geometry)!.lowerBound + 6
        await fails { _ = try MobileSonyCardCatalog.parse(Data(declared.prefix(cut)), localTime: false) }
        let folder = info("DCIM.JPG",kind:0x3001)
        let leaf = info("测试.ARW",bytes:4)
        let bad = info("../test.ARW")
        let movie = info("test.MOV")
        let s=MobileTetherWiFiSession.fixture(
            transfer(0,array(7,8))+transfer(1,array(11,12,13))+transfer(2,folder)+transfer(3,bad)+transfer(4,movie)+transfer(5,array(14,14))+transfer(6,leaf)
        )
        let first = try await s.nextPage()
        check(first.count == 1 && first[0].id == 14 && first[0].name == "测试.ARW","filtered page")
        let eof = try await s.nextPage()
        check(eof.isEmpty,"EOF")
        let ops=await s.fixtureCommands()
        check(ops == [0x1004,0x1007,0x1008,0x1008,0x1008,0x1007,0x1008],"read allowlist")
        let quiet = MobileTetherWiFiSession.fixture(result(0))
        await quiet.fixtureMarkOpen()
        await quiet.close()
        let closedOps = await quiet.fixtureCommands()
        check(closedOps == [0x1003], "quiet session closes without data phase")
        await fails { _ = try await quiet.nextPage() }
        let raw = Data([0x49,0x49,0x2a,0])
        let selected=first[0]
        let thumb=Data([0xff,0xd8,0xff])
        let dataSession=MobileTetherWiFiSession.fixture(transfer(0,thumb)+transfer(1,leaf)+transfer(2,raw))
        let returned=try await dataSession.thumbnail(selected)
        check(returned==thumb,"thumb bytes")
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        defer { try? FileManager.default.removeItem(at:dir) }
        let out=dir.appendingPathComponent(selected.name)
        _ = try await dataSession.download(selected,to:out)
        let exported=try Data(contentsOf:out)
        check(exported==raw,"raw bytes")
        let cases = [transfer(0,leaf)+transfer(1,Data("JPEG".utf8)),
                     transfer(0,leaf)+transfer(1,Data(raw.prefix(3))),
                     transfer(0,leaf)+transfer(3,raw),
                     transfer(0,leaf)+packet(9,data(UInt32(1))+data(UInt64(9999))),
                     transfer(0,leaf)+packet(9,data(UInt32(1))+data(UInt64(4)))+result(1),
                     transfer(0,info("CHANGED.ARW",bytes:4))]
        for c in cases {
            let target=dir.appendingPathComponent("failed.ARW")
            let ss=MobileTetherWiFiSession.fixture(c)
            await fails { _ = try await ss.download(selected,to:target) }
            let files=try FileManager.default.contentsOfDirectory(atPath:dir.path)
            check(files==[selected.name],"no staged bytes after failed request")
        }
        let recover=MobileTetherWiFiSession.fixture(result(0,0x2005)+transfer(1,thumb))
        await fails { _ = try await recover.thumbnail(selected) }
        let retry = try await recover.thumbnail(selected)
        check(retry == thumb,"completed rejected response doesn't poison connection")
        let idx = data(UInt32(1)) + data(UInt64(0))
        let sony = MobileTetherWiFiSession.fixture(sonyHandshake() + transfer(9, idx) +
                         transfer(10, sonyList()) + transfer(11, thumb) + transfer(12, sonyList()) + transfer(13, raw) + result(14))
        try await sony.fixtureInitializeSony()
        let page = try await sony.nextPage()
        check(page.map(\.name) == ["A.ARW"] && page[0].id > UInt32.max, "Sony 64-bit catalogue")
        check(page[0].pixelWidth == 9504 && page[0].pixelHeight == 6336 && page[0].companion?.pixelWidth == 0, "Optional still geometry stays aligned with the next file")
        check(page[0].cameraRatingRaw == 4 && page[0].cameraProtectRaw == 1, "Sony candidate rating/protection offsets")
        let dateBucket: UInt64 = 172_800_000
        let byDate = MobileTetherWiFiSession.fixture(sonyHandshake() + transfer(9, sonyList(localCreated: dateBucket + 5000)))
        try await byDate.fixtureInitializeSony()
        let selectedDay = Calendar(identifier: .gregorian).date(from: DateComponents(year: 1970, month: 1, day: 3))!
        let dated = try await byDate.photos(on: selectedDay) ?? []
        let dateOps = await byDate.fixtureCommands()
        check(dated.count == 1 && dated[0].cameraDay?.day == 3 && dateOps.last == 0x923c,
              "direct capture-date query switches to camera-local calendar without paging")
        let thumbFromSony = try await sony.thumbnail(page[0])
        check(thumbFromSony == thumb, "Sony thumbnail")
        let browsing = MobileTetherWiFiSession.fixture(sonyHandshake() + transfer(9, idx) + transfer(10, sonyList()) + transfer(11, thumb))
        try await browsing.fixtureInitializeSony()
        let browsePage = try await browsing.nextPage()
        let rendition = try await browsing.preview(browsePage[0])
        let browseOps = await browsing.fixtureCommands()
        check(rendition == thumb && browseOps.last == 0x923e && !browseOps.contains(0x923d),
              "detail preview never downloads the original")

        let sonyOut = dir.appendingPathComponent("selected.ARW")
        let marks = try await sony.download(page[0], to: sonyOut)
        check(marks.rating == page[0].importMarks.rating && marks.isProtected == page[0].importMarks.isProtected,
                  "Downloaded original retains that object's camera marks")
        let exact = try Data(contentsOf: sonyOut)
        check(exact == raw, "Sony original bytes")
        await sony.close()
        let sonyOps = await sony.fixtureCommands()
        check(sonyOps == [0x1001, 0x923a, 0x923a, 0x9210, 0x9201, 0x9201, 0x9216, 0x9202, 0x9201,
                          0x923b, 0x923c, 0x923e, 0x923c, 0x923d, 0x1003], "Sony read-only request sequence")
        let jpgCatalogue = sonyList(directName: "A.JPG", directKind: 0x3801)
        let jpgPair = try MobileSonyCardCatalog.parse(jpgCatalogue, localTime: false)
        check(jpgPair.entries[0].companion?.name == "A.JPG" && jpgPair.entries[1].isCompanion, "Sony same record pairs with JPEG too")
        let nearMiss = try MobileSonyCardCatalog.parse(sonyList(directName: "A.ARW", directKind: 0xb101), localTime: false)
        check(nearMiss.entries.allSatisfy { $0.companion == nil && !$0.isCompanion }, "Even identical names and dates never pair two RAW files")
        let directBytes = Data([0x11, 0x22, 0x33, 0x44])
        let direct = MobileTetherWiFiSession.fixture(sonyHandshake() + transfer(9, idx) + transfer(10, sonyList())
                        + transfer(11, sonyList()) + transfer(12, directBytes))
        try await direct.fixtureInitializeSony()
        let alternate = try await direct.nextPage()[0].companion!
        let alternatePhoto = MobileTetherWiFiPhoto(id: alternate.id, name: alternate.name, byteCount: alternate.size)
        let alternatePath = dir.appendingPathComponent(alternate.name)
        let alternateMarks = try await direct.download(alternatePhoto, to: alternatePath)
        let actualDirect = try Data(contentsOf: alternatePath)
        check(actualDirect == directBytes && alternateMarks.rating == 4 && alternateMarks.isProtected == true,
              "Companion remains independently downloadable with Sony marks even when collapsed in the catalogue")
        let oldSony = MobileTetherWiFiSession.fixture(sonyHandshake(version: "3.0"))
        await fails { try await oldSony.fixtureInitializeSony() }
        let oldOps = await oldSony.fixtureCommands()
        check(oldOps == [0x1001,0x923a,0x923a], "unsupported firmware does not open a vendor session")
        for changed in [sonyList(identity: 2), sonyList(slot: 2), Data(sonyList().dropLast())] {
            let changing = MobileTetherWiFiSession.fixture(sonyHandshake() + transfer(9, idx) + transfer(10, sonyList()) + transfer(11, changed))
            try await changing.fixtureInitializeSony()
            let selection = try await changing.nextPage()[0]
            let noFile = dir.appendingPathComponent("sony-rejected.ARW")
            await fails { _ = try await changing.download(selection, to: noFile) }
            check(!FileManager.default.fileExists(atPath: noFile.path), "Sony refuses stale, wrong or truncated card")
        }
        let chunk = raw + Data(repeating: 0x4a, count: 2 * 1024 * 1024 - raw.count)
        let tail = Data([0xcb, 0xd9])
        let catalog = sonyList(size: UInt64(chunk.count + tail.count))
        let streaming = MobileTetherWiFiSession.fixture(sonyHandshake() + transfer(9, idx) +
                           transfer(10, catalog) + transfer(11, catalog) + transfer(12, chunk) + transfer(13, tail))
        try await streaming.fixtureInitializeSony()
        let large = try await streaming.nextPage()[0]
        let largeOut = dir.appendingPathComponent("multi-chunk.ARW")
        _ = try await streaming.download(large, to: largeOut)
        let largeBytes = try Data(contentsOf: largeOut)
        check(largeBytes == chunk + tail, "Sony multi-chunk offsets preserve original bytes")
        let streamOps = await streaming.fixtureCommands()
        check(Array(streamOps.suffix(2)) == [0x923d, 0x923d], "only the selected original is read in chunks")
        print("Sony initialization, 64-bit catalogue, thumbnail, selected ARW and identity guards passed.")
        print("Passed Swift network-free fixtures: IPv4 boundaries, filtered catalogue, original & thumbnail, six failed transfer cases (no partial file), compatible rejected-thumbnail recovery.")
    }
}
