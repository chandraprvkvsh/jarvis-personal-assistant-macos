import Testing
import Foundation
@testable import JarvisServices

struct ServiceAskTests {
    @Test(arguments: [
        "How should I handle the arguments with my partner?", "how can I be a better listener", "Should I forgive my brother?", "How do I set boundaries with my parents",
        "I need advice about my marriage", "help me with my relationship", "What should I say to my friend who feels ignored?", "How do I stop feeling anxious before talks?",
        "Jarvis, how can I become more confident?", "why do I feel lonely", "I want to become a more patient person, how do I start", "my sister and I keep arguing, what should I do?", "How do I balance work and family?", "how should I talk to my wife tonight about money",
    ]) func personalQuestionsGoToWellbeing(_ s: String) { #expect(kind(s) == .wellbeing) }

    @Test(arguments: [
        "How can I be more productive?", "how do I stop procrastinating", "how can I be more productive in my job",
        "help me focus better", "what should I do about my workload", "How can I build a writing habit?", "give me some advice on time management", "I never get into deep work any more, what would you change?",
        "My whole day disappears in small tasks and the big one never moves", "I never get to the important things",
    ]) func questionsAboutGettingWorkDoneGoToMomentum(_ s: String) { #expect(kind(s) == .momentum) }

    @Test(arguments: [
        "remind me to call my wife at 5", "call mum tomorrow", "My wife and I argued", "what is my sister's birthday", "I feel anxious about my marriage", "what should I do today",
        "How should I price the Acme deal?", "should I offer Acme a yearly plan", "how do I boil an egg", "when is the promotion email due", "add buy flowers for my wife", "How do I book a flight for my mother?",
        "should I buy a gift for my brother", "who is the prime minister", "how many tasks do I have", "search the web for marriage laws", "yes", "", "how is my week", "what should I focus on today", "how should I handle an angry customer",
    ]) func everythingElseGoesOnAsBefore(_ s: String) { #expect(ServiceAsk.parse(s) == nil) }

    @Test(arguments: ["Should I become an engineering manager?", "Should I quit my job?", "How do I ask my boss for a promotion?", "How do I avoid burnout?", "how do I balance my ambition and my family"])
    func careerQuestionsGoToWellbeing(_ s: String) { #expect(kind(s) == .wellbeing) }

    @Test func theDaysWorkIsOnlyTheWholeSentence() {
        for s in ["Am I on track?", "am I falling behind this week", "How am I doing with my work?", "Jarvis, is anything slipping?"] { #expect(ServiceAsk.day(s) == .track, "\(s)") }
        for s in ["How am I doing with my goals?", "am I on track with my goals"] { #expect(ServiceAsk.day(s) == .goals, "\(s)") }
        for s in ["What did I get done today?", "what have I finished", "what did I accomplish so far"] { #expect(ServiceAsk.day(s) == .done, "\(s)") }
        for s in ["remind me to check if I am on track", "am I on track with the Acme deal tomorrow at five", "what did I do with my keys", "what did I get done for Acme", "add am I on track to my list"] { #expect(ServiceAsk.day(s) == nil, "\(s)") }
    }
    @Test func aHealthQuestionWantsAnAnswerAndAnEntryDoesNot() {
        for s in ["How can I sleep better?", "is it okay to run with a cold?", "Can coffee cause headaches?", "how much water should I drink", "I have been sleeping badly for weeks", "what helps against back pain?"] { #expect(ServiceAsk.wantsHealthAdvice(s), "\(s)") }
        for s in ["I slept six hours", "I took two tablets after lunch", "how long did I sleep last night?", "what was my blood pressure on Monday", "did I take my medicine", "when did I last run?", "my knee hurts"] { #expect(!ServiceAsk.wantsHealthAdvice(s), "\(s)") }
    }
    /// Only these are put to the model that picks. An order never is.
    @Test func whatMayBeAskedAbout() {
        for s in ["We hardly talk any more at home", "I keep going back and forth on the flat", "everyone my age seems further along than me"] { #expect(ServiceAsk.mayBePersonal(s), "\(s)") }
        for s in ["remind me to call my wife", "add milk to my list", "what is the capital of France", "good morning Jarvis", "please set a timer for my tea", "yes do it", "send the invoice to my client"] { #expect(!ServiceAsk.mayBePersonal(s), "\(s)") }
    }
    @Test func aTestRunReachesOnlyWhatItNames() {
        #expect(ServiceAddresses.forTests([:]) == nil && ServiceAddresses.forTests(["JARVIS_WELLBEING_URL": "http://127.0.0.1:18770"]) == nil)
        for own in ["http://127.0.0.1:8770", "http://127.0.0.1:8775", "http://example.com:18770"] { #expect(ServiceAddresses.forTests(["JARVIS_WELLBEING_URL": own, "JARVIS_WELLBEING_TOKEN_FILE": "/tmp/t"]) == nil, "\(own)") }
        let a = ServiceAddresses.forTests(["JARVIS_WELLBEING_URL": "http://127.0.0.1:18770", "JARVIS_WELLBEING_TOKEN_FILE": "/tmp/t"])
        #expect(a?.wellbeing.port == 18770 && a?.proof(.momentum) == nil, "the one that is not named has no token, so nothing is sent to it")
    }

    @Test func aNamedServiceIsTakenAtItsWord() {
        #expect(ServiceAsk.parse("Ask Wellbeing how to be patient.") == .advice(.wellbeing, "how to be patient", named: true))
        #expect(ServiceAsk.parse("could you ask momentum about delegating") == .advice(.momentum, "delegating", named: true))
        #expect(ServiceAsk.parse("Tell wellbeing that I like long walks") == .record(.wellbeing, "I like long walks"))
        #expect(ServiceAsk.parse("save in my wellbeing app: I value honesty") == .record(.wellbeing, "I value honesty"))
        #expect(ServiceAsk.parse("tell Momentum my goal is to write a book by June") == .record(.momentum, "my goal is to write a book by June"))
        #expect(ServiceAsk.parse("add finish the course by May to momentum") == .record(.momentum, "finish the course by May"))
        #expect(ServiceAsk.parse("delete that from wellbeing") == .takeBack)
        // As the recogniser writes it.
        for t in ["Delete that from well being.", "delete that from Well-being", "remove it from my well being app"] { #expect(ServiceAsk.parse(t) == .takeBack, "\(t)") }
        #expect(ServiceAsk.parse("what does momentum say") == .today)
        #expect(ServiceAsk.parse("Is Momentum running?") == .running(.momentum))
    }
    private func kind(_ s: String) -> ServiceKind? { if case .advice(let k, _, false)? = ServiceAsk.parse(s) { return k }; return nil }
}
