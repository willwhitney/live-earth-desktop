import AppKit
import Testing

@testable import LiveEarth

@Test func studioDisplayLayouts() throws {
  let studio = try Layout(width: 5120, height: 2880, top: 48)
  #expect(try studio.atLeast5K() == studio)
  #expect(try Layout(width: 2560, height: 1440, top: 24).atLeast5K() == studio)
  #expect(try Layout(width: 1440, height: 2560).atLeast5K() == Layout(width: 2880, height: 5120))
  let laptop = try Layout(width: 3600, height: 2338, top: 78).atLeast5K()
  #expect(laptop.width == 5120)
  #expect(laptop.height > 2880)
  let large = try Layout(width: 6016, height: 3384)
  #expect(try large.atLeast5K() == large)
  #expect(try Source.westCoast.fixedLayout() == Layout(width: 6804, height: 4419))
}

@Test @MainActor func refreshSchedule() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
  let midnight = Date(timeIntervalSince1970: 0)
  for (source, minutes) in [(Source.east, 10), (.west, 10), (.westCoast, 10), (.sentinel, 360)] {
    for minute in stride(from: 0, to: 1440, by: minutes) {
      let start = midnight.addingTimeInterval(Double(minute * 60))
      let expected = start.addingTimeInterval(Double(minutes * 60))
      #expect(DesktopAgent.nextCheck(after: start, source: source, calendar: calendar) == expected)
      #expect(
        DesktopAgent.nextCheck(
          after: expected.addingTimeInterval(-1), source: source, calendar: calendar) == expected)
    }
  }
}

@Test @MainActor func restoresOnSpaceAndDisplayNotifications() async throws {
  let workspace = NotificationCenter()
  let application = NotificationCenter()
  var restores = 0
  var downloads = 0
  let agent = DesktopAgent(
    source: .westCoast,
    restore: {
      restores += 1
      return true
    }, refresh: { downloads += 1 })
  agent.observe(workspace: workspace, application: application)
  workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
  workspace.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
  try await Task.sleep(for: .milliseconds(600))
  #expect(restores == 1)
  application.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
  try await Task.sleep(for: .milliseconds(600))
  #expect(restores == 2)
  #expect(downloads == 0)
  agent.sync(forceRefresh: true)
  for _ in 0..<100 where downloads == 0 { await Task.yield() }
  #expect(downloads == 1)
}
