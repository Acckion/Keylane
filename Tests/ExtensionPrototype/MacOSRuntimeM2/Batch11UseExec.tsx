import React, { useEffect, useMemo, useState } from "react";
import { Action, ActionPanel, Detail } from "@raycast/api";
import { useExec, __fixtureManualViewRequest } from "@raycast/utils";
import viewRuntime from "@keylane/reviewed-view";
import { makeUseExecPrototype } from "./Batch11UseExecPrototype.mjs";

let permit = {};
let calls = 0;
let aborted = 0;
let parses = 0;
let finish;
let refreshFixture;
const useFixtureExec = makeUseExecPrototype({
  useManualViewRequest: __fixtureManualViewRequest,
  useMemo,
  page: viewRuntime.useAIPage,
  isAction: viewRuntime.isAIAction,
  authorization: () => permit,
  fixture(text, signal) {
    calls++;
    signal.addEventListener("abort", () => {
      aborted++;
      refreshFixture();
    });
    // Keep the reply pending after abort to verify that a late result is ignored.
    return new Promise(resolve => { finish = result => resolve({ stdout: text, stderr: "", exitCode: 0, ...result }); });
  },
});

function Fixture({ text, change, remount, refresh }) {
  const unavailable = useExec("fixture-text", [text], { execute: true });
  if (!unavailable.error?.message.includes("unavailable") || unavailable.isLoading) {
    throw new Error("The public hook allowed execution");
  }
  const result = useFixtureExec("fixture-text", [text], { execute: true,
    parseOutput: ({ stdout }) => { parses++; return "parsed:" + stdout; },
  });
  const unsupported = useFixtureExec("fixture-text", [text], { execute: true, shell: true });
  if (!unsupported.error?.message.includes("Unsupported fixture")) throw new Error("Fixture accepted shell options");
  useEffect(() => { void result.revalidate(); }, []);
  const status = result.error?.message ?? result.data ?? (result.isLoading ? "loading" : "idle");
  return <Detail markdown={[calls, aborted, parses, text, status].join("|")} actions={<ActionPanel>
    <Action title="Run" onAction={() => { void result.revalidate(); void result.revalidate(); }} />
    <Action title="Success" onAction={() => finish?.({})} />
    <Action title="Failure" onAction={() => finish?.({ exitCode: 1 })} />
    <Action title="Timeout" onAction={() => finish?.({ timedOut: true })} />
    <Action title="Change" onAction={change} />
    <Action title="Unmount" onAction={remount} />
    <Action title="Revoke" onAction={() => { permit = undefined; refresh(); }} />
    <Action title="Restore" onAction={() => { permit = {}; refresh(); }} />
  </ActionPanel>} />;
}

export default function Command() {
  const [text, setText] = useState("first");
  const [mounted, setMounted] = useState(true);
  const [, setEpoch] = useState(0);
  refreshFixture = () => setEpoch(n => n + 1);
  if (!mounted) return <Detail markdown={[calls, aborted, parses, "unmounted"].join("|")} actions={<ActionPanel>
    <Action title="Success" onAction={() => finish?.({})} />
    <Action title="Remount" onAction={() => setMounted(true)} />
  </ActionPanel>} />;
  return <Fixture text={text} change={() => setText("second")} remount={() => setMounted(false)}
    refresh={refreshFixture} />;
}
