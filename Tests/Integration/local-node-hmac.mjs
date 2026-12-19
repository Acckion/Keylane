import { createHmac } from 'node:crypto';
import { Buffer } from 'node:buffer';

const abc = '342e519ce0ad6c03a36b98eeb3f1d130db4813b9df4d1160eda488d712dc78ee';
const emptyKey = 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';
function equal(label, got, want) {
  if (got !== want) throw Error(label + ': got ' + String(got) + ', expected ' + String(want));
}
function rejects(label, f, type, code) {
  try { f(); } catch (error) {
    equal(label, error.name, type);
    if (code) equal(label, error.code, code);
    return;
  }
  throw Error(label + ': unexpectedly accepted');
}
const fresh = () => createHmac('sha256', 'k');

export function common() {
  trialBehavior();
  for (const [algorithm, expected] of [
    ['M-D5','75972c9c6569f2f407752ddb02ac79de'],
    ['SHA-1','f9bef091fe00d9f5128593836dba99e193f08174'],
    ['sHa-256',abc],
    ['sha384','d9a50eb061a93559f2f6be2b1ad341829beae2cc8ee6984e652f0433c40864c8a2fbed044bcbbb98d4b43e4925ece2b5'],
    ['SHA-512','bb9ec7701f7de8a362d775b9bfcb61a474bf8bf69d5dbee0689a4b284bc59a54ffd1cfdc05151759afd97ffd1a255b3849ce775ea4be799a65e6a19ac97e2ade']
  ]) {
    const h = createHmac(algorithm, 'k');
    equal(algorithm + ' chain', h.update('a'), h);
    equal(algorithm, h.update('bc').digest('hex'), expected);
  }
  const key = Buffer.from([0,0,0]), data = Buffer.from([0,0,98,99,0]);
  key[1] = 107;
  const h = createHmac('sha256', key.subarray(1,2));
  key[1] = 1;
  data[1] = 97;
  h.update(data.subarray(1,4));
  data[1] = 2;
  const raw = h.digest();
  equal('Buffer result', Buffer.isBuffer(raw), true);
  equal('key and data snapshot', raw.toString('hex'), abc);
  raw[0] ^= 255;
  equal('repeat', h.digest('hex'), abc);
  equal('base64', h.digest('base64'), 'NC5RnOCtbAOja5jus/HRMNtIE7nfTRFg7aSI1xLceO4=');
  equal('base64url', h.digest('base64url'), 'NC5RnOCtbAOja5jus_HRMNtIE7nfTRFg7aSI1xLceO4');
  equal('append after digest', h.update('d').digest('hex'), '756d7c2af4fae2338eb66fcb2eea2a6a4bf5b8ec75a0561b967ce1c215ba740f');
  equal('no data', fresh().digest('hex'), '8bb990c40a7d61cb97597a942125025be50ac8beb74436e3735b98893a7f6620');
  for (const [value, mode, answer] of [
    ['61:62 63f','hex',abc], ['YWJj','base64',abc], ['_w','base64url','bef8a8bb6c6ac27eb1b22749cffef0d17a03cc445e7992912aeb7e96e947f4dc'],
    ['ÿ','latin1','bef8a8bb6c6ac27eb1b22749cffef0d17a03cc445e7992912aeb7e96e947f4dc'],
    ['名🌍','utf-8','6141114f690e0960b92a8a26958351c79c5fced8a9d3bb82ab9923e3532e380b'],
    ['ab','ucs-2','e7b2a4b79cd6fb63db60115ffaf567adf2880bd7ab5a27152f0552f70166ca36'],
    ['61:'.repeat(90000),'hex','905bbd94201892df7bf39a1935afb610611d19d7ce5b6841c112e6c9e1abf66f']
  ]) equal(mode, fresh().update(value, mode).digest('hex'), answer);
  const view = Uint8Array.of(0,97,98,99,0);
  const v = createHmac('sha256', {type:'Buffer',data:[107]}).update(new DataView(view.buffer,1,3));
  view.fill(0);
  equal('DataView snapshot', v.digest('hex'), abc);
  equal('arrays', createHmac('sha256',[107]).update([97,98,99]).digest('hex'), abc);
  const invalid = createHmac('sha224','k').update('abc');
  rejects('deferred algorithm error', () => invalid.digest(), 'Error','ENOSYS');
  const partial = fresh().update('a');
  for (const bad of [null, undefined, false, 42, {}, {type:'Buffer', data:'abc'}]) {
    rejects('key', () => createHmac('sha256',bad), 'TypeError');
    rejects('data', () => partial.update(bad), 'TypeError');
  }
  equal('recover after bad data', partial.update('bc').digest('hex'), abc);
}
export async function check() {
  common();
  for (const key of ['', Buffer.alloc(0), [], new ArrayBuffer(0)]) {
    equal('trial empty-key digest',createHmac('sha256',key).update('abc').digest('hex'),emptyKey);
  }
  const longKey = new Uint8Array(262145).fill(97);
  const signed = createHmac('sha256', longKey);
  longKey.fill(0);
  equal('large key snapshot and message', signed.update('b'.repeat(262145)).digest('hex'),
    '1bd1a2c1989ebee302df1ffa45762995998f7a3dcaf4fd97c0a3a5cd6b03bf21');
  equal('large encoded input', fresh().update('62'.repeat(262145), 'hex').digest('hex'),
    'dd47c2bbd9ba37ce56214df741480f76a83b0b6eb204351065c84054fb93d620');
  rejects('key cap', () => createHmac('sha256', new Uint8Array(1048577)), 'RangeError');
  const capped = fresh().update(new Uint8Array(1048576));
  rejects('cumulative cap', () => capped.update('a'), 'RangeError');
  rejects('encoded cap', () => fresh().update(':'.repeat(2097153),'hex'), 'RangeError');
}

function trialBehavior() {
  const k = Uint8Array.of(107), data = Uint8Array.of(97,98,99);
  const live = createHmac('sha256', k.buffer).update(data.buffer);
  k[0] = 0;
  equal('raw key snapshot', live.digest('hex'), abc);
  data[0] = 100;
  equal('mutable raw data', live.digest('hex'), fresh().update('dbc').digest('hex'));
  data[0] = 97;
  equal('raw data restored', live.digest('hex'), abc);
  const mixed = fresh().update('a').update(data.buffer).update('b');
  data[0] = 100;
  equal('mixed chunks', mixed.digest('hex'), fresh().update('adbcb').digest('hex'));
  for (const enc of ['bogus','h-ex','UTF_16LE','base_64']) {
    equal('fallback '+enc, fresh().update('abc',enc).digest('hex'), abc);
    equal('result '+enc, fresh().update('abc').digest(enc), fresh().update('abc').digest('utf8'));
  }
  equal('ascii input', fresh().update('ÿ','ascii').digest('hex'), 'bef8a8bb6c6ac27eb1b22749cffef0d17a03cc445e7992912aeb7e96e947f4dc');
  equal('ascii output', fresh().digest('ascii'), fresh().digest('latin1'));
}
