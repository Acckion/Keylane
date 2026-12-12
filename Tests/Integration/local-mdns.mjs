// Synthetic guest only. No OS socket or resolver.
import udp from "dgram";
import alias from "node:dgram";
import { Buffer } from "node:buffer";

function expect(value, label) {
  if (!value) throw new Error("mDNS: " + label);
}

export async function check() {
  expect(udp === alias && !udp.Socket.prototype.connect, "virtual aliases only");
  const tick = () => new Promise(resolve => setTimeout(resolve, 0));
  const events = [], replies = [];
  const socket = udp.createSocket({ type: "udp4" }, (bytes, source) => {
    events.push("message");
    replies.push([bytes, source]);
  });
  expect(socket instanceof alias.Socket && socket.address().port === 5353, "initial address");
  expect(socket.unref().ref() === socket, "reference methods");
  socket.on("listening", () => events.push("listen"));
  expect(socket.bind(54321, () => events.push("bound")) === socket && !events.length, "bind");
  await tick();
  const addr = socket.address();
  expect(events.join() === "listen,bound" && addr.family === "IPv4" &&
    addr.port === 54321 && addr.address === "0.0.0.0", "listening");
  socket.addMembership("224.0.0.251");
  const header = "abcd00000001000000000000";
  const name = "0766697874757265056c6f63616c00";
  const a = name + "00010001";
  const packet = hex => Buffer.from(hex, "hex");
  const sent = error => events.push(error === null ? "sent" : "failed");
  function send(query, port = 5353, length = query.length) {
    const padded = Buffer.concat([packet("dead"), query, packet("beef")]);
    return socket.send(padded, 2, length, port, "224.0.0.251", sent);
  }
  for (const question of [a, name + "00ff8001"]) {
    events.length = 0;
    expect(send(packet(header + question)) === socket && events.join() === "sent", "send order");
    await tick();
    expect(events.join() === "sent,message" && replies.length === 1, "one reply");
    const [body, source] = replies.pop();
    const expected = "abcd84000001000100000000" + question + a + "000000780004c0000207";
    expect(Buffer.isBuffer(body) && body.toString("hex") === expected, "wire response");
    expect(source.address === "127.0.0.1" && source.port === 54321 &&
      source.family === "IPv4" && source.size === body.length, "source");
  }
  events.length = 0;
  let rejected = false;
  try { send(packet(header + a), 53); } catch (error) { rejected = error instanceof Error; }
  expect(rejected && !events.length, "non-mDNS port");
  const silent = ["abcd", header + "c00c00010001", header + name + "001c0001",
    header + name + "00010003", header + "076d697373696e67056c6f63616c0000010001"];
  for (const hex of silent) send(packet(hex));
  const valid = packet(header + a);
  send(valid, 5353, valid.length - 1);
  await tick();
  expect(events.join() === Array(silent.length + 1).fill("sent").join() && !replies.length, "silence");
  socket.dropMembership("224.0.0.251");
  events.length = 0;
  socket.on("close", () => events.push("close"));
  send(valid);
  expect(socket.close(() => events.push("closed")) === socket &&
    socket.close(() => events.push("duplicate")) === socket && events.join() === "sent", "close order");
  await tick();
  await tick();
  expect(events.join() === "sent,close,closed" && !replies.length, "cancel pending answer");
}
