import Testing
@testable import Tidepool

@Test func orderedByTimestamp() {
    var timeline = Timeline()
    timeline.append(Event(label: "stop", timestamp: 2))
    timeline.append(Event(label: "start", timestamp: 1))
    #expect(timeline.playback.first?.timestamp == 1)
}
