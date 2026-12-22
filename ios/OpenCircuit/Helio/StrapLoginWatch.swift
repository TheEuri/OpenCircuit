import ZeppKit

/// Sees every login on the strap's link, other apps' included (ZEPP_PROTOCOL.md §4). Zepp shares this phone's
/// link to the strap and iOS hands every notification to both apps, but a login reply that isn't this app's
/// own changes nothing in `ZeppLink` and passes without a word. This reads the same bytes a second time, only
/// for that.
struct StrapLoginWatch {
    private var reassembler = ZeppChunkReassembler()

    /// The command each login reply answers (`10 <command> <status> …`, §4.3) among the messages that
    /// `notification` completed.
    mutating func replies(in notification: [UInt8]) -> [UInt8] {
        reassembler.accept(notification).compactMap { event in
            guard case .message(let message) = event, message.endpoint == ZeppEndpoint.authentication,
                  !message.encrypted, message.body.count >= 2,
                  message.body[0] == ZeppAuthenticator.responseMarker else { return nil }
            return message.body[1]
        }
    }
}
