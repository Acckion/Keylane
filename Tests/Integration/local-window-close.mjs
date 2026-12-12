// Run in View and No-View with a mock navigation.close grant. Expect four close
// effects: false, true, immediate:false, suspended:false. Trial expects four false.
import { closeMainWindow } from '@raycast/api';

export async function check() {
  for (const options of [null, [], { clearRootSearch: 1 }, { popToRootType: 'unknown' }]) {
    let rejected = false;
    try { await closeMainWindow(options); } catch { rejected = true; }
    if (!rejected) throw Error('Invalid window options accepted');
  }
  await closeMainWindow();
  await closeMainWindow({ clearRootSearch: true });
  await closeMainWindow({ popToRootType: 'immediate' });
  await closeMainWindow({ popToRootType: 'suspended' });
}
