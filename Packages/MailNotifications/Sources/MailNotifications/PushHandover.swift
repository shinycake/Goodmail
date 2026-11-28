/// Which alert iOS gets for a push. The notification extension is handed the push with a handler that takes one alert
/// back, once, and the fetch and iOS's deadline race to it. This is that decision alone: `Content` is an alert and
/// `Handler` what takes it, so it knows none of iOS's types, and whoever holds it guards it and calls the handler it
/// returns.
public enum PushHandover<Content, Handler> {
    /// Nothing is claimed yet. The deadline shows `push` as it came.
    case waiting(push: Content, handler: Handler)
    /// The push's mail is claimed, so no later push or sync alerts for it. From now on the deadline shows `plain`,
    /// the newest thread's own alert, which only an alert for that thread replaces.
    case claimed(plain: Content, handler: Handler)
    /// An alert was handed over. Nothing more is.
    case delivered

    public init(push: Content, handler: Handler) {
        self = .waiting(push: push, handler: handler)
    }

    /// The mail the push announced is claimed, and `plain` is the alert of its newest thread.
    public mutating func claim(plain: Content) {
        guard case .waiting(_, let handler) = self else { return }
        self = .claimed(plain: plain, handler: handler)
    }

    /// Hands over the alert `content` makes of what the deadline would show: the push while nothing is claimed, the
    /// newest thread's plain alert after. Returns the handler with the alert for it, the first time only.
    public mutating func deliver(_ content: (Content) -> Content) -> (handler: Handler, alert: Content)? {
        switch self {
        case .waiting(let shown, let handler), .claimed(let shown, let handler):
            self = .delivered
            return (handler, content(shown))
        case .delivered:
            return nil
        }
    }

    /// Time is up, or the mail couldn't be fetched: hands over what the deadline shows, as it is.
    public mutating func expire() -> (handler: Handler, alert: Content)? {
        deliver { $0 }
    }
}
