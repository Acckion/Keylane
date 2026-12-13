import {execSync, execFileSync} from 'child_process';
export function onEvent() {}
export default async function check() {
  const report = title => {
    if (keylane.toast) keylane.toast(title);
    return globalThis.menuTest ? {markdown:'',actions:[],menu:{visible:true,title,items:[]}} : {markdown:title,actions:[]};
  };
  if ('trialProcess' in keylane) throw Error('unexpected host bridge');
  for (const call of [() => execSync('keylane-invalid-command'), () => execFileSync('keylane-invalid-command', [])]) {
    try { call(); throw Error('unexpected execution'); }
    catch (e) { if (e.code !== 'EACCES') throw e; }
  }
  return report('DENIED');
}
