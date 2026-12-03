import React, { useEffect, useState } from "react";
import { Action, ActionPanel, Detail, useNavigation } from "@raycast/api";
import { useAI } from "@raycast/utils";

function Present({ render, rerender, hide }) {
  const [enabled, enable] = useState(false);
  const [prompt, setPrompt] = useState("first");
  const { data, error, isLoading, revalidate } = useAI(prompt, { execute: enabled, stream: false });
  const { push } = useNavigation();
  // Neither this effect, nor toggling execute, has sending authority.
  useEffect(() => { void revalidate(); }, [revalidate, render]);
  const state = isLoading ? "loading" : error ? error.message : data ?? "idle";
  return <Detail markdown={`render=${render}|${enabled}|${prompt}|${state}`} actions={<ActionPanel>
    <Action title="Enable" onAction={() => enable(true)} />
    <Action title="Disable" onAction={() => enable(false)} />
    <Action title="Run" onAction={() => { void revalidate(); void revalidate(); }} />
    <Action title="Render" onAction={rerender} />
    <Action title="Change" onAction={() => setPrompt("second")} />
    <Action title="Change and run" onAction={() => { setPrompt("second"); void revalidate(); }} />
    <Action title="Unmount" onAction={hide} />
    <Action title="Push" onAction={() => push(<Detail markdown="other-page" />)} />
  </ActionPanel>} />;
}

export default function Fixture() {
  const [render, setRender] = useState(0);
  const [show, setShow] = useState(true);
  return show ? <Present render={render} rerender={() => setRender(i => i + 1)} hide={() => setShow(false)} /> :
    <Detail markdown="unmounted" actions={<ActionPanel><Action title="Show" onAction={() => setShow(true)} /></ActionPanel>} />;
}
