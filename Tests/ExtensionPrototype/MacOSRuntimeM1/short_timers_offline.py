"""Exercise the compiled no-view helper with first-party synthetic source only."""
import json
import os
import select
import subprocess
import sys
import time
import unittest


HELPER = os.path.abspath(sys.argv.pop(1))


def run(source, *, grant=True, revoke=False):
    reader, writer = os.pipe()
    request = {"source": source, "preferences": {}, "toast": True, "clipboard": False}
    if grant:
        request["shortTimers"] = True
    try:
        with subprocess.Popen(
            ["/bin/bash", "-c", 'exec "$1" 3<&"$2"', "_", HELPER, str(reader)],
            pass_fds=(reader,), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        ) as child:
            start = time.monotonic()
            if revoke:
                child.stdin.write(json.dumps(request).encode())
                child.stdin.close()
                child.stdin = None
                time.sleep(0.1)
                os.close(writer)
                writer = -1
                output, error = child.communicate(timeout=3)
            else:
                output, error = child.communicate(input=json.dumps(request).encode(), timeout=5)
            return child.returncode, output, time.monotonic() - start, error
    finally:
        os.close(reader)
        if writer >= 0:
            os.close(writer)


def command(body):
    return "globalThis.__keylaneCommandExports = {default: async () => {" + body + "}};"


class ShortTimersTests(unittest.TestCase):
    def test_seeded_coin_flow_returns_ordered_feedback(self):
        source = command("""
            const emit = (operation, title, style) =>
                keylane.toast(JSON.stringify({operation, id: 1, title, style}));
            const delay = ms => new Promise(resolve => setTimeout(resolve, ms));
            emit("show", "Tossing coin", "ANIMATED");
            const face = 0.6 > 0.5 ? "Heads" : "Tails";
            await delay(45);
            emit("update", face, "SUCCESS");
            await delay(35);
        """)
        status, output, elapsed, error = run(source)
        self.assertEqual(status, 0, error)
        self.assertGreaterEqual(elapsed, 0.075)
        effects = [json.loads(e["value"]) for e in json.loads(output)["effects"]]
        self.assertEqual([(e["operation"], e["title"]) for e in effects],
                         [("show", "Tossing coin"), ("update", "Heads")])

    def test_timer_return_values_do_not_trigger_thenable_assimilation(self):
        status, output, _, error = run(command("""
            let read = false;
            await new Promise(resolve => {
                setImmediate(() => {
                    setImmediate(resolve);
                    return {get then() { read = true; }};
                });
            });
            if (read) throw Error("callback return inspected");
        """))
        self.assertEqual(status, 0, error)
        self.assertEqual(json.loads(output)["effects"], [])

    def test_falsy_timer_exceptions_discard_pending_effects(self):
        for thrown in ("false", "null", "undefined", "0", "NaN", "''"):
            with self.subTest(thrown=thrown):
                status, output, _, error = run(command("""
                    keylane.toast(JSON.stringify({operation:"show", id:1, title:"pending", style:"SUCCESS"}));
                    await new Promise(resolve => {
                        setImmediate(() => { throw %s; });
                        setTimeout(resolve, 10);
                    });
                """ % thrown))
                self.assertEqual(status, 71, error)
                self.assertEqual(output, b"")
                self.assertEqual(error, b"")

    def test_clear_and_no_work_after_completion(self):
        status, output, _, error = run(command("""
            const future = setTimeout(() => keylane.toast("cancelled"), 0);
            clearTimeout(future);
            await new Promise(resolve => setTimeout(resolve, 10, "argument"));
            setTimeout(() => keylane.toast("after completion"), 1000);
        """))
        self.assertEqual(status, 0, error)
        self.assertEqual(json.loads(output)["effects"], [])

    def test_shared_handles_and_repeat_cancellation(self):
        status, output, _, error = run(command("""
            const seen = [];
            const keep = setTimeout(() => seen.push("keep"), 0);
            const drop = setImmediate(() => seen.push("wrong"));
            let conversions = 0;
            clearInterval({ valueOf() { conversions++; return drop; } });
            clearTimeout(String(drop));
            if (conversions !== 1 || keep === drop) throw Error("handle");
            await new Promise(resolve => {
                let ticks = 0;
                const id = setInterval(label => {
                    seen.push(label);
                    if (++ticks === 2) {
                        clearImmediate(String(id));
                        setTimeout(resolve, 10);
                    }
                }, 1, "tick");
            });
            if (seen.join() !== "keep,tick,tick") throw Error("events");
        """))
        self.assertEqual(status, 0, error)
        self.assertEqual(json.loads(output)["effects"], [])

    def test_reentrant_timer_and_repeat_use_public_handles_only(self):
        status, output, _, error = run(command("""
            let inner;
            const outer = setTimeout(() => { throw Error("cancelled"); }, {
                valueOf() {
                    inner = setImmediate(() => {});
                    clearTimeout(inner - 1);
                    return 0;
                }
            });
            if (inner !== outer + 1) throw Error("reservation");
            await new Promise((resolve, reject) => {
                let first = true;
                const interval = setInterval(function (arg) {
                    if (first) {
                        first = false;
                        this.args = new Set(["again"]);
                        return;
                    }
                    clearInterval(interval);
                    if (arg !== "again" || setImmediate(resolve) !== interval + 1)
                        reject(Error("interval"));
                }, 2);
            });
        """))
        self.assertEqual(status, 0, error)
        self.assertEqual(json.loads(output)["effects"], [])

    def test_all_timer_globals_require_grant(self):
        status, output, _, error = run(command("""
            for (const kind of ["Timeout", "Interval", "Immediate"]) {
                for (const prefix of ["set", "clear"]) {
                    if (typeof globalThis[prefix + kind] !== "undefined") throw Error("exposed");
                }
            }
        """), grant=False)
        self.assertEqual(status, 0, error)
        self.assertEqual(json.loads(output)["effects"], [])

    def test_no_timers_without_grant(self):
        status, output, _, _ = run(command("await new Promise(r => setTimeout(r, 0));"), grant=False)
        self.assertEqual((status, output), (71, b""))

    def test_invalid_and_over_budget_delays_cannot_publish(self):
        for expression in ["setTimeout(r, Infinity)", "setTimeout(r, 3000)",
                           "setTimeout('1+1', 0)"]:
            with self.subTest(expression=expression):
                status, output, _, _ = run(command("keylane.toast('buffered'); await new Promise(r => " + expression + ");"))
                self.assertEqual((status, output), (71, b""))
        status, output, _, _ = run(command("for (let i = 0; i < 33; i++) setTimeout(() => {}, 0);"))
        self.assertEqual((status, output), (71, b""))

    def test_ownership_loss_stops_pending_invocation_without_effects(self):
        status, output, elapsed, _ = run(command("""
            keylane.toast("never publish");
            await new Promise(r => setTimeout(r, 1500));
        """), revoke=True)
        self.assertEqual((status, output), (70, b""))
        self.assertLess(elapsed, 1.5)

    def live(self, response, *, grant=True):
        reader, writer = os.pipe()
        source = command("""
            if (keylane.desktop !== undefined) throw Error("desktop bridge exposed");
            if (!keylane.toast('{"operation":"show","id":1,"title":"Tossing","style":"ANIMATED"}')) throw Error();
            await new Promise(resolve => setTimeout(resolve, 40));
            if (!keylane.toast('{"operation":"update","id":1,"title":"Heads","style":"SUCCESS"}')) throw Error();
        """)
        request = {"source": source, "preferences": {}, "toast": True, "clipboard": False,
                   "shortTimers": True, "liveToast": grant}
        try:
            with subprocess.Popen(
                ["/bin/bash", "-c", 'exec "$1" --reviewed-no-view-feedback 3<&"$2"', "_", HELPER, str(reader)],
                pass_fds=(reader,), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
            ) as child:
                def frame():
                    self.assertTrue(select.select([child.stdout], [], [], 3)[0], "missing feedback frame")
                    return json.loads(child.stdout.readline())

                child.stdin.write(json.dumps(request).encode() + b"\n")
                child.stdin.flush()
                if not grant:
                    self.assertEqual(child.wait(timeout=3), 71)
                    self.assertEqual(child.stdout.read(), b"")
                    return
                first = frame()
                self.assertEqual(first["id"], 1)
                self.assertEqual(json.loads(first["toast"])["title"], "Tossing")
                # The child cannot progress before the host has replied.
                self.assertFalse(select.select([child.stdout], [], [], 0.1)[0])
                if response == "revoke":
                    os.close(writer)
                    writer = -1
                    self.assertEqual(child.wait(timeout=3), 70)
                    self.assertEqual(child.stdout.read(), b"")
                    return
                child.stdin.write(response.encode() + b"\n")
                child.stdin.flush()
                if response == "false":
                    self.assertEqual(child.wait(timeout=3), 71)
                    self.assertEqual(child.stdout.read(), b"")
                    return
                second = frame()
                self.assertEqual(second["id"], 2)
                self.assertEqual(json.loads(second["toast"])["title"], "Heads")
                child.stdin.write(b"true\n")
                child.stdin.flush()
                self.assertEqual(frame(), {"result": {"effects": []}})
                self.assertEqual(child.wait(timeout=3), 0)
        finally:
            os.close(reader)
            if writer >= 0:
                os.close(writer)

    def test_live_feedback_waits_for_ack_and_is_separate_from_final_effects(self):
        self.live("true")

    def test_live_feedback_requires_a_grant_and_stops_on_denial(self):
        self.live("false", grant=False)
        self.live("false")

    def test_live_feedback_cannot_send_late_update_after_ownership_loss(self):
        self.live("revoke")


if __name__ == "__main__":
    unittest.main()
