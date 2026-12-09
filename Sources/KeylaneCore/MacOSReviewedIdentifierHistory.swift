import Foundation

/// The pinned UUID Generator history projection. Use the same installation
/// storage as the generators without granting preferences or paste access.
enum MacOSReviewedIdentifierHistory {
    static let commandID = "extension:raycast:jmaeso/uuid-generator/viewHistory"
    static let path = "src/viewHistory.tsx"

    static func permitsUnusedPreference(_ entry: RaycastStorePreferenceSchema.Entry) -> Bool {
        guard entry.id.scope == .extensionWide, entry.field.required != true else { return false }
        switch (entry.id.name, entry.field.type) {
        case ("upperCaseLetters", "checkbox"), ("defaultAction", "dropdown"): return true
        default: return false
        }
    }

    static let source = Data(#"""
    import { Action, ActionPanel, Clipboard, Icon, List, LocalStorage, Toast, confirmAlert, showToast } from '@raycast/api';
    import { useEffect, useState } from 'react';

    const historyKey = '\#(MacOSReviewedIdentifierGeneration.historyKey)';
    const types = new Set(['uuidV4', 'uuidV5', 'uuidV7', 'ulid', 'typeid']);
    const fail = title => showToast({ title, style: Toast.Style.Failure });

    export default function ViewHistory() {
      const [rows, setRows] = useState([]);
      const [status, setStatus] = useState('loading');

      useEffect(() => {
        let active = true;
        LocalStorage.getItem(historyKey).then(value => {
          const entries = value === undefined ? [] : typeof value === 'string' ? JSON.parse(value) : null;
          if (!Array.isArray(entries) || entries.some(entry => !entry || typeof entry.uuid !== 'string' ||
              !/^[A-Za-z0-9_-]{1,90}$/.test(entry.uuid) || !types.has(entry.type) ||
              typeof entry.timestamp !== 'string' || !Number.isFinite(Date.parse(entry.timestamp)))) {
            throw new Error('Invalid UUID history');
          }
          if (!active) return;
          setRows(entries.map((entry, index) => ({ id: 'history-' + index, entry })));
          setStatus('ready');
        }).catch(() => { if (active) setStatus('unavailable'); });
        return () => { active = false; };
      }, []);

      // Multiple v5 generations may have identical values and timestamps.
      // Delete the selected row identity, never all matches by UUID.
      async function deleteRow(id) {
        const next = rows.filter(row => row.id !== id);
        if (next.length === rows.length) return;
        await LocalStorage.setItem(historyKey, JSON.stringify(next.map(row => row.entry)));
        setRows(next);
      }

      async function clear() {
        if (!await confirmAlert({
          title: 'Clear History',
          message: 'This removes all UUID history from this installation.',
          icon: Icon.Trash,
          primaryAction: { title: 'Clear History', style: Action.Style.Destructive },
          dismissAction: { title: 'Cancel' },
        })) return;
        await LocalStorage.removeItem(historyKey);
        setRows([]);
      }

      async function copy(text) {
        try { await Clipboard.copy(text); }
        catch { await fail('Could Not Copy UUID History'); }
      }

      const latest = [...rows].reverse();
      const all = latest.map(row => row.entry.uuid).join('\r\n');
      return <List navigationTitle="View History" searchBarPlaceholder="Search UUID History" isLoading={status === 'loading'}>
        {status !== 'loading' && <List.EmptyView title={status === 'unavailable' ? 'Could Not Read UUID History' : 'No UUID History'} />}
        {latest.map(({ id, entry }) => <List.Item key={id} id={id} title={entry.uuid}
          accessories={[{ tag: entry.type, icon: Icon.Tag }, { date: new Date(entry.timestamp), icon: Icon.Clock }]}
          actions={<ActionPanel>
            <Action title="Copy to Clipboard" icon={Icon.Clipboard} onAction={() => copy(entry.uuid)} />
            {all.length <= \#(MacOSReviewedIdentifierGeneration.maximumClipboardBytes) &&
              <Action title="Copy All UUIDs" icon={Icon.Clipboard} onAction={() => copy(all)} />}
            <ActionPanel.Section>
              <Action title="Delete Entry" icon={Icon.Trash} style={Action.Style.Destructive}
                shortcut={{ modifiers: ['ctrl'], key: 'x' }} onAction={() => deleteRow(id)} />
              <Action title="Clear History" icon={Icon.Trash} style={Action.Style.Destructive}
                shortcut={{ modifiers: ['ctrl', 'shift'], key: 'x' }} onAction={clear} />
            </ActionPanel.Section>
          </ActionPanel>}
        />)}
      </List>;
    }
    """#.utf8)
}
