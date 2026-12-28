import Testing
@testable import KitVoice

@Suite struct WakeSessionTests {
    @Test func wakeAndCommand() {
        var x = Script()
        x.volatile("Jarvis", at: 2)
        #expect(x.s.state == .attending)
        #expect(x.submits.isEmpty)
        x.volatile("Jarvis, remind me to call", at: 3)
        x.volatile("Jarvis, remind me to call the bank", at: 4)
        x.final("Jarvis,@0.96-1.98 remind@1.98-2.16 me@2.16-2.4 to@2.4-2.52 call@2.52-2.7 the@2.7-3 bank@3-3.12 at@3.12-3.42 5.@3.42-3.66", at: 5)
        #expect(x.submits == ["remind me to call the bank at 5."])
        #expect(x.triggers == [.wakeWord])
        #expect(x.s.state == .thinking)
        #expect(x.effects.contains(.submit(text: "remind me to call the bank at 5.", startedAt: 0.96, trigger: .wakeWord)))
        #expect(x.count(.cue(.accepted)) == 1)
    }

    @Test func aFinalResultAloneIsEnough() {
        var x = Script()
        x.final("Jarvis,@1-2 call@2-2.3 Asha@2.3-2.7", at: 3)
        x.run(to: 5)
        #expect(x.submits == ["call Asha"])
    }

    @Test func lonePunctuationBeforeTheNameIsNotSpeech() {
        var x = Script()
        x.volatile(". Jarvis", at: 2)
        #expect(x.s.state == .attending)
        x.final(".@0.9-1 Jarvis,@1-2 call@2-2.3 Asha@2.3-2.7", at: 3); x.run(to: 5)
        #expect(x.submits == ["call Asha"])
    }

    @Test func endpointWaitsForSilence() {
        var x = Script()
        x.final("Jarvis,@1-1.6 call@1.6-1.9 Asha@1.9-2.3", at: 2.4)
        x.run(to: 2.9); #expect(x.submits.isEmpty)
        x.volatile("and then Ravi", at: 3.0, from: 2.4)
        x.run(to: 3.9); #expect(x.submits.isEmpty, "unfinished words hold the endpoint")
        x.final("and@2.5-2.7 then@2.7-2.9 Ravi@2.9-3.4", at: 4.0)
        x.run(to: 5)
        #expect(x.submits == ["call Asha and then Ravi"])
    }

    @Test func unconfirmedWakeIsDroppedSilently() {
        var x = Script()
        x.volatile("Jarvis", at: 2)
        x.final("Travis@1-1.7 called@1.7-2.1", at: 3)
        x.run(to: 12)
        #expect(x.s.state == .armed); #expect(x.submits.isEmpty)
        #expect(!x.effects.contains { if case .cue = $0 { return true } else { return false } })
    }

    @Test func nameInsideASentenceDoesNothing() {
        var x = Script()
        x.volatile("I told Jarvis", at: 2)
        x.final("I@1-1.3 told@1.3-1.5 Jarvis@1.5-2.2 yesterday@2.2-2.7", at: 3)
        x.run(to: 6)
        #expect(x.states == [.armed]); #expect(x.submits.isEmpty)
    }

    @Test func sentenceSplitByTheRecogniserJustBeforeTheNameDoesNothing() {
        var x = Script()
        x.final("I@1-1.3 told@1.3-1.6", at: 2)
        x.final("Jarvis@1.7-2.3 to@2.3-2.4 wait@2.4-2.8", at: 3)
        x.run(to: 6)
        #expect(x.submits.isEmpty)
    }

    @Test func ordinarySpeechIsNeverSubmittedOrEchoedInEffects() {
        var x = Script()
        x.volatile("the private thing I said", at: 2)
        x.final("the@1-1.2 private@1.2-1.5 thing@1.5-1.8", at: 3)
        x.run(to: 100)
        #expect(x.effects == [.indicator(.armed)])
    }

    // MARK: bare wake

    @Test func bareWakeCuesThenTakesTheNextWords() {
        var x = Script()
        x.final("Jarvis.@1-1.7", at: 2.5)
        x.run(to: 3.3); #expect(x.count(.cue(.listening)) == 0)
        x.run(to: 4); #expect(x.count(.cue(.listening)) == 1)
        x.final("what@5-5.2 is@5.2-5.4 next@5.4-5.8", at: 6.8)
        #expect(x.submits == ["what is next"])
    }

    @Test func bareWakeWithNothingAfterReturnsToArmed() {
        var x = Script()
        x.final("Jarvis.@1-1.7", at: 2.5); x.run(to: 9)
        #expect(x.s.state == .attending)
        x.run(to: 10.2)
        #expect(x.s.state == .armed); #expect(x.submits.isEmpty)
    }

    @Test func threeBareWakesRequireHey() {
        var x = Script()
        for i in 0..<3 { let t = Double(i) * 20 + 5; x.final("Jarvis.@\(t)-\(t + 0.7)", at: t + 1.5); x.run(to: t + 12) }
        #expect(x.announcements == [FixedLine.prefixRequired.rawValue])
        x.final("Jarvis,@70-70.7 call@70.7-71 Asha@71-71.4", at: 72.5); x.run(to: 75)
        #expect(x.submits.isEmpty)
        x.final("Hey@80-80.3 Jarvis,@80.3-81 call@81-81.3 Asha@81.3-81.7", at: 83); x.run(to: 85)
        #expect(x.submits == ["call Asha"])
    }

    @Test func attendingIsCapped() {
        var x = Script()
        x.volatile("Jarvis", at: 2)
        x.final("Jarvis,@1-1.7 one@1.7-2", at: 2.1)
        var t = 2.5
        while t < 16.5 { x.volatile("two \(t)", at: t, from: 2); t += 0.7 }
        x.run(to: 17.1)
        #expect(x.submits.count == 1); #expect(x.submits[0].hasPrefix("one two"))
    }

    // MARK: built-ins

    @Test func neverMindDropsTheTurn() {
        var x = Script()
        x.final("Jarvis,@1-1.7 never@1.7-2 mind.@2-2.4", at: 3.4)
        #expect(x.s.state == .armed); #expect(x.submits.isEmpty); #expect(x.count(.cue(.dismissed)) == 1)
    }

    @Test func stopListeningTurnsHandsFreeOffUntilTheOwnerReturns() {
        var x = Script()
        x.final("Jarvis,@1-1.7 stop@1.7-2 listening.@2-2.4", at: 3.4)
        #expect(x.s.state == .off); #expect(!x.s.wantsMicrophone)
        #expect(x.announcements == [FixedLine.handsFreeOff.rawValue])
        x.final("Jarvis,@10-10.7 call@10.7-11 Asha@11-11.4", at: 12.5); x.run(to: 15)
        #expect(x.submits.isEmpty)
        x.send(.setHandsFree(true)); #expect(x.s.state == .armed)
    }

    @Test func listenStartsDictationAndSurvivesPauses() {
        var x = Script()
        x.final("Jarvis,@1-1.7 listen.@1.7-2.2", at: 3.2)
        #expect(x.s.state == .dictating)
        x.final("The@4-4.2 plan@4.2-4.6 is@4.6-4.8 simple.@4.8-5.3", at: 6.3)
        x.run(to: 7.2); #expect(x.submits.isEmpty)
        x.final("Ship@7.3-7.6 it.@7.6-7.9", at: 8.8)
        x.run(to: 10.5); #expect(x.submits.isEmpty)
        x.run(to: 12)
        #expect(x.submits == ["The plan is simple. Ship it."])
    }

    @Test func dictationEndsOnThatsAll() {
        var x = Script()
        x.final("Jarvis,@1-1.7 listen.@1.7-2.2", at: 3.2)
        x.final("Buy@4-4.2 milk.@4.2-4.6 That's@4.7-5 all.@5-5.3", at: 5.5)
        #expect(x.submits == ["Buy milk."])
    }

    @Test func overInsideASentenceDoesNotEndDictation() {
        var x = Script()
        x.final("Jarvis,@1-1.7 listen.@1.7-2.2", at: 3.2)
        x.final("I@4-4.2 thought@4.2-4.6 it@4.6-4.7 over@4.7-5", at: 5.2)
        #expect(x.submits.isEmpty)
        x.final("again.@5.1-5.5 Over.@6-6.4", at: 6.6)
        #expect(x.submits == ["I thought it over again."])
    }

    // MARK: speaking, echo, follow-up

    @Test func itsOwnSpeechDoesNothingEvenWithTheName() {
        var x = Script()
        x.run(to: 10); x.send(.speechBegan(at: 10, text: "Reminder set."))
        #expect(x.s.state == .speaking)
        x.volatile("Jarvis", at: 11, from: 8)
        x.run(to: 12); x.send(.speechEnded(at: 12))
        #expect(x.s.state == .armed)
        x.final("Jarvis,@10.5-11 stop@11-11.4 Asha@12.4-12.8", at: 13.5)   // arrives late; audio time decides
        x.run(to: 16)
        #expect(x.submits.isEmpty); #expect(x.count(.stopSpeaking) == 0)
        #expect(!x.states.contains(.attending))
    }

    @Test func aQuestionOpensTheFollowUpWindowAndItsOwnEchoCannotAnswer() {
        var x = Script()
        x.say("Should I call the bank?", from: 10, to: 12)
        #expect(x.s.state == .followUp)
        x.final("Should@10.1-10.4 I@10.4-10.5 call@10.5-10.8 the@10.8-11 bank?@11-11.9", at: 13.5)
        x.final("yes@12.2-12.5", at: 13.6)                                  // inside the tail
        #expect(x.submits.isEmpty)
        x.final("Yes.@13.9-14.3", at: 15.4)
        #expect(x.submits == ["Yes."]); #expect(x.triggers == [.followUp])
        #expect(x.effects.contains(.submit(text: "Yes.", startedAt: 13.9, trigger: .followUp)))
    }

    @Test func lateVolatileEchoIsNeverSubmitted() {
        var x = Script()
        x.say("Shall I say yes?", from: 10, to: 12)
        x.volatile("Shall I say yes", at: 12.9, from: 9)
        x.run(to: 40)
        #expect(x.submits.isEmpty); #expect(x.s.state == .armed)
    }

    @Test func aStatementOpensNoFollowUpUnlessAnApprovalIsLive() {
        var x = Script()
        x.say("Done.", from: 10, to: 11); #expect(x.s.state == .armed)
        x.send(.approvalLive(true))
        x.say("Say yes to delete it.", from: 20, to: 22); #expect(x.s.state == .followUp)
        x.run(to: 40); #expect(x.s.state == .armed)
        x.final("yes@40.5-41", at: 42); x.run(to: 45)
        #expect(x.submits.isEmpty)
    }

    /// Nothing is being said, so there is no talk to stop: what was just added is meant, and somebody has to answer.
    @Test func cancelThatInAQuietRoomIsARequest() {
        for said in ["cancel@1.7-2 that.@2-2.3", "please@1.5-1.7 cancel@1.7-2 that@2-2.3"] {
            var x = Script(); x.final("Jarvis,@1-1.5 " + said, at: 3); x.run(to: 5)
            #expect(x.submits.count == 1 && x.submits[0].lowercased().contains("cancel that"), "\(x.submits)"); #expect(x.count(.stopSpeaking) == 0)
        }
        for said in ["cancel@1.7-2", "stop@1.7-2", "stop@1.7-1.9 talking@1.9-2.2", "never@1.7-1.9 mind@1.9-2.2", "stop@1.7-1.9 it@1.9-2.2"] {
            var x = Script(); x.final("Jarvis,@1-1.5 " + said, at: 3); x.run(to: 5); #expect(x.submits.isEmpty, "\(said)")
        }
    }
    /// Over a line it silences the line, as before, also when the line ends by itself before the words are in.
    @Test func cancelThatOverALineOnlySilencesIt() {
        for ends in [5.0, 2.6] {
            var x = Script(); x.send(.setHeadphones(true)); x.run(to: 1); x.send(.speechBegan(at: 1, text: "Two things are late today"))
            x.run(to: 2.5)
            if ends < 3 { x.run(to: ends); x.send(.speechEnded(at: ends)) }
            x.final("Jarvis,@1.8-2.1 cancel@2.1-2.3 that@2.3-2.5", at: 3)
            x.run(to: 4); if ends > 3 { #expect(x.count(.stopSpeaking) == 1); x.send(.speechEnded(at: 4)) }
            x.run(to: 7); #expect(x.submits.isEmpty)
        }
    }

    /// The key itself ends the line, so the words come when it is quiet. They still belong to the line.
    @Test func stoppingWithTheTalkKeyOnlySilencesTheLine() {
        for said in ["cancel that", "Jarvis cancel that", "please cancel that now", "stop", "cancel", "never mind",
                     "cancel that Jarvis", "no cancel that", "okay cancel that", "cancel it", "stop that", "hey stop", "stop stop", "never mind Jarvis"] {
            for live in [false, true] { for planned in [false, true] {
                var x = Script(); x.send(.approvalLive(live)); x.run(to: 1)
                x.send(planned ? .speechPlanned(at: 1, text: "Done. Milk, at five.") : .speechBegan(at: 1, text: "Done. Milk, at five."))
                x.run(to: 2); x.send(.hotkeyDown); x.send(.speechEnded(at: 2.1)); #expect(x.count(.stopSpeaking) == 1)
                let w = said.split(separator: " ").enumerated().map { i, w in "\(w)@\(3 + Double(i) * 0.3)-\(3.3 + Double(i) * 0.3)" }.joined(separator: " ")
                x.run(to: 5); x.send(.hotkeyUp); x.final(w, at: 5.5); x.run(to: 9)
                #expect(x.submits.isEmpty, "\(said) \(live) \(planned)"); #expect(x.count(.stopSpeaking) == 1)
            } }
        }
    }
    @Test func theTalkKeyInAQuietRoomStillTakesBack() {
        var x = Script(); x.say("Done. Milk, at five.", from: 1, to: 2); x.run(to: 4); x.send(.hotkeyDown); x.run(to: 6); x.send(.hotkeyUp)
        x.final("cancel@5-5.3 that@5.3-5.6", at: 6.4); x.run(to: 9); #expect(x.submits == ["cancel that"])
        // Another order over a line is an order.
        var y = Script(); y.run(to: 1); y.send(.speechBegan(at: 1, text: "Done.")); y.run(to: 2); y.send(.hotkeyDown); y.send(.speechEnded(at: 2.1)); y.run(to: 5); y.send(.hotkeyUp)
        y.final("cancel@3-3.3 my@3.3-3.5 meeting@3.5-4", at: 5.5); y.run(to: 9); #expect(y.submits == ["cancel my meeting"])
    }

    @Test func cancelAnswersALiveApprovalInsteadOfVanishing() {
        var x = Script()
        x.send(.approvalLive(true)); x.say("Delete it?", from: 10, to: 11)
        x.final("Cancel.@12-12.5", at: 13.6)
        #expect(x.submits == ["Cancel."])
    }

    /// Correcting a request right after its confirmation shares most words with it. The name proves it is not Jarvis' own voice.
    @Test func aWakeCommandThatResemblesTheLastReplyIsKept() {
        var x = Script()
        x.say("Call the bank, today at 6 PM. Filed.", from: 1, to: 4)
        x.final("Jarvis,@6-6.5 call@6.5-6.8 the@6.8-6.9 bank@6.9-7.3 at@7.3-7.4 7@7.4-7.7", at: 8.5)
        x.run(to: 10)
        #expect(x.submits == ["call the bank at 7"])
    }

    @Test func aFollowUpThatRepeatsTheReplyIsDiscarded() {
        var x = Script()
        x.say("Do you want me to call the bank tomorrow?", from: 10, to: 12)
        x.final("call@13-13.3 the@13.3-13.4 bank@13.4-13.7 tomorrow@13.7-14.2", at: 15.5); x.run(to: 17)
        #expect(x.submits.isEmpty)
    }

    @Test func wakeWordInTheFollowUpWindowIsAWakeTurn() {
        var x = Script()
        x.say("Anything else?", from: 10, to: 11)
        x.final("Jarvis,@13-13.6 play@13.6-13.9 music@13.9-14.3", at: 15.5)
        #expect(x.submits == ["play music"]); #expect(x.triggers == [.wakeWord])
    }

    @Test func stopOverALineWithAndWithoutHeadphones() {
        for phones in [false, true] {
            var x = Script(); x.send(.setHeadphones(phones))
            x.run(to: 10); x.send(.speechBegan(at: 10, text: "Here is a long answer about things."))
            x.final("Jarvis,@13-13.6 stop.@13.6-14", at: 15)
            #expect(x.count(.stopSpeaking) == 1)
            #expect(x.submits.isEmpty)
        }
    }

    @Test func headphoneBargeInWithANewCommand() {
        var x = Script(); x.send(.setHeadphones(true))
        x.run(to: 10); x.send(.speechBegan(at: 10, text: "Here is a long answer."))
        x.final("what@11-11.3 a@11.3-11.4 day@11.4-11.8", at: 12.5)
        #expect(x.s.state == .speaking)
        x.final("Jarvis,@13-13.6 call@13.6-13.9 Asha@13.9-14.3", at: 15.3)
        x.send(.speechEnded(at: 15.4)); x.run(to: 16)
        #expect(x.count(.stopSpeaking) == 1); #expect(x.submits == ["call Asha"])
    }

    // MARK: hotkey

    @Test func hotkeyWorksWithHandsFreeOff() {
        var x = Script(handsFree: false)
        #expect(!x.s.wantsMicrophone)
        x.run(to: 5); x.send(.hotkeyDown)
        #expect(x.s.state == .attending); #expect(x.s.wantsMicrophone)
        x.volatile("call Asha", at: 6.5, from: 5)
        x.run(to: 9); #expect(x.submits.isEmpty, "no endpoint while the key is held")
        x.send(.hotkeyUp)
        x.final("call@5.5-5.9 Asha@5.9-6.4", at: 9.2); x.run(to: 11)
        #expect(x.submits == ["call Asha"]); #expect(x.triggers == [.hotkey])
        x.send(.turnFinished); #expect(x.s.state == .off); #expect(!x.s.wantsMicrophone)
    }

    @Test func hotkeyInterruptsSpeechAndIgnoresItsEcho() {
        var x = Script()
        x.run(to: 10); x.send(.speechBegan(at: 10, text: "A long answer"))
        x.run(to: 12); x.send(.hotkeyDown)
        #expect(x.count(.stopSpeaking) == 1); #expect(x.s.state == .attending)
        x.send(.speechEnded(at: 12.1)); x.run(to: 14); x.send(.hotkeyUp)
        x.final("long@11-11.3 answer@11.3-11.9 what@12.5-12.8 now@12.8-13.2", at: 14.6); x.run(to: 17)
        #expect(x.submits == ["what now"])
    }

    @Test func hotkeyWithNothingSaidIsDismissed() {
        var x = Script(); x.run(to: 5); x.send(.hotkeyDown); x.run(to: 5.3); x.send(.hotkeyUp); x.run(to: 9)
        #expect(x.s.state == .armed); #expect(x.submits.isEmpty)
    }

    // MARK: pauses, mute, upkeep

    @Test func systemPauseClosesTheMicrophoneAndDropsAWakeTurn() {
        var x = Script()
        x.volatile("Jarvis", at: 2)
        x.send(.systemPause("screen locked"))
        #expect(x.s.state == .paused("screen locked")); #expect(!x.s.wantsMicrophone)
        x.final("Jarvis,@1-2 call@2-2.3 Asha@2.3-2.7", at: 3); x.run(to: 6)
        #expect(x.submits.isEmpty)
        x.send(.hotkeyDown); #expect(x.s.state == .attending); x.send(.hotkeyUp); x.run(to: 10)
        #expect(x.s.state == .paused("screen locked"))
        x.send(.systemResume); #expect(x.s.state == .armed)
    }

    @Test func noisyRoomPausesFiveMinutes() {
        var x = Script()
        for i in 0..<7 { let t = Double(i) * 4 + 2; x.volatile("Jarvis", at: t); x.final("Travis@\(t - 0.5)-\(t)", at: t + 1) }
        #expect(x.s.state == .paused(WakeSession.noisyRoomReason)); #expect(x.announcements == [FixedLine.noisyRoom.rawValue])
        x.send(.systemResume); #expect(x.s.state != .armed)
        x.run(to: 340); #expect(x.s.state == .armed)
    }

    @Test func mutedIgnoresEverythingIncludingTheHotkey() {
        var x = Script(); x.send(.setMuted(true)); x.send(.hotkeyDown)
        #expect(x.s.state == .muted); #expect(!x.s.wantsMicrophone)
        x.send(.setMuted(false)); #expect(x.s.state == .armed)
    }

    @Test func recyclesEveryTenMinutesOnlyInSilence() {
        var x = Script()
        x.run(to: 599); #expect(x.count(.restartRecognizer) == 0)
        x.volatile("someone is talking", at: 599.5, from: 590)
        x.run(to: 600.9); #expect(x.count(.restartRecognizer) == 0)
        x.final("someone@599-599.4 talks@599.4-599.9", at: 601); x.run(to: 604)
        #expect(x.count(.restartRecognizer) == 1)
        x.run(to: 1100); #expect(x.count(.restartRecognizer) == 1)
    }

    /// Spoken, but not yet a word: a new recogniser would lose the start of the sentence, and "Jarvis" with it.
    @Test func aVoiceWithoutWordsYetIsNoSilence() {
        var x = Script()
        for i in 0...15 { x.run(to: 599.2 + Double(i) / 10); x.send(.voice(lastSpeechAt: x.now)) }
        // Its words may still be on their way for as long as a result can take.
        x.run(to: 603.1); #expect(x.count(.restartRecognizer) == 0)
        x.run(to: 604); #expect(x.count(.restartRecognizer) == 1)
    }
    @Test func aRoomThatIsNeverQuietWaitsTwiceAsLong() {
        var x = Script()
        for i in 1...1250 { x.run(to: Double(i)); x.send(.voice(lastSpeechAt: x.now)); if i == 1190 { #expect(x.count(.restartRecognizer) == 0) } }
        #expect(x.count(.restartRecognizer) == 1)
    }

    @Test func repeatedStallsEndInErrorAnnouncedOnce() {
        var x = Script()
        for _ in 0..<5 { x.send(.recognizerStalled) }
        #expect(x.count(.restartRecognizer) == 3); #expect(x.s.state == .error)
        #expect(x.announcements == [FixedLine.recogniserFailed.rawValue])
        x.send(.hotkeyDown); #expect(x.s.state == .attending); x.send(.hotkeyUp); x.run(to: 5); #expect(x.s.state == .error)
        x.send(.setHandsFree(true)); #expect(x.s.state == .armed)
    }

    @Test func theErrorEndsByItselfAfterAQuietWindow() {
        var x = Script()
        for _ in 0..<4 { x.send(.recognizerStalled) }
        x.run(to: 299); #expect(x.s.state == .error); #expect(!x.s.wantsMicrophone)
        x.run(to: 302); #expect(x.s.state == .armed); #expect(x.s.wantsMicrophone)
        // Still broken: the same small number of tries, and not a word more about it.
        for _ in 0..<4 { x.send(.recognizerStalled) }
        #expect(x.s.state == .error); #expect(x.count(.restartRecognizer) == 6)
        #expect(x.announcements == [FixedLine.recogniserFailed.rawValue])
        // A stall with the talk key counts too: the window starts again.
        x.run(to: 500); x.send(.hotkeyDown); x.send(.recognizerStalled); x.send(.hotkeyUp)
        x.run(to: 790); #expect(x.s.state == .error)
        x.run(to: 802); #expect(x.s.state == .armed)
    }

    @Test func aNewFailureAfterWordsWereHeardIsSaidAgain() {
        var x = Script()
        for _ in 0..<4 { x.send(.recognizerStalled) }
        x.run(to: 302)
        x.final("hello@303-303.4", at: 304)
        for _ in 0..<4 { x.send(.recognizerStalled) }
        #expect(x.announcements == [FixedLine.recogniserFailed.rawValue, FixedLine.recogniserFailed.rawValue])
    }

    @Test func aFailureThatEndsWhilePausedOrMutedOpensNoMicrophone() {
        var x = Script()
        for _ in 0..<4 { x.send(.recognizerStalled) }
        x.send(.systemPause("the screen is locked")); x.run(to: 302)
        #expect(x.s.state == .paused("the screen is locked")); #expect(!x.s.wantsMicrophone)
        x.send(.setMuted(true)); x.run(to: 700); #expect(!x.s.wantsMicrophone)
    }

    @Test func deviceChangesAreNoStallsUntilThereAreTooMany() {
        var x = Script()
        for _ in 0..<10 { x.send(.inputChanged) }
        #expect(x.s.state == .armed); #expect(x.count(.restartRecognizer) == 10)
        // Three real stalls are still allowed, and no more.
        for _ in 0..<3 { x.send(.recognizerStalled) }
        #expect(x.s.state == .armed)
        x.send(.recognizerStalled); #expect(x.s.state == .error)
        x.send(.inputChanged); #expect(x.s.state == .error); #expect(x.count(.restartRecognizer) == 13)
    }

    @Test func aDeviceChangeAfterTheFailureDoesNotPutTheRecoveryOff() {
        var x = Script()
        for _ in 0..<4 { x.send(.recognizerStalled) }
        #expect(x.s.state == .error)
        x.run(to: 290); x.send(.inputChanged); #expect(x.s.state == .error)
        x.run(to: 302); #expect(x.s.state == .armed)
    }

    @Test func aDeviceThatFlapsForeverEndsInTheError() {
        var x = Script()
        for _ in 0..<14 { x.send(.inputChanged) }
        #expect(x.count(.restartRecognizer) == 13); #expect(x.s.state == .error)
    }

    @Test func aDeviceChangeForgetsUnfinishedWords() {
        var x = Script()
        x.final("Jarvis.@1-1.7", at: 2.5)
        x.volatile("delete", at: 3, from: 2)
        x.send(.inputChanged); x.run(to: 20)
        #expect(x.submits.isEmpty)
    }

    @Test func thinkingIgnoresSpeechAndTimesOut() {
        var x = Script()
        x.final("Jarvis,@1-1.7 call@1.7-2 Asha@2-2.4", at: 3.4)
        x.final("Jarvis,@5-5.7 stop@5.7-6", at: 7)
        #expect(x.submits.count == 1); #expect(x.s.state == .thinking)
        x.run(to: 95); #expect(x.s.state == .armed)
    }

    @Test func aStalledRecogniserStillDeliversAConfirmedTurnOnlyOnce() {
        var x = Script()
        x.final("Jarvis.@1-1.7", at: 2.5)
        x.volatile("call Asha", at: 3.5, from: 2)
        x.run(to: 5.6)
        #expect(x.submits == ["call Asha"])
        x.send(.turnFinished)
        x.final("call@2.8-3 Asha@3-3.4", at: 5.8); x.run(to: 9)
        #expect(x.submits.count == 1)
    }

    @Test func nonFiniteTimesAreIgnored() {
        var x = Script(); x.run(to: 3); x.send(.tick(.nan)); x.send(.tick(.infinity))
        x.send(.speechBegan(at: .nan, text: "x")); x.send(.speechEnded(at: .nan))
        x.final("Jarvis,@4-4.7 call@4.7-5 Asha@5-5.4", at: 6.5)
        #expect(x.submits == ["call Asha"])
    }

    @Test func provisionalWakeIsDroppedWhenTheFinalShowsNoPauseBeforeTheName() {
        var x = Script()
        x.final("I@1-1.3 told@1.3-1.6", at: 2)
        x.volatile("Jarvis to wait", at: 2.8, from: 1.6)
        #expect(x.s.state == .attending)
        x.final("Jarvis@1.7-2.3 to@2.3-2.4 wait@2.4-2.8", at: 3)
        #expect(x.s.state == .armed); x.run(to: 6); #expect(x.submits.isEmpty)
    }

    @Test func aWakeThatNeverGetsAFinalIsNeverSubmitted() {
        var x = Script()
        x.volatile("Jarvis call Asha", at: 2); x.run(to: 30)
        #expect(x.submits.isEmpty); #expect(x.s.state == .armed)
    }

    @Test func aNagSpokenDuringATurnIsNotPartOfIt() {
        var x = Script()
        x.final("Jarvis,@1-1.7 call@1.7-2 Asha@2-2.4", at: 2.5)
        x.send(.speechBegan(at: 2.6, text: "Time to stretch."))
        x.final("stretch@2.8-3.2", at: 3.2); x.send(.speechEnded(at: 3.3)); x.run(to: 6)
        #expect(x.submits == ["call Asha"])
    }

    @Test func hotkeyDropsTheRestOfTheReplyUntilTheSpeakerIsReallyQuiet() {
        var x = Script()
        x.run(to: 10); x.send(.speechBegan(at: 10, text: "A long answer about pears"))
        x.run(to: 12); x.send(.hotkeyDown); x.run(to: 12.4); x.send(.speechEnded(at: 12.4))
        x.run(to: 14); x.send(.hotkeyUp)
        x.final("pears@12.1-12.4 what@12.5-12.8 now@12.8-13.2", at: 14.6); x.run(to: 17)
        #expect(x.submits == ["what now"])
    }

    @Test func unfinishedTextFromBeforeTheHotkeyIsNotSubmitted() {
        var x = Script()
        x.volatile("delete everything", at: 4.5, from: 3)
        x.run(to: 5); x.send(.hotkeyDown); x.run(to: 6); x.send(.hotkeyUp); x.run(to: 12)
        #expect(x.submits.isEmpty); #expect(x.s.state == .armed)
    }

    @Test func lateUnfinishedEchoIsNotSubmittedByAHotkeyTurn() {
        var x = Script()
        x.run(to: 10); x.send(.speechBegan(at: 10, text: "Delete it all?"))
        x.run(to: 12); x.send(.hotkeyDown); x.send(.speechEnded(at: 12.1))
        x.volatile("delete it all", at: 12.8, from: 9); x.run(to: 13); x.send(.hotkeyUp); x.run(to: 18)
        #expect(x.submits.isEmpty)
    }

    @Test func theLateFinalOfASubmittedTurnDoesNotWakeAgain() {
        var x = Script()
        x.run(to: 5); x.send(.hotkeyDown); x.volatile("Jarvis call Asha", at: 6.5, from: 5); x.send(.hotkeyUp); x.run(to: 9)
        #expect(x.submits == ["call Asha"])
        x.send(.turnFinished)
        x.final("Jarvis@5.5-5.9 call@5.9-6.1 Asha@6.1-6.4", at: 9.1); x.run(to: 12)
        #expect(x.submits.count == 1)
    }

    @Test func muteSurvivesPauseAndSpeech() {
        var x = Script(); x.send(.setMuted(true)); x.send(.systemPause("call")); x.send(.systemResume)
        x.say("Anything else?", from: 2, to: 3); x.run(to: 5)
        #expect(x.s.state == .muted); #expect(!x.s.wantsMicrophone)
    }

    @Test func noWakeNoSubmitUnderRandomEvents() {
        var g = SystemRandomNumberGenerator()
        for _ in 0..<300 {
            var x = Script(); x.send(.setHeadphones(Bool.random(using: &g)))
            var t = 1.0
            for _ in 0..<60 {
                t += Double.random(in: 0.1...3, using: &g)
                switch Int.random(in: 0..<7, using: &g) {
                case 0: x.volatile("Travis told Jarvis to stop", at: t, from: t - 1)
                case 1: x.final("I@\(t - 1)-\(t - 0.8) told@\(t - 0.8)-\(t - 0.6) Jarvis@\(t - 0.6)-\(t)", at: t)
                case 2: x.run(to: t); x.send(.speechBegan(at: t, text: "A statement."))
                case 3: x.run(to: t); x.send(.speechEnded(at: t))
                case 4: x.send(.systemPause("call"))
                case 5: x.send(.systemResume)
                default: x.send(.turnFinished)
                }
            }
            #expect(x.submits.isEmpty)
        }
    }
}
