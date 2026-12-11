// WebSocket patches' sockets, the browser's (`WebSocketPatch` natively, over
// URLSessionWebSocketTask). As natively, a message sent before the socket is open waits for it
// (a bounded queue), and every failure closes the browser's socket. What the engine is told
// never reaches it inside the call that asked (an import called in the middle of a tick):
// `deliver` is only ever called from a later task (a socket's own events, or a microtask).

/** What the module hands the page for a WebSocket patch (`WebPlayer.socketJSON`). */
export interface SocketOut {
  id: string;
  action: "connect" | "send" | "close";
  url?: string;
  headers?: Record<string, string>;
  text?: string;
}

/** What the engine is told (`tango_socket_event`): 0 open, 1 message, 2 closed, 3 failed. */
export type SocketDeliver = (id: string, kind: 0 | 1 | 2 | 3, text: string) => void;

/** The most messages, and bytes of them, kept for a socket that is not open yet. */
export const MOST_WAITING = 256;
export const MOST_WAITING_BYTES = 1_000_000;

interface Entry {
  socket: WebSocket;
  opened: boolean;
  waiting: string[];
  waitingBytes: number;
}

const decoder = new TextDecoder();

export class Sockets {
  private readonly entries = new Map<string, Entry>();
  private readonly deliver: SocketDeliver;
  private readonly Socket: typeof WebSocket | null;
  private disposed = false;

  constructor(deliver: SocketDeliver, Socket: typeof WebSocket | null = typeof WebSocket !== "undefined" ? WebSocket : null) {
    this.deliver = deliver;
    this.Socket = Socket;
  }

  /** How many sockets are open or opening. */
  get count(): number {
    return this.entries.size;
  }

  handle(request: SocketOut): void {
    if (this.disposed) return;
    const id = request.id;
    switch (request.action) {
      case "send": {
        const entry = this.entries.get(id);
        if (!entry) return;
        const text = request.text ?? "";
        if (!entry.opened) {
          if (entry.waiting.length >= MOST_WAITING || entry.waitingBytes + text.length > MOST_WAITING_BYTES) {
            this.fail(id, entry, "Too many messages waited for the connection.");
            return;
          }
          entry.waiting.push(text);
          entry.waitingBytes += text.length;
          return;
        }
        this.send(id, entry, text);
        return;
      }
      case "close": {
        const entry = this.entries.get(id);
        this.entries.delete(id);
        if (entry) close(entry.socket);
        return;
      }
      case "connect":
        this.connect(id, request.url ?? "");
        return;
    }
  }

  /** Closes every socket; nothing is told anything after. */
  dispose(): void {
    this.disposed = true;
    this.closeAll();
  }

  /** Closes every socket (a restart): nothing is told about them. */
  closeAll(): void {
    for (const entry of this.entries.values()) close(entry.socket);
    this.entries.clear();
  }

  private connect(id: string, address: string): void {
    // A second connect for the same id replaces the first.
    const old = this.entries.get(id);
    if (old) {
      this.entries.delete(id);
      close(old.socket);
    }
    // Browsers send no headers of a page's own on the handshake: they are left out.
    let url: URL | null = null;
    try {
      url = new URL(address);
    } catch {
      url = null;
    }
    if (!url || (url.protocol !== "ws:" && url.protocol !== "wss:") || url.hostname === "") {
      this.later(id, 3, "That is not a ws or wss address.");
      return;
    }
    if (!this.Socket) {
      this.later(id, 3, "WebSockets are not available here.");
      return;
    }
    let socket: WebSocket;
    try {
      socket = new this.Socket(url.href);
    } catch (error) {
      this.later(id, 3, error instanceof Error ? error.message : "Could not connect.");
      return;
    }
    socket.binaryType = "arraybuffer";
    const entry: Entry = { socket, opened: false, waiting: [], waitingBytes: 0 };
    this.entries.set(id, entry);
    socket.onopen = () => {
      if (this.entries.get(id) !== entry) return;
      entry.opened = true;
      this.tell(id, 0, "");
      const waiting = entry.waiting;
      entry.waiting = [];
      entry.waitingBytes = 0;
      for (const text of waiting) if (!this.send(id, entry, text)) return;
    };
    socket.onmessage = (event: MessageEvent) => {
      if (this.entries.get(id) !== entry) return;
      const data: unknown = event.data;
      const text = typeof data === "string" ? data : data instanceof ArrayBuffer ? decoder.decode(new Uint8Array(data)) : String(data);
      this.tell(id, 1, text);
    };
    socket.onclose = (event: CloseEvent) => {
      if (this.entries.get(id) !== entry) return;
      this.entries.delete(id);
      const normal = event.code === 1000 || event.code === 1001 || event.code === 1005;
      if (entry.opened && normal) this.tell(id, 2, "");
      else if (!entry.opened) this.tell(id, 3, "Could not connect to the server.");
      else this.tell(id, 3, event.reason || `The server closed the connection (${event.code}).`);
    };
  }

  /** Sends on an open socket; a failure ends it (told later). False when it failed. */
  private send(id: string, entry: Entry, text: string): boolean {
    try {
      entry.socket.send(text);
      return true;
    } catch (error) {
      this.fail(id, entry, error instanceof Error ? error.message : "The message could not be sent.");
      return false;
    }
  }

  /** Ends a socket that failed: closed now, the engine told after the current call. */
  private fail(id: string, entry: Entry, words: string): void {
    if (this.entries.get(id) === entry) this.entries.delete(id);
    close(entry.socket);
    this.later(id, 3, words);
  }

  /** Tells the engine from a later microtask: never inside the import that asked. */
  private later(id: string, kind: 0 | 1 | 2 | 3, text: string): void {
    queueMicrotask(() => this.tell(id, kind, text));
  }

  private tell(id: string, kind: 0 | 1 | 2 | 3, text: string): void {
    if (this.disposed) return;
    this.deliver(id, kind, text);
  }
}

function close(socket: WebSocket): void {
  socket.onopen = null;
  socket.onmessage = null;
  socket.onclose = null;
  try {
    socket.close();
  } catch {
    // Already closing or closed.
  }
}
