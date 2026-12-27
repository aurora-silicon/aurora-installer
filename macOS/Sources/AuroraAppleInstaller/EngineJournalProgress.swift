#if os(macOS)
  import Foundation

  /// Advisory, one-way progress channel from the privileged helper to the app.
  ///
  /// The helper exports nothing new on the authoritative path:
  /// `ClosedEngineXPCService.submit` is unchanged and still carries the sealed
  /// transcript on its reply. This callback interface is opportunistic — a peer
  /// that does not implement it simply never receives a chunk, and the run is
  /// unaffected.
  @objc public protocol ClosedEngineProgressClient {
    /// One or more complete, newline-terminated NDJSON envelope lines in file
    /// order. Fire-and-forget: no reply block, so XPC never queues replies.
    func engineJournalDidAppend(_ completeLines: Data)

    /// Live advisory status detail for the active step, or nil to clear it.
    /// Fire-and-forget: no reply block.
    func engineStatusDetailDidUpdate(_ detail: String?)

    /// Advisory notification that a measured helper step began.
    /// Fire-and-forget: no reply block.
    func engineStepDidBegin(_ step: String)
  }

  public protocol EngineJournalProgressSink: Sendable {
    func journalDidAppend(_ completeLines: Data)
    func statusDetailDidUpdate(_ detail: String?)
    func stepDidBegin(_ step: String)
  }

  extension EngineJournalProgressSink {
    public func statusDetailDidUpdate(_ detail: String?) {}
    public func stepDidBegin(_ step: String) {}
  }

  /// Bridges the daemon-side tailer to the connected client proxy.
  public final class XPCJournalProgressSink: EngineJournalProgressSink,
    @unchecked Sendable
  {
    private let client: any ClosedEngineProgressClient

    public init(client: any ClosedEngineProgressClient) {
      self.client = client
    }

    public func journalDidAppend(_ completeLines: Data) {
      client.engineJournalDidAppend(completeLines)
    }

    public func statusDetailDidUpdate(_ detail: String?) {
      client.engineStatusDetailDidUpdate(detail)
    }

    public func stepDidBegin(_ step: String) {
      client.engineStepDidBegin(step)
    }
  }

  /// App-side exported object: hands forwarded lines, live status details, and
  /// helper step notifications to the UI closures.
  public final class EngineProgressClientRelay: NSObject,
    ClosedEngineProgressClient
  {
    private let handler: @Sendable (Data) -> Void
    private let statusDetailHandler: (@Sendable (String?) -> Void)?
    private let stepHandler: (@Sendable (String) -> Void)?

    public init(
      handler: @escaping @Sendable (Data) -> Void,
      statusDetail: (@Sendable (String?) -> Void)? = nil,
      step: (@Sendable (String) -> Void)? = nil
    ) {
      self.handler = handler
      self.statusDetailHandler = statusDetail
      self.stepHandler = step
    }

    public func engineJournalDidAppend(_ completeLines: Data) {
      handler(completeLines)
    }

    public func engineStatusDetailDidUpdate(_ detail: String?) {
      statusDetailHandler?(detail)
    }

    public func engineStepDidBegin(_ step: String) {
      stepHandler?(step)
    }
  }
#endif
