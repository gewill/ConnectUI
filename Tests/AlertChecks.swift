import Foundation

@main enum AlertChecks {
  static func main() throws {
    let now = ISO8601DateFormatter().date(from: "2026-12-28T12:00:00Z")!
    let periods = AlertHistory.dates(now)
    precondition(periods.week == "2026-12-27" && periods.daily == ["2026-12-26", "2026-12-27"])
    var choices = AlertOptions()
    var state = AlertHistory()
    precondition(!choices.enabled && choices.hide)
    let review = AlertEvent(kind: .review, app: "a", item: "123")
    precondition(!state.accept(review, options: choices, now: now))
    choices.kinds = Set(AlertKind.allCases)
    choices.allApps = false
    choices.apps = ["b"]
    precondition(!state.accept(review, options: choices, now: now))
    choices.apps.insert("a")
    precondition(state.accept(review, options: choices, now: now))
    precondition(!state.accept(review, options: choices, now: now))
    var restored = try JSONDecoder().decode(AlertHistory.self, from: JSONEncoder().encode(state))
    precondition(!restored.accept(review, options: choices, now: now))
    precondition(!restored.changed("a/mac", value: "1/review"))
    precondition(!restored.changed("a/mac", value: "1/review"))
    precondition(restored.changed("a/mac", value: "1/live"))
    precondition(!restored.changed("a/ios", value: "1/live"))
    let cycle = ["waiting", "review", "rejected", "review", "rejected"]
    for (index, state) in cycle.enumerated() {
      let event = restored.transition(app: "a", platform: "IOS", state: "2/" + state)
      precondition((event == nil) == (index == 0))
      if let event {
        precondition(restored.accept(event, options: choices, now: now))
        restored = try JSONDecoder().decode(AlertHistory.self, from: JSONEncoder().encode(restored))
        precondition(!restored.accept(event, options: choices, now: now))
      }
      precondition(restored.transition(app: "a", platform: "IOS", state: "2/" + state) == nil)
    }
    for kind in AlertKind.allCases {
      let event = AlertEvent(kind: kind, date: periods.week)
      precondition(restored.accept(event, options: choices, now: now))
      precondition(!restored.accept(event, options: choices, now: now))
    }
    precondition(AlertOptions.digest("team1") != AlertOptions.digest("team2"))
    print("Opt-in, application scope, review identity, version transitions, all six categories, week boundary and persisted deduplication passed")
  }
}
