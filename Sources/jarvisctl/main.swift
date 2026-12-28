import Foundation
import JarvisCore
import JarvisControl
import JarvisTurn

setvbuf(stdout, nil, _IOLBF, 0)
let argv = Array(CommandLine.arguments.dropFirst())
guard let cmd = argv.first, cmd != "help", !argv.contains("--help"), !argv.contains("-h") else {
    print("""
    jarvisctl: drive the Jarvis pipeline without the app.
      utter "text" --data-dir DIR | --dry-run [--offline] [--clock "2026-12-20 14:00"] [--tz Asia/Kolkata]
      run --script file.jsonl [--offline] [--clock ...] [--tz ...] [--data-dir DIR]
      chat [--offline] [--data-dir DIR] [--tz ZONE]      talk to Jarvis in the terminal (shares memory with the app and web page)
      ctl --socket PATH CMD [key=value ...]     talk to a running app or backend (ping, utter text=..., state, probe, tick, ...)
      eval --corpus file.jsonl [--runs 3] [--offline] [--only ID_PREFIX] [--report out.json]
      advice setup|status|used [--data-dir DIR]  what the model may see (setup asks you to type the model host), and what the last answer used
      stream probe [--runs 5]                    time the model server with made-up prompts of three sizes: first text and whole reply, p50 and p95
      advice probe [--runs 2] [--raw] [--effort none] [--whole]   ask the real model about made-up tasks in a throw-away folder; prints times and which checks failed
      brain eval --cap N --count-file F [--only ID_PREFIX] [--corpus FILE]   your own test conversations (JSON lines) against the real model, over made-up data; never more than N calls in all
      web eval --cap N --count-file F [--only ID] [--corpus FILE] [--save FILE]   your own test questions against the real search and model; made-up private data
      research eval --cap N --count-file F [--only ID] [--corpus FILE] [--save FILE]   your own test requests: research in rounds with the real search and model
      rituals list|export FILE|forget NAME|purge DAYS|speak-names on|off [--data-dir DIR]   personal dates and evening answers at the keyboard
      lifelog status|on [--model]|off|pending|approve [--data-dir DIR]   the life log: switch it, see and approve the health entries that wait
      verify-upgrade --before DIR --after DIR   compare two data folders or backups row by row (reads copies; prints counts and ids only)
    """)
    exit(0)
}
let opts = Options(Array(argv.dropFirst()))
switch cmd {
case "utter":
    guard let text = opts.positional.first else { fail("usage: jarvisctl utter \"text\" --data-dir DIR | --dry-run") }
    if !utterKeeps(opts) { fail("utter saves nothing without --data-dir DIR. Nothing was saved. (To try a sentence only, pass --dry-run.)") }
    refuseHealthWording(text, opts)
    let rig = try makeRig(opts, offline: opts.switches.contains("offline"))
    let r = await TurnGate.reply(rig.pipeline.handle(utterance: text))
    printJSON(["source": r.source.rawValue, "lines": r.lines, "kinds": r.outcomes.map { $0.kind.rawValue }])
case "ctl":
    guard let sock = opts.flags["socket"], let c = opts.positional.first else { fail("usage: jarvisctl ctl --socket PATH CMD [key=value ...]") }
    var args: [String: String] = [:]
    for kv in opts.positional.dropFirst() { if let eq = kv.firstIndex(of: "=") { args[String(kv[..<eq])] = String(kv[kv.index(after: eq)...]) } }
    do {
        let r = try ControlClient.send(path: sock, ControlRequest(cmd: c, args: args), timeout: Double(opts.flags["timeout"] ?? "") ?? ControlClient.patience)
        printJSON(["ok": r.ok, "data": r.data]); exit(r.ok ? 0 : 1)
    } catch { fail("control error: \(error)") }
case "chat":
    if let x = chatRejects(opts) { fail("chat does not take \(x). Nothing was started.") }
    exit(await runChat(opts))
case "run": exit(await runScript(opts))
case "eval": exit(await runEval(opts))
case "stream" where opts.positional.first == "probe": exit(await runStreamProbe(opts))
case "advice" where opts.positional.first == "probe": exit(await runAdviceProbe(opts))
case "advice": exit(runAdvice(opts))
case "plan" where opts.positional.first == "probe": exit(await runPlanProbe(Array(argv.dropFirst())))
case "brain" where opts.positional.first == "eval": exit(await runBrainEval(Array(argv.dropFirst())))
case "brain" where opts.positional.first == "ask": exit(await runBrainAsk(Array(argv.dropFirst())))
case "web" where opts.positional.first == "eval": exit(await runWebEval(Array(argv.dropFirst())))
case "research" where opts.positional.first == "eval": exit(await runResearchEval(Array(argv.dropFirst())))
case "rituals": exit(runRituals(opts))
case "lifelog": exit(await runLifelog(opts))
case "verify-upgrade": exit(runVerifyUpgrade(opts))
default: fail("unknown command \(cmd)")
}
