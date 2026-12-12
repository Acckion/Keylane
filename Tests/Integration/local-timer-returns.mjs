// Timer callback return values are not a continuation protocol.
export async function check() {
  let reads = 0;
  const result = Object.defineProperty({}, "then", { get() {
    reads++;
    throw new Error("timer inspected a returned object");
  }});
  for (const run of [setTimeout, setInterval, setImmediate]) {
    await new Promise(resolve => {
      const id = run(() => {
        clearInterval(id);
        setImmediate(resolve);
        return result;
      });
    });
    if (reads) throw new Error("unexpected then getter");
  }
}
