import assert from "node:assert/strict";

const base = process.argv[2] ?? "http://127.0.0.1:8787";
const wsBase = base.replace(/^http/, "ws");
const room = (c) => c.repeat(64);

function open(id) {
  return new Promise((resolve, reject) => {
    const ws = new WebSocket(`${wsBase}/v1/room/${id}?role=test`);
    ws.binaryType = "arraybuffer";
    ws.inbox = [];
    ws.waiters = [];
    ws.onmessage = (e) => {
      const w = ws.waiters.shift();
      if (w) w(e.data);
      else ws.inbox.push(e.data);
    };
    ws.onopen = () => resolve(ws);
    ws.onerror = () => reject(new Error("could not open the room"));
  });
}

function next(ws, ms = 3000) {
  if (ws.inbox.length) return Promise.resolve(ws.inbox.shift());
  return new Promise((resolve, reject) => {
    const t = setTimeout(() => reject(new Error("nothing arrived")), ms);
    ws.waiters.push((d) => {
      clearTimeout(t);
      resolve(d);
    });
  });
}

const a = await open(room("a"));
const b = await open(room("a"));
assert.equal(await next(a), "peer");
assert.equal(await next(b), "peer");

b.send(new Uint8Array([1, 2, 3]));
assert.deepEqual([...new Uint8Array(await next(a))], [1, 2, 3]);
a.send(new Uint8Array(65536).fill(7));
const big = new Uint8Array(await next(b));
assert.equal(big.length, 65536);
assert.equal(big[65535], 7);

a.send("ignored");
b.send(new Uint8Array([9]));
assert.deepEqual([...new Uint8Array(await next(a))], [9]);

await assert.rejects(open(room("a")));

const c = await open(room("c"));
a.send(new Uint8Array([5]));
await assert.rejects(next(c, 800));

b.close();
assert.equal(await next(a), "gone");

const b2 = await open(room("a"));
assert.equal(await next(a), "peer");
assert.equal(await next(b2), "peer");

assert.equal((await fetch(`${base}/v1/room/${room("a")}`)).status, 426);
assert.equal((await fetch(`${base}/v1/room/short`)).status, 404);
assert.equal((await fetch(`${base}/v1/push/${room("a")}`, { method: "POST" })).status, 501);
const join = await fetch(`${base}/join`);
assert.equal(join.status, 200);
assert.match(await join.text(), /Join with a Link/);

for (const ws of [a, b2, c]) ws.close();
console.log("relay protocol ok");
