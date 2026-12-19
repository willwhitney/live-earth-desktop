import AppKit

// AppKit addresses the current Space on each display. Keep a small, windowless
// agent alive so a newly visible desktop gets the last frame without waiting
// for the next satellite pass.
@MainActor
final class DesktopAgent: NSObject {
  let source: Source
  private let restore: () throws -> Bool
  private let refresh: () async throws -> Void
  private var scheduled: Timer?
  private var transition: Timer?
  private var refreshing = false
  private var pending = false

  init(
    source: Source, restore: @escaping () throws -> Bool,
    refresh: @escaping () async throws -> Void
  ) {
    self.source = source
    self.restore = restore
    self.refresh = refresh
  }

  func run() {
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)
    observe(workspace: NSWorkspace.shared.notificationCenter, application: .default)
    sync(forceRefresh: true)
    schedule()
    app.run()
  }

  func observe(workspace: NotificationCenter, application: NotificationCenter) {
    workspace.addObserver(
      self, selector: #selector(desktopChanged),
      name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
    workspace.addObserver(
      self, selector: #selector(woke),
      name: NSWorkspace.didWakeNotification, object: nil)
    application.addObserver(
      self, selector: #selector(desktopChanged),
      name: NSApplication.didChangeScreenParametersNotification, object: nil)
  }

  static func nextCheck(after now: Date, source: Source, calendar: Calendar = .current) -> Date {
    let minutes = source == .sentinel ? 360 : 10
    let local = calendar.dateComponents([.hour, .minute], from: now)
    let minuteOfDay = (local.hour ?? 0) * 60 + (local.minute ?? 0)
    let next = ((minuteOfDay / minutes + 1) * minutes) % 1440
    return calendar.nextDate(
      after: now, matching: DateComponents(hour: next / 60, minute: next % 60, second: 0),
      matchingPolicy: .nextTime) ?? now.addingTimeInterval(Double(minutes * 60))
  }

  private func schedule() {
    scheduled?.invalidate()
    let timer = Timer(
      fireAt: Self.nextCheck(after: Date(), source: source), interval: 0,
      target: self, selector: #selector(check), userInfo: nil, repeats: false)
    RunLoop.main.add(timer, forMode: .common)
    scheduled = timer
  }

  @objc private func check() {
    schedule()
    sync(forceRefresh: true)
  }

  @objc private func woke() {
    let overdue = scheduled.map { $0.fireDate <= Date() } ?? true
    schedule()
    sync(forceRefresh: overdue)
  }

  @objc private func desktopChanged() {
    // Display reconfiguration and Space transitions may send several notifications.
    transition?.invalidate()
    transition = Timer.scheduledTimer(
      timeInterval: 0.3, target: self,
      selector: #selector(activate), userInfo: nil, repeats: false)
  }

  @objc private func activate() { sync(forceRefresh: false) }

  func sync(forceRefresh: Bool) {
    do {
      if try restore(), !forceRefresh { return }
    } catch {
      log(error)
      if !forceRefresh { return }
    }
    if refreshing {
      pending = true
      return
    }
    refreshing = true
    Task {
      do { try await refresh() } catch { log(error) }
      refreshing = false
      if pending {
        pending = false
        sync(forceRefresh: false)
      }
    }
  }

  private func log(_ error: Error) {
    FileHandle.standardError.write(Data("\(Date()) live-earth: \(error)\n".utf8))
  }
}
