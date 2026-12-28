import Foundation

/// The one closed list of what the model may ask for. Never in it: approvals, consent, the kill switch, health, installs, app control, shell, sending.
public enum ToolCatalog {
    private static let title = ToolParam("title", .text(max: 120), "short, in the owner's own words, without the time words")
    private static let whenSaid = ToolParam("when_text", .text(max: 60), needed: false, "the owner's time words copied exactly, like \"tomorrow at 5\", \"by friday\", \"half an hour before 4\", \"back by an hour\" or \"two hours later\"; never a date you worked out; leave out when no time was said")
    private static func ref(_ max: Int = 1) -> ToolParam { ToolParam("refs", .refs(max: max), max == 1 ? "the task, like [\"t2\"]" : "the tasks, like [\"t2\",\"t5\"]") }

    public static let tools: [ToolSpec] = [
        ToolSpec("task_add", .write, "A new task or reminder.", [title, whenSaid,
            ToolParam("repeats", .choice(["daily", "weekdays", "weekly", "monthly"]), needed: false, "only when the owner said it repeats")]),
        ToolSpec("task_done", .write, "The owner says that open tasks are done.", [ref(10)]),
        ToolSpec("task_edit", .write, "A new time or a new title for one open task.", [ref(), whenSaid, ToolParam("title", .text(max: 120), needed: false, "only when the owner renames it"),
            ToolParam("repeats", .choice(["daily", "weekdays", "weekly", "monthly"]), needed: false, "only when the owner now wants it to repeat")]),
        ToolSpec("task_snooze", .write, "Be quiet about one task for some minutes.", [ref(), ToolParam("minutes", .whole(1...1440), "how long; 10 when not said")]),
        ToolSpec("reminders_pause", .write, "Hold back all reminders and nudges for a while: the owner wants quiet, is busy or in a meeting and says so as a request.", [ToolParam("when_text", .text(max: 60), needed: false, "for how long or until when, the owner's words copied exactly; leave out when not said")]),
        ToolSpec("task_delete", .confirm, "Delete open tasks, also when the owner no longer needs them. Jarvis asks before it happens.", [ref(10)]),
        ToolSpec("overview", .read, "Look into all of the owner's apps at once: you get their work tasks, goals and projects, and with everything also the reminders. For every question about work (\"my work list\", \"what is late at work\", \"how is the project going\"), and for the whole day or week, a brief, a review, what needs attention, or whether the owner is free. Not for what the owner did on a past day: that is log_query.",
            [ToolParam("area", .choice(["work", "everything"]), "work when it is only about work; else everything"), ToolParam("when_text", .text(max: 60), needed: false, "the day or part of a day asked about, copied exactly")]),
        ToolSpec("task_list", .tell, "Read the reminders aloud. Not for work.", [ToolParam("list", .choice(["overdue", "today", "tomorrow", "week", "all", "done"]), "which ones; all when a day is given"),
            ToolParam("when_text", .text(max: 60), needed: false, "the day or part of a day asked about, copied exactly: \"Friday\", \"tomorrow evening\", \"the day after tomorrow\"")]),
        ToolSpec("note_add", .write, "Keep a thought or note, word for word.", [ToolParam("text", .text(max: 400), "the owner's words")]),
        ToolSpec("note_search", .read, "Read the owner's notes about something, and the work tasks and reminders with that word: you get their text.", [ToolParam("words", .text(max: 60), "what to look for; \"last\" for the newest")]),
        ToolSpec("note_delete", .confirm, "Delete one note. Not for a correction. Call it directly, without note_search. Jarvis asks first.", [ToolParam("words", .text(max: 60), "the owner's words for the note")]),
        ToolSpec("memory_save", .write, "Remember a lasting fact about the owner.", [ToolParam("fact", .text(max: 200), "one plain sentence in the owner's words")]),
        ToolSpec("memory_search", .read, "Look up remembered facts about the owner.", [ToolParam("words", .text(max: 60), "what to look for")]),
        ToolSpec("memory_forget", .confirm, "Forget one remembered fact. Jarvis asks first.", [ToolParam("words", .text(max: 60), "words of the fact")]),
        ToolSpec("expense_add", .write, "Money the owner spent.", [ToolParam("amount", .number, "the number said"), ToolParam("currency", .text(max: 8), needed: false, "only when said"), ToolParam("what", .text(max: 80), "what it was for")]),
        ToolSpec("spending_summary", .tell, "How much was spent in the last days.", [ToolParam("days", .whole(1...90), "7 when not said")]),
        ToolSpec("followup_add", .write, "A reminder to follow up or check back with a person. Calling, sending or meeting somebody is task_add.", [ToolParam("person", .text(max: 60), "the name"), ToolParam("about", .text(max: 100), needed: false, "what about"), whenSaid]),
        ToolSpec("person_lookup", .read, "What is stored about a contact, a company or a deal.", [ToolParam("name", .text(max: 60), "the name")]),
        ToolSpec("person_edit", .confirm, "Add somebody new to the contacts when the owner asks to save them, or change the name, company or role of a contact.", [ToolParam("name", .text(max: 60), "the contact"),
            ToolParam("field", .choice(["name", "company", "role"]), "what changes"), ToolParam("value", .text(max: 80), "the new value")]),
        ToolSpec("deal_edit", .confirm, "Move a deal to another stage. Jarvis asks first.", [ToolParam("deal", .text(max: 80), "the deal"),
            ToolParam("stage", .choice(["lead", "contacted", "call", "proposal", "won", "lost"]), "the new stage")]),
        ToolSpec("plan_advice", .tell, "Work out what the owner should do first or how to get through the day, from all their data.", []),
        ToolSpec("web_lookup", .tell, "Search the web for one public fact and answer from it. For news, prices, scores, weather, versions, opening hours, and whatever you are not sure of.",
                 [ToolParam("query", .text(max: 160), "a short public search query in the owner's own words; never names or titles from tasks, notes or memory")]),
        ToolSpec("web_research", .tell, "Research a public question in the background for some minutes. Only when the owner asks for research or a comparison.",
                 [ToolParam("query", .text(max: 160), "a short public search query in the owner's own words; never names or titles from tasks, notes or memory")]),
        ToolSpec("full_answer", .tell, "Give a long, complete answer on the screen: a detailed explanation, a comparison, a draft of a text, a plan. Not for short questions or jokes.",
                 [ToolParam("thinking", .choice(["normal", "deep"]), needed: false, "deep (slow) only when the owner asks to think, or for a truly hard plan or decision with several steps")]),
        ToolSpec("life_advice", .tell, "When the owner wants advice about their feelings, relationships, family, friends, confidence or character. A coach on this Mac answers. Also when they tell of trouble with somebody close to them, or that they feel lonely, empty or burnt out. Not for work, and not for a grumble about a thing, a meeting or a task: answer that in words.", []),
        ToolSpec("career_advice", .tell, "When the owner wants advice about their career, job, skills, deep work, focus, routines, putting things off or productivity in general, or weighs a direction for weeks and months: which area to put effort into, hire or build, stay or leave. A coach on this Mac answers. Which task comes first today is plan_advice.", []),
        ToolSpec("goal_add", .tell, "A long-term goal the owner sets, only when they call it a goal. Jarvis reads it back and asks first.", [ToolParam("text", .text(max: 400), "the owner's words for the goal, with its date")]),
        ToolSpec("log_correct", .write, "The owner corrects the expense, note or decision that was logged last (\"no, 450\", \"I meant the other team, fix that note\"). It replaces the old one: no second call next to it.", [ToolParam("kind", .choice(["expense", "note", "decision"]), "which"),
            ToolParam("to", .text(max: 400), "an expense: the right amount, or the right thing. A note or decision: its whole corrected text")]),
        ToolSpec("undo_last", .write, "Take back the last change, also when the owner says it was wrong, was not meant, or a task just ticked off is not done after all.", []),
        ToolSpec("undo_info", .tell, "Only for a question: what the last change was and how to take it back.", []),
        ToolSpec("log_entry", .write, "Everything for the owner's records that has no tool of its own: work, exercise or an activity they did and for how long, a habit they start, keep, broke or drop, a decision, a call or meeting they had, a deal or application that changed, and a correction of such an entry (\"no, 6 km\", \"make it two hours\").",
                 [ToolParam("words", .text(max: 400), "the owner's words for it, copied exactly")]),
        ToolSpec("no_action", .talk, "The owner asks for nothing: a remark, a report about somebody else, a wish, a joke, a grumble, thinking aloud, an if or a maybe. Nothing is saved.", [ToolParam("reply", .text(max: 200), "one short spoken reply, a statement")]),
        ToolSpec("ask_owner", .talk, "Ask one short question when two readings are equally likely or something needed is missing.", [ToolParam("question", .text(max: 160), "the question")]),
    ]
    public static let lifeKinds = ["run": "exercise.run", "walk": "exercise.walk", "gym": "exercise.gym", "cycling": "exercise.cycle", "swim": "exercise.swim", "yoga": "exercise.yoga",
                                   "deep_work": "work.deep", "meetings": "work.meeting", "work": "work.total", "screen_time": "habit.screen_time", "reading": "habit.reading", "meditation": "habit.meditation"]
    private static let lifeKind = ToolParam("kind", .choice(lifeKinds.keys.sorted()), "which activity")
    public static let lifeQuery = ToolSpec("log_query", .tell, "Answer from the log of what the owner did: on which days, how much, or when last.", [lifeKind,
        ToolParam("measure", .choice(["days", "total", "last"]), "what is asked"),
        ToolParam("period", .choice(["today", "yesterday", "this_week", "last_week", "this_month", "last_month"]), needed: false, "this_week when not said")])
    public static let lifeAdd = ToolSpec("log_add", .confirm, "The owner tells of an activity they have already done themselves. Not a plan and not a task. Jarvis asks first.", [lifeKind,
        ToolParam("words", .text(max: 200), "the part of the sentence that says it, copied exactly"),
        ToolParam("amount", .text(max: 40), needed: false, "the words for how long or how far with the unit, copied exactly; leave out when not said")])
    public static func spec(_ name: String) -> ToolSpec? { (tools + [lifeQuery, lifeAdd]).first { $0.name == name } }

    /// The list as the server takes it. The same bytes every time: the server keeps what it has read of an unchanged beginning.
    public static let json: [[String: Any]] = json(tools)
    public static func json(_ list: [ToolSpec]) -> [[String: Any]] { list.map { t in
        var props: [String: Any] = [:]
        for p in t.params {
            var d: [String: Any] = ["description": p.line]
            switch p.kind {
            case .text: d["type"] = "string"
            case .whole: d["type"] = "integer"
            case .number: d["type"] = "number"
            case .choice(let c): d["type"] = "string"; d["enum"] = c
            case .refs: d["type"] = "array"; d["items"] = ["type": "string"]
            }
            props[p.name] = d
        }
        return ["type": "function", "function": ["name": t.name, "description": t.line,
                "parameters": ["type": "object", "properties": props, "required": t.params.filter(\.needed).map(\.name), "additionalProperties": false] as [String: Any]] as [String: Any]]
    } }
}
