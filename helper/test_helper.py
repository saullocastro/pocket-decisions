import json, os, re, shutil, subprocess, sys, tempfile, time, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = os.path.join(HERE, "pocket_decisions.py")
with open(os.path.join(HERE, "..", "FORMAT.md"), encoding="utf-8") as f:
    EXAMPLE = re.search(r"```markdown\n(.*?)\n```", f.read(), re.S)[1] + "\n"


class Helper(unittest.TestCase):
    def setUp(self):
        self.home = os.path.realpath(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.home)
        self.project = os.path.join(self.home, "bridge")
        self.file = os.path.join(self.project, "QUESTION_TO_AUTHOR.md")
        self.decided = os.path.join(self.project, "QUESTIONS_DECIDED.md")
        os.makedirs(self.project)
        self.write(EXAMPLE)
        self.env = {"HOME": self.home, "PATH": os.environ["PATH"], "CLAUDE_PROJECT_DIR": self.project}
        self.hook("start")

    def write(self, text, path=None):
        with open(path or self.file, "w", encoding="utf-8") as f: f.write(text)
    def read(self, path=None):
        with open(path or self.file, encoding="utf-8") as f: return f.read()
    def run_(self, *args, stdin="", env=None):
        r = subprocess.run([sys.executable, HELPER] + list(args), input=stdin.encode(), stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, cwd=self.project, env=dict(self.env, **(env or {})))
        return r.returncode, r.stdout.decode(), r.stderr.decode()
    def hook(self, name, session="s1", env=None, **data):
        code, out, err = self.run_("hook", name, stdin=json.dumps(dict(data, session_id=session, cwd=self.project)), env=env)
        self.assertEqual((code, err), (0, ""))
        self.assertFalse(os.path.exists(os.path.join(self.home, ".pocket-decisions", "errors.log")))
        return json.loads(out) if out else {}
    def app(self, **request):
        return json.loads(self.run_("app", stdin=json.dumps(request))[1])
    def listed(self): return self.app(op="list")["projects"][0]
    def answer(self, number=0, **more):
        p = self.listed(); q = p["questions"][number]
        return dict({"op": "answer", "project": p["key"], "id": "k7f3qa", "question": q["id"], "wording": q["wording"],
                     "reply": "agree", "note": "", "at": "2026-12-22T09:15:00Z"}, **more)
    def result(self, request): return {k: v for k, v in self.app(**request).items() if k in ("result", "error")}

    def test_the_overview(self):
        p = self.listed()
        self.assertEqual((p["name"], p["topic"], p["problems"]), ("Bridge monitoring", "data pipeline", []))
        self.assertEqual([(q["id"], q["needed"], q["answer"]) for q in p["questions"]], [("Q12", "blocking", None), ("Q13", "whenever", None)])
        self.assertEqual(p["session"]["dir"], self.project)

    def test_an_answer_sent_twice_is_stored_once(self):
        a = self.answer(note="only for 2025")
        self.assertEqual(self.result(a), {"result": "stored"})
        self.assertEqual(self.result(a), {"result": "stored"})
        self.assertIn("another answer", self.result(dict(a, note="else"))["error"])
        q = self.listed()["questions"][0]
        self.assertEqual((q["answer"]["note"], q["answer"]["stands"]), ("only for 2025", "current"))
        # Also when the question was closed in between: the retry is no news.
        self.run_("applied", "k7f3qa", "Done")
        self.assertEqual(self.result(a), {"result": "stored"})

    def test_an_answer_to_an_older_wording_is_refused_with_the_new_one(self):
        a = self.answer()
        self.write(EXAMPLE.replace("4 TB", "5 TB"))
        r = self.app(**a)
        self.assertEqual(r["result"], "changed"); self.assertIn("5 TB", r["question"]["text"])
        self.assertIsNone(self.listed()["questions"][0]["answer"])

    def test_a_question_reworded_after_the_answer_shows(self):
        self.app(**self.answer())
        self.write(EXAMPLE.replace("4 TB", "5 TB"))
        self.assertEqual(self.listed()["questions"][0]["answer"]["stands"], "changed")
        self.assertIn("Do not act on this", self.run_("answers")[1])
        self.assertEqual(self.run_("reask", "k7f3qa")[0], 0)
        p = self.listed()
        self.assertIsNone(p["questions"][0]["answer"]); self.assertEqual(p["recent"][0]["how"], "asked-again")

    def test_answers_that_make_no_sense_are_refused(self):
        good = self.answer()
        os.mkdir(self.home + "/planted")
        self.write(json.dumps({"file": self.file}), self.home + "/planted/info.json")
        self.assertIn("error", self.app(**dict(good, project="../../planted")))
        for change in ({"id": "../../x"}, {"id": "a"}, {"reply": "choose"}, {"reply": "custom", "note": "  "}, {"note": "x" * 6001},
                       {"note": 5}, {"project": "../../etc"}, {"project": "0" * 12}):
            self.assertIn("error", self.app(**dict(good, **change)), change)
        self.assertEqual(self.result(dict(good, question="Q99")), {"result": "closed"})
        for text in ("", "[]", "nonsense", '{"op": "delete"}'):
            self.assertIn("error", json.loads(self.run_("app", stdin=text)[1]), text)
        self.assertIsNone(self.listed()["questions"][0]["answer"])

    def test_closing_a_question_keeps_the_exact_words(self):
        self.app(**self.answer(reply="custom", note="Keep everything.\n\nI'll buy the disks: 2 × 8 TB."))
        code, out, _ = self.run_("applied", "k7f3qa", "Archive keeps 200 Hz")
        self.assertEqual((code, out), (0, "Q12 closed.\n"))
        decided = self.read(self.decided)
        for text in ("## Q12: Which sampling rate", "- B: Keep 50 Hz", "> Keep everything.\n>\n> I'll buy the disks: 2 × 8 TB.", "**Done:** Archive keeps 200 Hz"):
            self.assertIn(text, decided)
        self.assertEqual(self.read(), EXAMPLE[:EXAMPLE.index("## Q12")] + EXAMPLE[EXAMPLE.index("## Q13"):])
        p = self.listed()
        self.assertEqual((p["problems"], p["recent"][0]["how"], p["recent"][0]["what"]), ([], "applied", "Archive keeps 200 Hz"))
        self.assertIn("already closed", self.run_("applied", "k7f3qa", "again")[1])
        self.assertEqual(self.read(self.decided), decided)

    def test_a_newer_answer_replaces_the_older(self):
        self.app(**self.answer()); self.app(**self.answer(id="newer1", reply="custom", note="No, B"))
        self.assertIn("answered Q12 again", self.run_("applied", "k7f3qa", "x")[2])
        self.assertEqual(self.listed()["questions"][0]["answer"]["id"], "newer1")
        out = self.run_("answers")[1]
        self.assertIn("No, B", out); self.assertNotIn("k7f3qa", out)

    def test_answered_in_the_session_or_withdrawn(self):
        self.assertIn("author's words", self.run_("applied", "Q12", "x")[2])
        self.assertEqual(self.run_("applied", "Q12", "--said", "B is fine", "Set to 50 Hz")[0], 0)
        self.assertEqual(self.run_("withdraw", "q13", "No dataset after all")[0], 0)
        decided = self.read(self.decided)
        self.assertIn("> B is fine", decided); self.assertIn("**Withdrawn**", decided)
        self.assertEqual(self.listed()["questions"], [])

    def test_a_question_removed_by_hand_or_a_number_used_again(self):
        self.assertEqual(self.run_("check")[0], 0)
        self.hook("stop")
        self.write(EXAMPLE[:EXAMPLE.index("## Q13")])
        code, out, _ = self.run_("check")
        self.assertEqual(code, 1); self.assertIn("Q13", out); self.assertIn("disappeared", out)
        self.write(EXAMPLE); self.run_("withdraw", "Q13", "why")
        self.write(EXAMPLE)
        self.assertIn("already closed", self.run_("check")[1])

    def test_mistakes_are_told_on_editing_and_once_at_the_end(self):
        self.write(EXAMPLE.replace("Recommendation: C, because", "It is C, because"))
        said = self.hook("edit", tool_input={"file_path": self.file})["hookSpecificOutput"]["additionalContext"]
        self.assertIn("Q12: has no 'Recommendation:'", said)
        self.assertEqual(self.hook("edit", tool_input={"file_path": self.project + "/main.py"}), {})
        self.assertEqual(self.hook("stop")["decision"], "block")
        self.assertEqual(self.hook("stop"), {})

    def test_the_layout_is_explained_once(self):
        def said(name, session, **data):
            return "One decision per question".lower() in json.dumps(self.hook(name, session=session, **data)).lower()
        self.assertEqual([said("start", "s1"), said("prompt", "s1"), said("start", "s1", source="compact")], [True, False, True])
        self.hook("end")
        # One that was running when the hooks were added.
        self.assertEqual([said("prompt", "s4"), said("prompt", "s4")], [True, False])
        self.hook("end", session="s4"); self.write("# Questions\n\n1. Which?\n")
        self.assertEqual([said("stop", "s5"), said("prompt", "s5")], [True, False])

    def test_two_sessions_in_one_folder(self):
        topic = os.path.join(self.project, "QUESTION_TO_AUTHOR.paper.md")
        self.write(EXAMPLE.replace("data pipeline", "paper"), topic)
        self.hook("start", session="s2"); self.hook("edit", session="s2", tool_input={"file_path": topic})
        self.assertEqual([p["topic"] for p in self.app(op="list")["projects"]], ["data pipeline", "paper"])
        self.assertIn("Several questions files", self.run_("check")[2])

    def test_sessions_run_by_programs_are_left_alone(self):
        self.assertEqual(self.hook("start", session="s3", env={"CLAUDE_CODE_ENTRYPOINT": "sdk-cli"}), {})
        self.assertEqual(os.listdir(self.home + "/.pocket-decisions/sessions"), ["s1.json"])

    def test_installing_and_removing_the_hooks(self):
        settings = self.home + "/.claude/settings.json"
        os.makedirs(self.home + "/.claude")
        before = {"model": "x", "hooks": {"Stop": [{"hooks": [{"type": "command", "command": "mine.sh"}]}]}}
        self.write(json.dumps(before), settings)
        self.assertIn("Nothing changed yet", self.run_("install")[1])
        self.assertEqual(json.loads(self.read(settings)), before)
        self.run_("install", "--yes"); once = self.read(settings)
        self.assertIn("mine.sh", once)
        waits = [h for e in json.loads(once)["hooks"].values() for g in e for h in g["hooks"] if h["command"].endswith("hook wait")]
        self.assertEqual([(h["async"], h["timeout"] > 86400) for h in waits], [(True, True)] * 2)
        self.assertIn("hook wait", once)
        self.assertIn("needs no change", self.run_("install", "--yes")[1])
        self.assertEqual(self.read(settings), once)
        installed = self.home + "/.pocket-decisions/bin/pocket-decisions"
        self.assertEqual(subprocess.run([installed, "check"], cwd=self.project, env=self.env, stdout=subprocess.PIPE).returncode, 0)
        self.assertNotIn("permissions", json.loads(once))
        self.run_("install", "--allow", "--yes")
        self.assertEqual(json.loads(self.read(settings))["permissions"], {"allow": ['Bash("%s" *)' % installed]})
        self.run_("uninstall", "--yes")
        self.assertEqual(json.loads(self.read(settings)), before)
        # For one project only.
        self.assertIn("No folder", self.run_("install", "--only", "nowhere", "--yes")[2])
        self.run_("install", "--only", ".", "--yes")
        self.assertEqual(json.loads(self.read(settings)), before)
        self.assertIn("hook wait", self.read(self.project + "/.claude/settings.local.json"))
        self.run_("uninstall", "--only", ".", "--yes")
        self.assertEqual(json.loads(self.read(self.project + "/.claude/settings.local.json")), {})
        self.write("{ // a comment\n}", settings)
        self.assertIn("nothing changed", self.run_("install", "--yes")[2])


ZELLIJ = r"""#!%s
import os, sys
home = os.environ["HOME"]; args = sys.argv[4:]
def file(name, text=None, mode="w"):
    if text is not None:
        with open(home + "/" + name, mode) as f: f.write(text)
    elif os.path.exists(home + "/" + name): return open(home + "/" + name).read()
    return ""
assert sys.argv[1:4] == ["--session", "main", "action"] and args[args.index("--pane-id") + 1] == "7"
rule = "\x1b[38;5;244m\x1b[22m" + "\u2500" * 44
if args[0] == "dump-screen":
    # Wrapped at 40 columns, with a suggestion in faint.
    text = file("prompt")
    lines = [text[i:i + 40] for i in range(0, len(text), 40)] or ["\x1b[2msuggestion\x1b[22m"]
    if file("dialog"): lines = ["1. Yes", "2. No"]
    print("\n".join(["\u25cf Done.", rule, "\x1b[m\u276f\xa0" + lines[0]] + ["  " + l for l in lines[1:]] + [rule, "  mode"]) if not file("dialog") else "\n".join([rule, " Do it?", " \u276f 1. Yes", "   2. No"]))
elif args[0] == "paste": file("prompt", file("intrude") + args[-1], "a")
elif args[0] == "send-keys": file("sent", file("prompt") + "\n", "a"); file("prompt", "")
""" % sys.executable


class Typing(Helper):
    """The part that types into a session, with a stand-in for zellij."""

    def setUp(self):
        super().setUp()
        os.mkdir(self.home + "/bin")
        self.script("bin/zellij", ZELLIJ)
        # Called claude, as what runs the hooks must be.
        self.script("claude", '#!/bin/sh\nfor h in start wait; do "%s" "%s" hook $h < "$HOME/input"; done\ntrue\n' % (sys.executable, HELPER))
        self.put("input", json.dumps({"session_id": "s1", "cwd": self.project, "hook_event_name": "SessionStart"}))
        self.env.update(PATH=self.home + "/bin:" + self.env["PATH"], ZELLIJ_SESSION_NAME="main", ZELLIJ_PANE_ID="7",
                        POCKET_DECISIONS_PAUSE="0.05", PYTHONIOENCODING="utf-8")

    def script(self, name, text): self.put(name, text); os.chmod(self.home + "/" + name, 0o700)
    def put(self, name, text): self.write(text, self.home + "/" + name)
    def got(self, name): return self.read(self.home + "/" + name) if os.path.exists(self.home + "/" + name) else ""
    def begin(self):
        p = subprocess.Popen([self.home + "/claude"], env=self.env, cwd=self.project, stdout=subprocess.DEVNULL, start_new_session=True)
        self.addCleanup(lambda: (os.killpg(p.pid, 9), p.wait()))
        self.until(lambda: os.path.exists(self.home + "/.pocket-decisions/sessions/s1.watcher"))
    def until(self, done, limit=10):
        end = time.time() + limit
        while not done():
            self.assertLess(time.time(), end, "waited too long")
            time.sleep(0.05)
    def stands(self): a = self.listed()["questions"][0]["answer"]; return a["typed"], a["delivered"]

    def test_typed_once_and_read(self):
        self.begin(); self.app(**self.answer(note="only for 2025"))
        self.until(lambda: self.got("sent")); time.sleep(0.5)
        self.assertTrue(self.got("sent").startswith("I answered Q12 in Pocket Decisions."), self.got("sent"))
        self.assertEqual(self.got("sent").count("\n"), 1)
        self.assertEqual(self.stands(), (True, False))
        self.assertIn("> only for 2025", self.run_("answers")[1])
        self.assertEqual(self.stands(), (True, True))

    def test_waits_for_a_draft_a_dialog_or_a_turn(self):
        self.begin()
        self.put("prompt", "half a thought"); self.app(**self.answer()); time.sleep(1)
        self.assertEqual((self.got("prompt"), self.got("sent"), self.stands()), ("half a thought", "", (False, False)))
        self.put("dialog", "1"); self.put("prompt", ""); time.sleep(1)
        self.assertEqual((self.got("prompt"), self.got("sent")), ("", ""))
        self.put("dialog", "")
        self.until(lambda: self.got("sent"))

    def test_a_turn_that_never_says_it_ended(self):
        self.begin(); self.hook("prompt")
        self.assertEqual(self.listed()["session"]["state"], "working")
        self.app(**self.answer()); self.until(lambda: self.got("sent"))

    def test_enter_is_not_pressed_on_something_else(self):
        self.begin(); self.put("intrude", "rm everything "); self.app(**self.answer())
        self.until(lambda: self.listed()["trouble"]); time.sleep(0.5)
        self.assertEqual(self.got("sent"), "")
        self.assertEqual(self.got("prompt").count("I answered"), 1)


for name in dir(Helper):  # not all over again
    if name.startswith("test_"): setattr(Typing, name, None)


if __name__ == "__main__":
    unittest.main()
