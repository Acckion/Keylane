// Synthetic clock delivery in View and granted short timers in No-View.
export async function check() {
  if (setTimeout.length !== 2 || setInterval.length !== 2 || setImmediate.length !== 1)
    throw Error('timer arity');
  for (const schedule of [setTimeout, setImmediate, setInterval]) {
    const repeated = schedule === setInterval;
    const payload = {};
    await new Promise((resolve, reject) => {
      let first, count = 0;
      function receive(arg) {
        if (!this || this.callback !== receive || this.repeats !== repeated ||
            this.args[0] !== payload || arg !== payload || (first && first !== this)) {
          reject(Error('timer callback receiver'));
          return;
        }
        first = this;
        this.repeat = !repeated;
        this.ms = 1;
        if (++count === (repeated ? 2 : 1)) {
          if (repeated) clearInterval(id);
          resolve();
        }
      }
      const id = schedule === setImmediate ? schedule(receive, payload) : schedule(receive, undefined, payload);
    });
  }
}
