import Foundation

struct ImageRequest {
  let source: Source
  let previous: Validators?
  var window: ClosedRange<Date>?

  func fetch(using imagery: Imagery) async throws -> Frame? {
    try await imagery.fetch(source, matching: previous, capturedDuring: window)
  }
}

extension Source {
  // Resolve the preset before choosing a renderer, file extension or display layout.
  // A nil frame always refers to the selected source's own cached wallpaper.
  @MainActor
  func select(
    now: Date = Date(), cached: (Source) throws -> Validators? = { _ in nil },
    fetch: (ImageRequest) async throws -> Frame?
  ) async throws -> (source: Source, frame: Frame?) {
    if self == .sfBest {
      let window = now.addingTimeInterval(-24 * 60 * 60)...now
      func recent(_ validators: Validators) -> Bool {
        guard let date = validators.captured.flatMap(Sentinel.captureDate) else { return false }
        return window.contains(date)
      }
      let previous = try cached(.sentinel).flatMap { recent($0) ? $0 : nil }
      do {
        let request = ImageRequest(source: .sentinel, previous: previous, window: window)
        if let frame = try await fetch(request), recent(frame.validators) {
          return (.sentinel, frame)
        }
      } catch {
        if error is CancellationError || Task.isCancelled { throw error }
        // A catalog or tile outage should not displace a still-fresh Sentinel image.
      }
      if previous != nil { return (.sentinel, nil) }
    }
    let source: Source = self == .sfBest ? .california : self
    let request = try ImageRequest(source: source, previous: cached(source))
    return (source, try await fetch(request))
  }
}
