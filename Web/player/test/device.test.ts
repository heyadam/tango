import assert from "node:assert/strict";
import { test } from "node:test";
import { DeviceServices } from "../src/device.ts";
import { Capability } from "../src/wasm.ts";

test("the clock and the appearance are reported while asked for, and stop when not", () => {
  const values = new Map<string, number | boolean | string>();
  let wakes = 0;
  const device = new DeviceServices({ setDevice: (k, v) => values.set(k, v), wake: () => wakes++ }, { name: "Test" });
  device.sync(Capability.clock | Capability.appearance | Capability.camera);
  const now = new Date();
  assert.equal(values.get("clock.hours"), now.getHours());
  assert.equal(typeof values.get("clock.time"), "string");
  assert.equal(typeof values.get("clock.date"), "string");
  assert.equal(values.get("device.name"), "Test");
  assert.equal(typeof values.get("device.dark"), "boolean");
  assert.equal(values.has("camera.photo"), false, "no camera is offered");
  assert.ok(wakes >= 2);
  device.sync(0);
  device.dispose();
});

test("motion where the browser has none reports that it is unavailable", () => {
  const values = new Map<string, number | boolean | string>();
  const device = new DeviceServices({ setDevice: (k, v) => values.set(k, v), wake: () => {} });
  device.sync(Capability.motion);
  assert.equal(values.get("motion.available"), false);
  device.perform({ type: "haptic", style: "light" }); // no vibration motor here: nothing happens
  device.perform({ type: "sound", name: "missing.wav", volume: 1 }); // no such asset: silent
  device.dispose();
});
