import Foundation

struct Timeline {
    private var events: [Event] = []

    mutating func append(_ event: Event) {
        events.append(event)
    }

    // Keep playback in capture order.
    var playback: [Event] {
        events.sorted {
            $0.timestamp < $1.timestamp
        }
    }
}
