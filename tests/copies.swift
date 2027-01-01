// The Mac's end of the clipboard alone, on a pasteboard of its own, with a PC that only says what it is told to. Neither the PC nor the real clipboard.
//   swiftc tests/copies.swift mac/Clipboard.swift -o out/copies && out/copies
import AppKit

final class Link {
    var said: [(Character, Data)] = []
    func send(_ type: Character, _ sid: UInt32 = 0, _ build: (inout Data) -> Void = { _ in }) { var d = Data(); build(&d); said.append((type, d)) }
}
let name = "tuxlight-copies-\(getpid())", shared = UserDefaults(suiteName: name)!
func option(_ n: String) -> String? { n == "--pasteboard" ? name : nil }
func log(_ s: String) {}
extension Data {
    mutating func put<T>(_ v: T) { Swift.withUnsafeBytes(of: v) { append(contentsOf: $0) } }
    func get<T>(_ at: Int, as: T.Type) -> T { withUnsafeBytes { $0.loadUnaligned(fromByteOffset: at, as: T.self) } }
}

@main enum Copies {
    static let board = NSPasteboard(name: .init(name)), link = Link(), clip = Clipboard(link)
    static var fails = 0
    static func check(_ what: String, _ ok: Bool, _ info: Any = "") { if !ok { fails += 1 }; print(ok ? "ok   " : "ECHEC", what, ok ? "" : info) }
    static func wait(_ s: Double = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
    static func settle(_ f: () -> Bool) { let end = Date().addingTimeInterval(3); while !f(), Date() < end { wait(0.01) } }
    static func piece(_ k: UInt8, _ d: Data) -> Data { var o = Data(); o.put(k); o.put(UInt32(d.count)); o.append(d); return o }
    static func number(_ n: UInt32) -> Data { var d = Data(); d.put(n); return d }
    static func pieces(_ d: Data) -> [(UInt8, Data)] {
        var o: [(UInt8, Data)] = [], i = 0
        while i + 5 <= d.count { let n = Int(d.get(i + 1, as: UInt32.self)); o.append((d[i], d.subdata(in: i + 5..<i + 5 + n))); i += 5 + n }
        return o
    }
    static func copy(_ t: String) { board.clearContents(); board.setString(t, forType: .string) }
    static var text: String { board.string(forType: .string) ?? "(rien)" }
    static var said: String { String(link.said.map(\.0)) }
    /// A grainy picture: it does not get small.
    static let picture: NSBitmapImageRep = {
        let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 300, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 1200, bitsPerPixel: 32)!
        for i in 0..<240_000 { r.bitmapData![i] = i % 4 == 3 ? 255 : UInt8.random(in: 0...255) }
        return r
    }()

    static func main() {
        let png = picture.representation(using: .png, properties: [:])!
        func coming(_ n: UInt32, _ kinds: [UInt8] = [3]) { clip.expect(number(n) + Data(kinds)); wait() }
        func come(_ n: UInt32?, _ kind: UInt8, _ d: Data) { clip.receive(piece(kind, d) + (n.map { piece(8, number($0)) } ?? Data())); wait() }
        copy("avant"); clip.hello(); wait(); link.said = []

        coming(1); check("une grande image arrive : d'ici la, ce qui etait la se colle", text == "avant", text)
        clip.look(); check("  et le PC n'en entend rien", said == "", said)
        come(1, 3, png); settle { board.data(forType: .png) != nil }; check("  puis l'image", board.data(forType: .png) == png); settle { board.data(forType: .tiff) != nil }; check("  et son TIFF", board.data(forType: .tiff) != nil)
        coming(2); come(3, 1, Data("mot".utf8)); settle { text == "mot" }; come(2, 3, png); wait(0.5); check("un mot copie apres l'image : il reste", text == "mot", text)
        coming(16); for (n, k, d) in [(UInt32(17), UInt8(1), Data("tout de suite".utf8)), (16, 3, png)] { clip.receive(piece(k, d) + piece(8, number(n))) }; wait(0.5); check("  aussi quand ils arrivent l'un derriere l'autre", text == "tout de suite", text)
        coming(18); copy("du Mac"); clip.look(); come(18, 3, png); wait(0.5); check("copie ici pendant qu'elle arrive : ca reste", text == "du Mac", text); check("  et part au PC", said == "T", said); link.said = []
        copy("tout juste"); coming(19); come(19, 3, png); wait(0.5); check("copie ici juste avant l'annonce : ca reste", text == "tout juste", text); check("  et part au PC", said == "T", said); link.said = []
        for n in 20...29 { coming(UInt32(n), [1]) }; for n in 20...29 { come(UInt32(n), 1, Data("texte \(n)".utf8)) }; settle { text == "texte 29" }; check("dix grands textes a la suite : le dernier", text == "texte 29", text)
        come(nil, 1, Data("vieux PC".utf8)); settle { text == "vieux PC" }; check("un PC sans numeros : comme avant", text == "vieux PC", text)
        clip.bye(); clip.hello(); wait(); link.said = []; come(1, 1, Data("autre session".utf8)); settle { text == "autre session" }; check("une autre session compte depuis 1", text == "autre session", text)

        come(40, 1, Data("vite".utf8)); coming(40, [1]); wait(0.3); check("la copie arrive avant son annonce (un paquet perdu) : elle reste", text == "vite", text); copy("apres"); clip.look(); check("  et la suite part", said == "T", said); link.said = []
        let wide = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 5120, pixelsHigh: 2880, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 20480, bitsPerPixel: 32)!.representation(using: .png, properties: [:])!
        coming(41); clip.receive(piece(3, wide) + piece(8, number(41))); coming(42); come(42, 3, png); wait(1); check("une autre annoncee pendant que le TIFF de la premiere se fait : c'est elle qui reste", board.data(forType: .png) == png, board.data(forType: .png)?.count ?? 0)
        clip.bye(); clip.hello(); wait(); link.said = []

        func last(_ i: Int) -> UInt32 { pieces(link.said[i].1).last.map { $0.0 == 8 ? $0.1.get(0, as: UInt32.self) : 0 } ?? 0 }
        copy("petit"); clip.look(); let a = last(0); check("Mac -> PC, un mot : sans annonce, le numero en dernier", said == "T" && a > 0 && pieces(link.said[0].1).first?.1 == Data("petit".utf8), said); link.said = []
        board.clearContents(); board.setData(png, forType: .png); clip.look()
        check("une image : annoncee avant, meme numero", said == "iT" && link.said[0].1 == number(last(1)) + Data([3]) && last(1) > a, said); link.said = []
        board.clearContents(); board.setData(picture.tiffRepresentation!, forType: .tiff); clip.look(); settle { said.contains("T") }; check("un TIFF : annonce avant d'etre converti, meme numero", said == "iT" && link.said[0].1 == number(last(1)) + Data([3]), said); link.said = []
        board.clearContents(); board.setData(picture.tiffRepresentation!, forType: .tiff); clip.look(); let b = link.said.first?.1.prefix(4); board.clearContents(); board.setString("x", forType: .string); board.setString("", forType: .init("org.nspasteboard.ConcealedType")); clip.look(); settle { said.count > 2 }
        check("un TIFF, puis tout de suite un mot de passe : il ne viendra pas", said == "iTi" && link.said[1].1.isEmpty && link.said[2].1 == b, said); link.said = []
        board.clearContents(); board.setString(String(repeating: "x", count: 9000), forType: .string); board.setString("", forType: .init("org.nspasteboard.ConcealedType")); clip.look()
        check("un mot de passe : rien, pas meme une annonce", said == "T" && link.said[0].1.isEmpty, said); link.said = []
        board.releaseGlobally(); UserDefaults.standard.removePersistentDomain(forName: name); exit(fails == 0 ? 0 : 1)
    }
}
