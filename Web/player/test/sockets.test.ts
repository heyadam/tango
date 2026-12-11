import assert from "node:assert/strict";
import { test } from "node:test";
import { MOST_WAITING, Sockets } from "../src/sockets.ts";

/** A browser WebSocket's behaviour: send throws while CONNECTING, as browsers do. */
class FakeSocket {
  static made: FakeSocket[] = [];
  readyState = 0;
  binaryType = "blob";
  sent: string[] = [];
  closed = false;
  onopen: (() => void) | null = null;
  onmessage: ((e: { data: unknown }) => void) | null = null;
  onclose: ((e: { code: number; reason: string }) => void) | null = null;
  readonly url: string;
  constructor(url: string) {
    this.url = url;
    FakeSocket.made.push(this);
  }
  send(text: string): void {
    if (this.readyState !== 1) throw new Error("InvalidStateError: Still in CONNECTING state.");
    this.sent.push(text);
  }
  close(): void {
    this.closed = true;
    this.readyState = 3;
  }
  open(): void {
    this.readyState = 1;
    this.onopen?.();
  }
}

function hub() {
  FakeSocket.made = [];
  const told: Array<[string, number, string]> = [];
  let inside = false;
  const sockets = new Sockets((id, kind, text) => {
    // Never told while the import that asked is still running.
    assert.equal(inside, false, "told inside the call that asked");
    told.push([id, kind, text]);
  }, FakeSocket as unknown as typeof WebSocket);
  const call = (request: Parameters<Sockets["handle"]>[0]) => {
    inside = true;
    try {
      sockets.handle(request);
    } finally {
      inside = false;
    }
  };
  return { sockets, told, call };
}

const tick = () => new Promise<void>((r) => setTimeout(r, 0));

test("a message sent before the socket opens waits for it, and goes in order once open", async () => {
  const { told, call } = hub();
  call({ id: "a", action: "connect", url: "wss://example.com/x" });
  call({ id: "a", action: "send", text: "one" });
  call({ id: "a", action: "send", text: "two" });
  await tick();
  const socket = FakeSocket.made[0]!;
  assert.deepEqual(socket.sent, []);
  assert.deepEqual(told, []);
  socket.open();
  assert.deepEqual(socket.sent, ["one", "two"]);
  assert.deepEqual(told, [["a", 0, ""]]);
});

test("a send that fails closes the browser's socket and tells the engine after the call", async () => {
  const { sockets, told, call } = hub();
  call({ id: "a", action: "connect", url: "wss://example.com/x" });
  const socket = FakeSocket.made[0]!;
  socket.open();
  socket.send = () => {
    throw new Error("broken");
  };
  call({ id: "a", action: "send", text: "x" });
  assert.equal(socket.closed, true);
  assert.equal(sockets.count, 0);
  assert.deepEqual(told, [["a", 0, ""]]);
  await tick();
  assert.deepEqual(told, [["a", 0, ""], ["a", 3, "broken"]]);
  // Its later close event tells nothing more.
  socket.onclose?.({ code: 1006, reason: "" });
  assert.equal(told.length, 2);
});

test("the waiting queue is bounded: past it the socket fails and is closed", async () => {
  const { sockets, told, call } = hub();
  call({ id: "a", action: "connect", url: "wss://example.com/x" });
  for (let i = 0; i <= MOST_WAITING; i++) call({ id: "a", action: "send", text: String(i) });
  assert.equal(FakeSocket.made[0]!.closed, true);
  assert.equal(sockets.count, 0);
  await tick();
  assert.equal(told.length, 1);
  assert.equal(told[0]![1], 3);
});

test("a bad address fails later, not inside the call; close and dispose close the browser's sockets", async () => {
  const { sockets, told, call } = hub();
  call({ id: "bad", action: "connect", url: "http://example.com" });
  assert.deepEqual(told, []);
  await tick();
  assert.deepEqual(told, [["bad", 3, "That is not a ws or wss address."]]);
  call({ id: "a", action: "connect", url: "ws://example.com" });
  call({ id: "a", action: "close" });
  assert.equal(FakeSocket.made[0]!.closed, true);
  call({ id: "b", action: "connect", url: "ws://example.com" });
  sockets.dispose();
  assert.equal(FakeSocket.made[1]!.closed, true);
  FakeSocket.made[1]!.open();
  assert.equal(told.length, 1);
});
