extension PatchGuide {
    /// The WebSocket patch's guide, beside Network Request's in the Data category.
    static let sockets: [String: PatchGuide] = [
        "webSocket": PatchGuide(
            "Keeps a connection open to a server that sends messages whenever it has them: a chat, live prices, a game's moves. It connects when the prototype starts (or when Connect pulses), sends Message whenever Send pulses, and outputs each message that comes, one a frame, as JSON when it is JSON and always as text. Connected, Failed and Error show how the connection is. Use wss for a server on the internet, as a Network Request uses https. Pictures made by the agent and the gallery never connect.",
            tip: "A Text Field's Submitted into Send and its text into Message; Last Message through a JSON Value into a Text view, and Received into a JavaScript patch that keeps every message for a chat.",
            inputs: [
                "url": "The address to connect to, starting ws:// or wss://.",
                "message": "The text to send, usually JSON. Nothing is sent while it is empty.",
                "send": "A pulse sends Message.",
                "connect": "A pulse connects again, closing the connection there was.",
                "auto": "Whether to connect as soon as the prototype starts.",
                "close": "A pulse closes the connection.",
                "headers": "Headers to send when connecting, one per line as Name: value, or a JSON object.",
            ],
            outputs: [
                "connecting": "On while the connection is being made.",
                "connected": "On while the connection is open.",
                "lastMessage": "The last message that came, as JSON.",
                "text": "The last message that came, as plain text.",
                "received": "Pulses when a message comes.",
                "failed": "Pulses when the connection could not be made, broke or was refused by the server, or Send had nothing open to send on.",
                "error": "What went wrong, in words.",
            ],
            tags: ["websocket", "socket", "ws", "wss", "realtime", "real-time", "live", "stream", "push", "chat", "messages", "subscribe", "server", "connection", "urlsession"]
        ),
    ]
}
