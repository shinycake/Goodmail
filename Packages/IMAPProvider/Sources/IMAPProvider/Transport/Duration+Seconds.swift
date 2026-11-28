import Foundation

extension Duration {
    /// The whole duration in seconds, its fraction of a second included, as `URLSessionStreamTask` takes a timeout.
    /// The task reads 0 as no timeout at all, which is what a wait of under a second becomes without its fraction.
    var inSeconds: TimeInterval {
        TimeInterval(components.seconds) + TimeInterval(components.attoseconds) / 1e18
    }
}
