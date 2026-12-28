import Foundation
import Testing
@testable import JarvisWeb

@Suite struct AnswerCheckTests {
    func pages(_ q: String, _ texts: String...) -> WebPages {
        WebPages(query: q, pages: texts.enumerated().map { .init(source: WebSource(title: "", address: "https://s\($0.offset).example.org/")!, text: $0.element) })
    }
    func said(_ draft: String, _ p: WebPages) -> String? { let a = p.answer(from: draft); return a.confirmed ? a.text : nil }

    /// The same fact in another spelling is still the page's fact.
    @Test(arguments: [
        ("python version", "Python 3.15.3 - Dec. 8, 2026. Download", "The latest Python is 3.15.3, released on December 8, 2026."),
        ("repo rate", "On 04 December 2026 the repo rate was set to 6.00% by the bank.", "The repo rate is 6% since 4 December 2026."),
        ("ppf interest rate", "The PPF interest rate is 7.10% a year.", "The PPF interest rate is 7.1%."),
        ("boiling point of ethanol", "Ethanol boils at 173.1 F (78.37 C).", "The boiling point of ethanol is 78.37 degrees Celsius."),
        ("dollar to rupee", "1.00 USD = 92.86424801 INR mid-market rate", "One dollar is 92.86 rupees at the mid-market rate, in INR."),
        ("bitcoin price", "Bitcoin price BTC $47,252.87 today", "Bitcoin is at $47,253."),
        ("holi 2027", "Holi 2027 in India is on March 22, 2027.", "Holi 2027 falls on Monday, March 22."),
        ("gst rate on restaurants", "Restaurants pay 5 per cent GST.", "Restaurants pay 5% GST."),
        ("petrol price", "Petrol price today is ₹ 110.89 per litre in the city.", "The petrol price today is Rs. 110.89 per litre."),
        ("aaj sone ka bhav", "10 ग्राम 24 कैरेट (₹) 1,25,210 | बुधवार, 23 दिसंबर 2026", "Aaj 23 December 2026 ko 10 gram 24 carat sone ka bhav Rs 1,25,210 hai."),
        ("Bharat ki sabse lambi nadi", "The Ganga is the longest river in India. Its length is 2525 km.", "Bharat ki sabse lambi nadi Ganga hai, lagbhag 2525 km."),
        ("India ka sabse bada rajya", "राजस्थान भारत का सबसे बड़ा राज्य है। इसका क्षेत्रफल 3,42,239 वर्ग किमी है।", "India ka sabse bada rajya Rajasthan hai, 342,239 square km."),
        ("Bharat ki sabse lambi nadi", "गंगा भारत की सबसे लंबी नदी है। लंबाई 2,525 किमी।", "Bharat ki sabse lambi nadi Ganga hai, lagbhag 2525 km."),
    ]) func otherSpellingsPass(_ query: String, _ page: String, _ draft: String) { #expect(said(draft, pages(query, page)) != nil, "\(AnswerCheck.missing(page, draft, query: query))") }

    @Test(arguments: [
        ("python version", "Python 3.1 came out in 2009.", "The latest Python is 3.10."),
        ("python version", "Python 3.10 is old.", "The latest Python is 3.1."),
        ("boiling point of ethanol", "Ethanol boils at 173.1 F.", "The boiling point of ethanol is 173.1 degrees Celsius."),
        ("bridge", "The bridge opened in 1932.", "The bridge opened in 1933."),
        ("bitcoin price", "Bitcoin price $47,252.87 today", "Bitcoin is at $47,200."),
        ("bitcoin price", "Bitcoin price $47,252.87 today", "Bitcoin is at $47,254."),
        ("growth", "Sales growth was 6.5% in the year.", "Sales growth was 7% in the year."),
        ("growth", "Sales growth was 5 million in the year.", "Sales growth was 5% in the year."),
        ("holi 2027", "Holi 2027 in India is on March 22, 2027.", "Holi 2027 falls on Sunday, March 22."),
        ("holi", "Holi in India is on March 22.", "Holi falls on Monday, March 22."),
        ("meeting", "The summit is on 8 October 2026 in Delhi.", "The summit is on 8 December 2026 in Delhi."),
        ("Bharat ki sabse lambi nadi", "The Ganga is the longest river in India. Its length is 2525 km.", "Bharat ki sabse lambi nadi Yamuna hai, lagbhag 2525 km."),
        ("Bharat ki sabse lambi nadi", "The Ganga is the longest river in India. Its length is 2525 km.", "Bharat ki sabse lambi nadi Ganga hai, lagbhag 2600 km."),
        ("India ka sabse bada rajya", "राजस्थान भारत का सबसे बड़ा राज्य है। इसका क्षेत्रफल 3,42,239 वर्ग किमी है।", "India ka sabse bada rajya Maharashtra hai, 342,239 square km."),
        ("repo rate", "The repo rate changed. " + String(repeating: "Other text without any of it. ", count: 20) + "Page 6.25 of the print edition.", "The repo rate is 6.25 now."),
    ]) func otherFactsDoNot(_ query: String, _ page: String, _ draft: String) { #expect(said(draft, pages(query, page)) == nil) }

    @Test func aSentenceIsNotPutTogetherFromTwoPages() {
        let p = pages("petrol price", "Petrol price is 110.89 per litre.", "Petrol price is 111.68 per litre.")
        #expect(said("Petrol price is 110.89 to 111.68 per litre.", p) == nil)
        #expect(p.objection(to: "Petrol price is 110.89 to 111.68 per litre.")?.contains("111.68") == true || p.objection(to: "Petrol price is 110.89 to 111.68 per litre.")?.contains("110.89") == true)
        #expect(p.objection(to: "Petrol price is 110.89 per litre.") == nil)
    }
    /// The first sentence is the answer; what comes after it must not be said in its place.
    @Test func aRefusedAnswerIsNotReplacedByTheNextSentence() {
        let p = pages("repo rate", "The reverse repo rate is 5.75%. The repo rate is 6.00%.")
        #expect(p.answer(from: "The repo rate is 6.10%. The reverse repo rate is 5.75%.").text == AnswerCheck.notConfirmed)
        #expect(said("The repo rate is 6.00%. The reverse repo rate is 5.80%.", p) == "The repo rate is 6.00%. That is from s0.example.org.")
    }
    /// "Sin-gap-ore" and "Limited" are titles. Only a heading about what is missing ends the reading.
    @Test(arguments: ["# Singapore visa rules", "# Reliance Industries Limited", "# UPI transaction limits", "## Limits on UPI", "# Gap year visas"]) func aTitleIsNoGapsHeading(_ h: String) {
        let s = [1: WebSource(title: "", address: "https://a.example.org/1")!]
        #expect(AnswerCheck.short(report: "\(h)\nA visa is needed for 30 days [1].", sources: s) == "A visa is needed for 30 days. That is from a.example.org.")
        // An older `qh` let hedged sentences without a source through under such a title.
        #expect(AnswerCheck.short(report: "\(h)\nOnly citizens may apply.\nA visa is needed for 30 days [1].", sources: s) == "A visa is needed for 30 days. That is from a.example.org.")
        #expect(AnswerCheck.short(report: "\(h)\nOnly citizens may apply.", sources: s) == nil)
    }
    @Test(arguments: ["## Gaps", "# 3. Gaps and limits", "## **Remaining gaps**", "## Limits", "## Limitations", "## Not checked", "## Unverified claims", "## Unknowns", "## Information gaps", "## What is unknown"]) func whatIsMissingIsNotTheAnswer(_ h: String) {
        #expect(AnswerCheck.short(report: "\(h)\nNothing on fees [1].", sources: [:]) == nil)
    }
    /// Found on the page but too long to say is not the same as not found.
    @Test func aConfirmedAnswerTooLongToSayIsNotCalledUnconfirmed() {
        let long = "The repo rate is 6.00% " + String(repeating: "and the repo rate stays where the bank put it ", count: 8) + "for now."
        #expect(long.count > AnswerCheck.maxSpoken)
        let other = WebPages.Page(source: WebSource(title: "", address: "https://other.example.org/")!, text: "Nothing to do with it.")
        let p = WebPages(query: "repo rate", pages: [other] + pages("repo rate", long).pages)
        let a = p.answer(from: long)
        #expect(a == SpokenAnswer(text: AnswerCheck.tooLong, sources: [p.pages[1].source, p.pages[0].source], confirmed: true))
        #expect(p.objection(to: long) == nil)
        let wrong = long.replacingOccurrences(of: "6.00%", with: "7.50%")
        #expect(p.answer(from: wrong).text == AnswerCheck.notConfirmed); #expect(p.objection(to: wrong) != nil)
        #expect(said("The repo rate is 6.00%.", p) == "The repo rate is 6.00%. That is from s0.example.org.")
    }
    @Test func notFoundIsSaidPlainlyAndNotTriedAgain() {
        let p = pages("x", "Some text about something else.")
        #expect(p.answer(from: "NOT FOUND") == SpokenAnswer(text: AnswerCheck.notThere, sources: p.sources, confirmed: false)); #expect(p.objection(to: "NOT FOUND.") == nil)
    }
    @Test func aStrayHindiWordIsWrittenInLatinLetters() {
        let mixed = AnswerCheck.speakable("Kshetrफल ke hisaab se"); #expect(mixed.hasPrefix("Kshetr") && mixed.utf8.count == mixed.count, "\(mixed)")
        #expect(AnswerCheck.speakable("राजस्थान बड़ा है") == "राजस्थान बड़ा है")
    }
    @Test func abbreviationsDoNotCutASentence() {
        #expect(WebText.sentences("It is Rs. 110.89 per litre. It sank at 2:20 a.m. on April 15. Dr. Rao of the U.S. team said so on Dec. 8, 2026.").count == 3)
    }
}
