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
@main struct Fixtures {
    static func main() async throws {
        for ip in ["10.15.0.7"," 172.16.1.1 ","172.31.255.255","192.168.1.8","169.254.2.3"] {
            _ = try MobileTetherWiFiSession.privateIPv4(ip)
        }
        for ip in ["8.8.8.8","0.0.0.0","127.0.0.1","224.0.0.1","172.32.0.1","192.169.1.1","host","localhost","10.2.1.1:15740","10.0.0/8"] {
            await fails { _ = try MobileTetherWiFiSession.privateIPv4(ip) }
        }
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
        try await dataSession.download(selected,to:out)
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
            await fails { try await ss.download(selected,to:target) }
            let files=try FileManager.default.contentsOfDirectory(atPath:dir.path)
            check(files==[selected.name],"no staged bytes after failed request")
        }
        let recover=MobileTetherWiFiSession.fixture(result(0,0x2005)+transfer(1,thumb))
        await fails { _ = try await recover.thumbnail(selected) }
        let retry = try await recover.thumbnail(selected)
        check(retry == thumb,"completed rejected response doesn't poison connection")
        print("Passed Swift network-free fixtures: IPv4 boundaries, filtered catalogue, original & thumbnail, six failed transfer cases (no partial file), compatible rejected-thumbnail recovery.")
    }
}
