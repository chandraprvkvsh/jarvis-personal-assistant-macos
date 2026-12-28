import Foundation
import Testing
@testable import JarvisWeb

@Suite struct ProductNameTests {
    static let ask = "the best electric kettle under 1500 rupees on Amazon.in"
    private func n(_ s: String, _ ask: String = ProductNameTests.ask) -> ProductName { ProductName(s, ask: ask) }
    private func page(_ title: String, _ text: String) -> WebPages.Page { .init(source: WebSource(title: title, address: "https://b.example.com/k")!, text: text) }

    @Test func onlyItsOwnWordsTellItApart() {
        #expect(n("Milton Euroline Go Electric Kettle – Stainless").words == ["milton", "euroline", "go"])
        #expect(n("Crompton Ameo 750 W Mixer Grinder, 4 Jars, Black", "a good mixer grinder").words == ["crompton", "ameo"])
        #expect(n("Ambrane 20000mAh Powerbank, 22.5W (MiniCharge 20, Black)", "best power bank").words == ["ambrane", "powerbank"])
        #expect(n("Acer 2 Years Warranty Aspire 3 (2026) Intel Core i3", "best laptop").words == ["acer", "aspire", "3"])
    }
    @Test func aNameNeedsAllOfThemTogether() {
        let go = n("Milton Euroline Go Electric Kettle")
        #expect(go.isNamed(in: "MILTON Euroline-Go kettle")); #expect(!go.isNamed(in: "Milton Rapid Kettle and Milton Champ, ready to go")); #expect(!go.isNamed(in: "Milton Euroline Go Plus"))
        let slim = n("Lenovo IdeaPad Slim 3", "best laptop"); #expect(!slim.isNamed(in: "Lenovo IdeaPad Slim 5 with 3 ports")); #expect(slim.isNamed(in: "The Lenovo IdeaPad Slim 3 (2025)"))
    }
    @Test func aPageIsCutToWhatIsSaidAboutIt() throws {
        let list = page("Best kettles", "1. Milton Rapid Electric Kettle holds 1.8 litres. ₹649 | 2. Milton Euroline Go Electric Kettle holds 1.2 litres. ₹679 | 3. Pigeon Amaze Plus Electric Kettle holds 1.5 litres.")
        let t = try #require(n("Milton Euroline Go Electric Kettle").part(of: list, others: [])); #expect(t.text == "Milton Euroline Go Electric Kettle holds 1.2 litres. ₹679", "\(t.text)")
        #expect(n("Havells Aqua Plus").part(of: list, others: []) == nil)
        let shop = page("Milton Euroline Go Kettle", "Boils in five minutes. ... Similar: Pigeon Amaze Plus Kettle 1.5 litres. ... Warranty of one year on the element.")
        #expect(n("Milton Euroline Go").part(of: shop, others: [])?.text == "Boils in five minutes. ... Warranty of one year on the element.")
    }
    @Test func aSentenceAboutAnotherOneIsSeen() {
        let go = n("Milton Euroline Go Electro Stainless Steel Electric Kettle 1.2L"), others = [n("Milton Rapid Electric Kettle"), n("Butterfly Evo Pro")]
        for s in ["The Milton Champ 1500 Electric Multipurpose Kettle has a capacity of 1.5L.", "The Milton Appliances Go Electric Kettle 1.5 Litre comes with a 1 Year Warranty.", "Butterfly Evo Pro has 1.5 litres.", "The Pigeon Amaze holds 1.5 litres."] { #expect(go.isAboutAnother(s, others: others), "\(s)") }
        for s in ["The Milton Euroline Go holds 1.2 litres.", "It has a capacity of 1.2 litres.", "The Electric Kettle holds 1.2 litres."] { #expect(!go.isAboutAnother(s, others: others), "\(s)") }
    }
    @Test func itIsCalledByItsShortName() {
        let go = n("Milton Euroline Go Electro Stainless Steel Electric Kettle 1.2L, 1350 Watts"), z = n("Zebronics EnergiSafe 10R8 MagSecure 10000mAh Power Bank", "best power bank")
        #expect(go.shortened("Milton Euroline Go Electro Stainless Steel Electric Kettle 1.2L has auto cut-off.") == "The Milton Euroline Go Electro has auto cut-off."); #expect(go.shortened("It has auto cut-off.") == "It has auto cut-off.")
        #expect(z.shortened("The Zebronics EnergiSafe 10R8 MagSecure 10000mAh Power Bank has a capacity of 10000mAh.") == "The Zebronics EnergiSafe 10R8 MagSecure has a capacity of 10000mAh.")
        #expect(ResearchNotes.short("Milton Euroline Go Electro Stainless Steel Electric Kettle 1.2L") == "Milton Euroline Go Electro")
    }
    @Test func aConfirmedFactOfItIsSaid() {
        var r = ResearchNotes(limits: .read(Self.ask)); r.options = [.init(name: "Milton Rapid Electric Kettle"), .init(name: "Milton Euroline Go Electric Kettle")]
        r.read = [.init(source: WebSource(title: "Best kettles", address: "https://b.example.com/k")!, text: "2. Milton Euroline Go Electric Kettle holds 1.2 litres and has a steel body. ₹679")]
        let p = r.pages(for: "what is its capacity", focus: 1, asked: Self.ask)
        #expect(p.pages.count == 1 && p.answer(from: "The Milton Euroline Go holds 1.2 litres.").confirmed, "\(p) \(p.answer(from: "The Milton Euroline Go holds 1.2 litres."))")
    }
}
