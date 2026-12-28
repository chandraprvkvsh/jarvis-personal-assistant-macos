enum ProactiveData {
    enum Templates {
        static let AT: String = "{title} at {time}"
        static let BALANCE: String = "Balance this week: {items}."
        static let CALENDAR: String = "On your calendar: {items}."
        static let CARRY_OVER: String = "From last night: {text}."
        static let EMPTY_MORNING: String = "Good morning, your day looks clear."
        static let EMPTY_OTHER: String = "Your day looks clear."
        static let EVENING_LITTLE_DATA: String = "I have little data for today from my sources."
        static let EVENING_PROMPT: String = "Your evening review is ready: a short summary of the day and three questions."
        static let EVENING_Q_LETGO: String = "What is one thing you can let go of tonight?"
        static let EVENING_Q_OPEN: String = "What is still open, and where does it go tomorrow?"
        static let EVENING_Q_WELL: String = "What went well today?"
        static let EVENING_TOP3: String = "Optional: name up to three things for tomorrow and I will suggest them as tasks for you to confirm."
        static let FINISHED: String = "Yesterday you finished {count}."
        static let GENERIC_HAVE: String = "You have {items} today."
        static let GREETING_MORNING: String = "Good morning."
        static let GREETING_OTHER: String = "Here is your digest."
        static let HELD: String = "Held for this digest: {items}."
        static let HELD_OVERNIGHT_MANY: String = "{n} items were held overnight."
        static let HELD_OVERNIGHT_ONE: String = "One item was held overnight."
        static let MORE: String = "and {n} more"
        static let PIPELINE: String = "In the pipeline: {item}."
        static let REMINDERS: String = "Reminders today: {items}."
        static let RITUALS: String = "Due today: {items}."
        static let TASKS_MANY: String = "Your top {n} tasks today are {items}."
        static let TASKS_ONE: String = "Your top task today is {items}."
    }
    enum Wording {
        static let BANNED: [String] = ["overdue", "you failed", "\\bfail\\w*", "streak", "behind", "missed", "\\blate\\b", "slack\\w*", "lazy", "catch up", "should have", "forgot\\w*", "guilt\\w*", "falling", "shame\\w*", "don't break", "keep it up"]
    }
    enum Policy {
        static let KIND_PRIORITY: [(String, Int)] = [("reminder.due", 0), ("system.error", 0), ("safety.alert", 0), ("approval.pending", 1), ("deadline.application", 1), ("plan.checkin", 1), ("focus.limit", 2), ("followup.overdue", 2), ("routine.result", 2), ("briefing.daily", 2), ("briefing.spoken", 2), ("pace.gym", 3), ("pace.outreach", 3), ("suggest.tomorrow", 3), ("health.nudge", 3), ("wellbeing.nudge", 3)]
        static let EMERGENCY_KINDS: Set<String> = ["safety.alert", "system.error"]
        static let HELD_REASON: String = "held for the daily digest"
        static let QUIET_REASON: String = "held in quiet hours"
        static let STALE_REASON: String = "stale: past its valid_until, dropped"
        static let DEFAULT_PRIORITY: Int = 2
    }
    enum Digest {
        static let MAX_WORDS: Int = 120
        static let MAX_TASKS: Int = 3
        static let MAX_LISTED: Int = 3
        static let MAX_RITUALS: Int = 2
        static let TITLE_WORDS: Int = 6
        static let PRIVATE_CATEGORIES: Set<String> = ["health", "relationship"]
        static let TIME: Pat = Pat("(\\d{1,2}):(\\d{2})", ci: false)
        static let RITUAL_WORDS: Int = 14
        static let PIPELINE_WORDS: Int = 24
        static let CARRY_WORDS: Int = 24
        static let PRIVATE_GENERIC: [(String, String)] = [("relationship", "You have 1 reminder for people you care about today."), ("health", "You have 1 wellbeing reminder today.")]
        static let PRIVATE_GENERIC_DEFAULT: String = "You have 1 private reminder today."
        static let GENERIC_FIXED: [String] = ["A decision you wrote down is due for a check-back.", "A pre-mortem you wrote is due for a check-back.", "A moment to write one thing you appreciated this week. Only you write it.", "Your evening review is ready: a short summary of the day and three questions."]
        static let GENERIC_RE: Pat = Pat("\\AYou have \\d{1,3} reminders? for people you care about today\\.\\Z", ci: false)
    }
    enum Settings {
        static let SETTINGS_KEY: String = "proactive"
        static let STATE_KEY: String = "proactive_state"
        static let DEFAULT_QUIET_START: String = "22:00"
        static let DEFAULT_QUIET_END: String = "07:00"
        static let HHMM: Pat = Pat("^([01]\\d|2[0-3]):[0-5]\\d$", ci: false)
        static let DEFAULT_BUDGET: Int = 5
        static let MAX_BUDGET: Int = 50
        static let DEFAULT_DIGEST_TIME: String = "08:30"
    }
    enum Delivery {
        static let KIND: String = "proactive.digest"
        static let REPLACED_KINDS: Set<String> = ["briefing.daily", "briefing.spoken"]
        static let REPLACED_REASON: String = "replaced by the daily digest"
    }
    enum Speakable {
        static let MAX_LINE_WORDS: Int = 20
        static let URL: Pat = Pat("(?:https?://|www\\.)\\S+", ci: true)
        static let EMAIL: Pat = Pat("\\b[\\w.+-]{1,64}@[\\w-]{1,253}(?:\\.[\\w-]{1,63}){1,8}\\b", ci: false)
        static let SECRET: Pat = Pat("\\b(?:sk|pk|ghp|gho|xox[a-z]|AKIA)[-_A-Za-z0-9]{12,}\\b|\\b[A-Fa-f0-9]{24,}\\b|\\b[A-Za-z0-9+/_-]{32,}={0,2}", ci: false)
        static let MD: Pat = Pat("[`*_#>\\[\\]{}|\\\\<]", ci: false)
        static let CTRL: Pat = Pat("[\\x00-\\x1f\\x7f]", ci: false)
        static let EMOJI: Pat = Pat("[\u{1F000}-\u{1FAFF}\u{2600}-\u{27BF}\u{2B00}-\u{2BFF}\u{FE0F}]", ci: false)
    }
}
