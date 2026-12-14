export async function check(trial = false) {
  const W = WebAssembly;
  const requireTrue = (ok, label) => { if (!ok) throw Error(label); };
  const rejects = async (pending, expected, label) => {
    try { await pending; }
    catch (e) {
      if (typeof expected === 'function' ? e instanceof expected : e === expected) return;
      throw Error(label + ': ' + e);
    }
    throw Error(label + ': resolved');
  };
  const reply = value => ({ arrayBuffer() { return value; } });
  const header = new Uint8Array([0,97,115,109,1,0,0,0]);
  // Import m.f and re-export it without executing any start function.
  const binary = new Uint8Array([...header,1,5,1,96,0,1,127,2,7,1,1,109,1,102,0,0,7,5,1,1,102,0,0]);
  let tick = 0;
  const events = [];
  const source = { arrayBuffer() {
    requireTrue(this === source, 'receiver');
    events.push('body' + tick);
    return binary.buffer;
  }};
  const compiling = W.compileStreaming(reply(header)).then(module => {
    requireTrue(tick === 6 && module instanceof W.Module, 'compile timing ' + tick);
  });
  const pending = W.instantiateStreaming(source, { get m() {
    events.push('import' + tick);
    return { f: () => 33 };
  }});
  requireTrue(events.length === 0, 'source must be awaited');
  const done = pending.then(pair => {
    events.push('done' + tick);
    requireTrue(pair.module instanceof W.Module && pair.instance.exports.f() === 33, 'stream import');
  });
  function clock() { if (++tick < 10) Promise.resolve().then(clock); }
  clock();
  await Promise.all([done, compiling]);
  requireTrue(events.join() === 'body1,import3,done6', 'stream timing ' + events.join());
  let reads = 0;
  const raw = binary.slice();
  const direct = W.instantiate(raw, { get m() { reads++; return { f: () => 22 }; } });
  raw[0] = 9;
  requireTrue(reads === 1 && (await direct).instance.exports.f() === 22, 'direct synchronous capture');
  const words = new Uint16Array(10);
  const window = words.subarray(1,9);
  window.set(header);
  window[0] = 256;
  Object.defineProperty(window, 'length', {value: 2 ** 31});
  Object.defineProperty(window, Symbol.iterator, {get() { throw Error('iterator'); }});
  const started = W.compileStreaming(Promise.resolve(reply(Promise.resolve(window))));
  requireTrue(await started instanceof W.Module, 'typed array conversion');
  await rejects(W.compile(window), W.CompileError, 'direct raw span');
  requireTrue(await W.compile(new DataView(header.buffer)) instanceof W.Module, 'direct data view');
  const marker = Error('synthetic');
  for (const op of [W.compileStreaming, W.instantiateStreaming]) {
    await rejects(op(Promise.reject(marker)), marker, 'source rejection');
    await rejects(op({arrayBuffer(){ throw marker; }}), marker, 'read exception');
    await rejects(op({arrayBuffer(){ return Promise.reject(marker); }}), marker, 'body rejection');
    await rejects(op({}), TypeError, 'missing reader');
    await rejects(op(reply(new DataView(header.buffer))), W.CompileError, 'data view');
    await rejects(op(reply(new BigInt64Array(1))), TypeError, 'bigint');
    const detached = header.slice();
    detached.buffer.transfer();
    await rejects(op(reply(detached)), TypeError, 'detached');
  }
  await rejects(W.instantiateStreaming(reply(binary), { get m(){ throw marker; } }), marker, 'import exception');
  await rejects(W.instantiateStreaming(reply(binary), {m:{}}), W.LinkError, 'missing function');
  // Keylane-specific restrictions.
  const limit = (trial ? 16 : 1) * 1024 * 1024;
  const large = new Uint16Array(limit / 2 + 1);
  const fake = { get length(){ throw marker; }, get [Symbol.iterator](){ throw marker; } };
  for (const op of [W.compileStreaming, W.instantiateStreaming]) {
    for (const value of [large, large.buffer, new DataView(large.buffer)]) {
      Object.defineProperty(value, 'byteLength', {value: 8});
      await rejects(op(reply(value)), RangeError, 'pre-conversion limit');
    }
    await rejects(op(reply(large.subarray(1))), W.CompileError, 'inclusive limit');
    await rejects(op(reply(fake)), trial ? marker : TypeError, 'sequence conversion');
    await rejects(op(reply(new W.Module(header))), TypeError, 'no module overload');
  }
  large.set(header,1);
  requireTrue(await W.compileStreaming(reply(large.subarray(1,9))) instanceof W.Module, 'bounded subview');
}
