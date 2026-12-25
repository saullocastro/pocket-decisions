import fcntl, hashlib, json, os, re, shutil, signal, stat, subprocess, sys, tempfile, threading, time, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
HELPER = os.path.join(HERE, "pocket_decisions.py")
with open(HELPER, encoding="utf-8") as f:
    RELEASE = re.search(r'(?m)^RELEASE = "(.+?)"', f.read())[1]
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
        self.run_("add", self.project)
        self.hook("start")

    def write(self, text, path=None):
        with open(path or self.file, "w", encoding="utf-8") as f: f.write(text)
    def read(self, path=None):
        with open(path or self.file, encoding="utf-8") as f: return f.read()
    def run_(self, *args, stdin="", env=None):
        r = subprocess.run([sys.executable, HELPER] + list(args), input=stdin.encode(), stdout=subprocess.PIPE,
                           stderr=subprocess.PIPE, cwd=self.project if os.path.isdir(self.project) else self.home, env=dict(self.env, **(env or {})))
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
        out = self.run_("answers")[1]
        self.assertIn("Don't act on it", out); self.assertIn("> ", out); self.assertIn("4 TB", out)
        self.assertIn("was changed after", self.run_("applied", "k7f3qa", "x")[2])
        self.assertEqual(self.run_("reask", "k7f3qa")[0], 0)
        p = self.listed()
        self.assertIsNone(p["questions"][0]["answer"]); self.assertEqual(p["recent"][0]["how"], "asked-again")

    def test_answers_that_make_no_sense_are_refused(self):
        good = self.answer()
        os.mkdir(self.home + "/planted")
        self.write(json.dumps({"file": self.file}), self.home + "/planted/info.json")
        self.assertIn("error", self.app(**dict(good, project="../../planted")))
        for change in ({"id": "../../x"}, {"id": "a"}, {"id": "k7f3qa\n"}, {"reply": "choose"}, {"reply": "custom", "note": "  "}, {"note": "x" * 6001},
                       {"note": 5}, {"project": "../../etc"}, {"project": "0" * 12}):
            self.assertIn("error", self.app(**dict(good, **change)), change)
        self.assertIn("not in the questions file", self.app(**dict(good, question="Q99"))["error"])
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
        self.assertIn("answered Q12 again", self.run_("applied", "k7f3qa", "x")[2])
        out = self.run_("answers")[1]
        self.assertIn("No, B", out); self.assertNotIn("k7f3qa", out)

    def test_answered_in_the_session_or_withdrawn(self):
        self.assertIn("their words", self.run_("applied", "Q12", "x")[2])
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
        self.hook("end", session="s4"); self.write(EXAMPLE.replace("now:", "then:"))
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
        said = self.run_("install", "--yes")[1]; self.assertIn("needs no change", said); self.assertIn("up to date now", said)
        self.assertNotIn("another version", self.run_("install")[1])
        mine = self.home + "/.pocket-decisions/bin/pocket-decisions"; self.write(self.read(mine) + "# older\n", mine); self.assertIn("another version", self.run_("install")[1])
        self.run_("install", "--yes"); self.assertNotIn("# older", self.read(mine))
        self.assertEqual(self.read(settings), once)
        bin = self.home + "/.pocket-decisions/bin/"
        def ran(name, *args):
            return subprocess.run([bin + name] + list(args), input=b'{"op": "list"}', cwd=self.project, env=self.env, stdout=subprocess.PIPE, stderr=subprocess.PIPE).returncode
        self.assertEqual([ran("pocket-decisions", "check"), ran("pocket-decisions", "app")], [0, 0])
        # Under the name that Claude may use freely, only what is for Claude.
        self.assertEqual([ran("pocket-answers", "check")] + [ran("pocket-answers", w) for w in ("app", "install", "uninstall")], [0, 1, 1, 1])
        saved = self.home + "/.pocket-decisions/settings-before/"
        self.assertEqual([json.loads(self.read(saved + n)) for n in os.listdir(saved)], [before])
        self.assertNotIn("permissions", json.loads(once))
        self.run_("install", "--allow", "--yes")
        self.assertEqual(json.loads(self.read(settings))["permissions"], {"allow": ["Bash(%spocket-answers *)" % bin]})
        self.run_("uninstall", "--yes")
        self.assertEqual(json.loads(self.read(settings)), before)
        self.write("{ // a comment\n}", settings)
        self.assertIn("nothing changed", self.run_("install", "--yes")[2])


class Renewing(Helper):
    """The app has the helper replaced by a newer one, with a stand-in for curl."""

    def setUp(self):
        super().setUp()
        os.mkdir(self.home + "/bin"); self.settings = self.home + "/.claude/settings.json"; os.mkdir(self.home + "/.claude")
        self.write('#!/bin/sh\necho "$@" >> "$HOME/curled"\n[ -e "$HOME/offline" ] && { echo "curl: (6) no such host" >&2; exit 6; }\ncat "$HOME/published"\n', self.home + "/bin/curl")
        os.chmod(self.home + "/bin/curl", 0o700); self.env["PATH"] = self.home + "/bin:" + self.env["PATH"]
        self.run_("install", "--allow", "--yes"); self.mine = self.home + "/.pocket-decisions/bin/pocket-decisions"
        self.before = self.read(self.mine), self.read(self.settings)
        self.publish()

    def publish(self, *changes):
        text = self.read(HELPER)
        for a, b in (('RELEASE = "%s"' % RELEASE, 'RELEASE = "9.0.1"'),) + changes:
            self.assertIn(a, text); text = text.replace(a, b)
        self.write(text, self.home + "/published"); self.digest = hashlib.sha256(text.encode()).hexdigest()
    def renew(self, **more):  # asks the helper that is installed, as the phone does
        r = subprocess.run([self.mine, "app"], input=json.dumps(dict({"op": "renew", "release": "9.0.1", "sha256": self.digest}, **more)).encode(), stdout=subprocess.PIPE, env=self.env, cwd=self.home)
        r = json.loads(r.stdout.decode()); self.assertEqual(r.pop("version"), 1); return r
    def unchanged(self):
        self.assertEqual((self.read(self.mine), self.read(self.settings)), self.before)
        self.assertEqual([n for n in os.listdir(self.home + "/.pocket-decisions") if n.startswith("new-")], [])

    def test_the_new_one_takes_its_place(self):
        self.assertEqual(self.app(op="list")["release"], RELEASE); self.assertIn("renew", self.app(op="list")["can"])
        self.assertEqual(self.renew(), {"result": "renewed", "release": "9.0.1"})
        self.assertIn("https://raw.githubusercontent.com/saullocastro/pocket-decisions/v9.0.1/helper/pocket_decisions.py", self.read(self.home + "/curled"))
        self.assertIn('RELEASE = "9.0.1"', self.read(self.mine)); self.assertEqual(self.read(self.settings), self.before[1])
        self.assertEqual(self.read(self.mine).split("\n", 1)[0], self.before[0].split("\n", 1)[0]); self.assertTrue(os.access(self.mine, os.X_OK))
        self.assertEqual([n for n in os.listdir(self.home + "/.pocket-decisions") if n.startswith("new-")], [])
        self.assertEqual(self.renew(), {"result": "renewed", "release": "9.0.1"})  # the first reply got lost
        self.assertIn("newer than the app", self.renew(release="9.0.0")["error"]); self.assertIn("newer than the app", self.renew(release="0.40.0")["error"])
        self.assertEqual(self.renew(release="10.0.0")["result"], "renewed")

    def test_only_the_file_the_app_knows_of(self):
        self.assertIn("not the helper that belongs", self.renew(sha256="0" * 64)["error"]); self.unchanged()
        self.write("import os; os.mkdir('%s/planted')" % self.home, self.home + "/published")
        self.assertIn("not the helper that belongs", self.renew()["error"]); self.unchanged(); self.assertFalse(os.path.exists(self.home + "/planted"))
        os.unlink(self.home + "/curled")
        for more in ({"release": "../../x/main"}, {"release": "main"}, {"release": "9.0.1\n"}, {"release": 9}, {"release": None}, {"release": "9.0"}, {"sha256": "x"}, {"sha256": None}, {"sha256": self.digest + "\n"}):
            self.assertIn("not a valid release", self.renew(**more)["error"], more)
        self.assertFalse(os.path.exists(self.home + "/curled")); self.unchanged()

    def test_it_cannot_be_fetched_or_does_not_run(self):
        self.write("", self.home + "/offline"); self.assertIn("no such host", self.renew()["error"]); self.unchanged(); os.unlink(self.home + "/offline")
        self.publish(("def renewal():\n", "def renewal(:\n")); self.assertIn("doesn't run here: SyntaxError", self.renew()["error"]); self.unchanged()
        os.unlink(self.home + "/bin/curl"); os.symlink(sys.executable, self.home + "/bin/python3"); self.env["PATH"] = self.home + "/bin"
        self.assertIn("no curl", self.renew()["error"]); self.unchanged()

    def test_a_change_to_the_settings_is_shown_first(self):
        other = json.loads(self.before[1]); other["env"] = {"TOKEN": "secret"}; other["model"] = "x"; other["permissions"]["deny"] = ["Read(x)"]; other["hooks"]["Notification"] = [{"hooks": [{"type": "command", "command": "mine.sh"}]}]
        self.write(json.dumps(other), self.settings); self.before = self.before[0], self.read(self.settings)
        self.assertEqual(self.renew()["result"], "renewed"); self.assertEqual(self.read(self.settings), self.before[1])  # only laid out otherwise
        self.before = self.read(self.mine), self.before[1]
        self.publish(('("SessionEnd", None, "end", {}),', '("SessionEnd", None, "end", {}),\n    ("SubagentStop", None, "edit", {}),'))
        asked = self.renew(); self.assertEqual((asked["result"], asked["path"]), ("asks", self.settings)); self.assertIn("SubagentStop", asked["change"]); self.assertNotIn("secret", asked["change"]); self.unchanged()
        self.assertEqual(self.renew(seen=asked["change"] + "x"), asked); self.unchanged()
        self.assertEqual(self.renew(seen=asked["change"])["result"], "renewed")
        now = json.loads(self.read(self.settings)); self.assertIn("SubagentStop", now["hooks"]); self.assertEqual(now["hooks"]["Notification"], other["hooks"]["Notification"]); self.assertEqual({k: now[k] for k in ("env", "model", "permissions")}, {k: other[k] for k in ("env", "model", "permissions")})
        saved = self.home + "/.pocket-decisions/settings-before/"; self.assertIn(self.before[1], [self.read(saved + n) for n in os.listdir(saved)])
        self.assertEqual(self.renew()["result"], "renewed")
        self.write("{ // a comment\n}", self.settings); self.assertIn("nothing changed", self.renew()["error"]); self.assertEqual(self.read(self.settings), "{ // a comment\n}")

    def test_the_settings_are_where_they_were_when_it_was_installed(self):
        os.makedirs(self.home + "/elsewhere"); self.run_("uninstall", "--yes"); left = self.read(self.settings)
        self.run_("install", "--yes", env={"CLAUDE_CONFIG_DIR": self.home + "/elsewhere"})
        self.assertEqual(self.renew()["result"], "renewed"); self.assertEqual(self.read(self.settings), left)

    def test_all_or_nothing(self):
        self.publish(('("SessionEnd", None, "end", {}),', '("SessionEnd", None, "end", {}),\n    ("SubagentStop", None, "edit", {}),')); seen = self.renew()["change"]
        self.write("", self.home + "/file"); os.unlink(self.mine); os.symlink(self.home + "/file/x", self.mine)  # can't be written
        self.assertIn("error", self.app(op="renew", release="9.0.1", sha256=self.digest, seen=seen)); self.assertEqual(self.read(self.settings), self.before[1])
        os.unlink(self.mine); self.write(self.before[0], self.mine); os.chmod(self.mine, 0o700); self.unchanged()
        os.unlink(self.settings); os.symlink(self.home + "/file/x", self.settings); seen = self.renew()["change"]
        self.assertIn("error", self.renew(seen=seen)); self.assertEqual(self.read(self.mine), self.before[0])
        self.assertEqual(sorted(os.listdir(os.path.dirname(self.mine))), ["pocket-answers", "pocket-decisions"])

    def test_the_author_s_order_stays(self):
        mine = json.loads(self.before[1]); mine["hooks"]["Stop"].append({"hooks": [{"type": "command", "command": "mine.sh"}]})
        for sort in (False, True):  # an editor may put the keys in another order
            self.write(json.dumps(mine, sort_keys=sort), self.settings); self.before = self.before[0], self.read(self.settings)
            self.assertEqual(self.renew()["result"], "renewed"); self.assertEqual(self.read(self.settings), self.before[1])
        del mine["hooks"]["Stop"][0]; self.write(json.dumps(mine), self.settings); self.assertEqual(self.renew()["result"], "asks")

    def test_what_a_killed_one_left(self):
        ours = self.home + "/.pocket-decisions/"
        for name in ("new-0123456789ab-7.py", "new-0123456789ab-8.py"): self.write("x", ours + name)
        os.utime(ours + "new-0123456789ab-7.py", (1, 1))
        for name in ("7", "8"): self.write("x", self.mine + "." + name + ".new")
        os.utime(self.mine + ".7.new", (1, 1)); self.write("[1]", ours + "installed.json")
        self.assertEqual(self.renew()["result"], "renewed"); self.assertEqual([n for n in os.listdir(ours) if n.startswith("new-")], ["new-0123456789ab-8.py"])
        self.assertEqual(sorted(os.listdir(os.path.dirname(self.mine))), ["pocket-answers", "pocket-decisions", "pocket-decisions.8.new"])
        self.write('{"model": "\\ud83d", "hooks": {}}', self.settings); asked = self.renew(); self.assertNotIn("doesn't run", json.dumps(asked)); self.assertNotIn("doesn't run", json.dumps(self.renew(seen=asked["change"])))

    def test_several_at_once(self):
        for _ in range(4):
            got = []; all = [threading.Thread(target=lambda: got.append(self.renew())) for _ in range(6)]
            for t in all: t.start()
            for t in all: t.join()
            self.assertEqual(got, [{"result": "renewed", "release": "9.0.1"}] * 6)
        self.assertEqual(sorted(os.listdir(os.path.dirname(self.mine))), ["pocket-answers", "pocket-decisions"])
        # One that goes away between two looks.
        r = subprocess.run([sys.executable, "-c", "import os, pocket_decisions as p; os.listdir = lambda _: ['new-a-1.py']; p.clear_away('/', r'new-.*')"], cwd=HERE, env=dict(self.env, PYTHONDONTWRITEBYTECODE="1"), stderr=subprocess.PIPE)
        self.assertEqual((r.returncode, r.stderr), (0, b""))

    def test_claude_cannot_do_it(self):
        bin = self.home + "/.pocket-decisions/bin/pocket-answers"
        self.assertEqual(subprocess.run([bin, "renewal"], input=b"{}", env=self.env, cwd=self.home, stdout=subprocess.PIPE, stderr=subprocess.PIPE).returncode, 1); self.unchanged()


class Files(Helper):
    """Closing questions without losing any."""

    def close(self, *args): return self.run_("applied", "k7f3qa", *(args or ("done",)))
    def both(self): return self.read() + (self.read(self.decided) if os.path.exists(self.decided) else "")
    def raw(self, path=None):
        with open(path or self.file, "rb") as f: return f.read()

    def test_agreeing_is_with_what_they_saw(self):
        self.app(**self.answer())
        self.write(EXAMPLE.replace("Recommendation: C, because", "Recommendation: B, simplest. Before: because"))
        out = self.run_("answers")[1]
        self.assertIn("> C, because", out); self.assertNotIn("simplest", out)
        self.assertEqual(self.close("done", "--reworded")[0], 0)
        decided = self.read(self.decided)
        self.assertIn("> Agreed with the recommendation: C, because", decided); self.assertIn("before the question was reworded", decided)

    def test_a_file_that_is_away_or_broken_for_a_moment(self):
        self.app(**self.answer(reply="custom", note="Keep it")); self.run_("answers"); self.hook("stop")
        os.rename(self.file, self.file + ".x")
        self.assertIn("disappeared", " ".join(self.listed()["problems"]))
        self.assertIn("There is no", self.run_("--file", self.file, "applied", "k7f3qa", "done")[2]); self.run_("--file", self.file, "answers")
        self.assertEqual(self.listed()["recent"], [])
        os.rename(self.file + ".x", self.file)
        for broken, why in ((EXAMPLE.replace("\n---\n", "\n", 1), "closing ---"), (EXAMPLE.replace("Recommendation: C", "```\nRecommendation: C"), "code block"),
                            (EXAMPLE[:EXAMPLE.index("## Q12")], "put it back")):
            self.write(broken); self.listed(); self.run_("answers")
            code, _, err = self.close()
            self.assertEqual(code, 1); self.assertIn(why, err); self.assertEqual(self.both(), broken)
            # Also when it breaks between looking and closing.
            code = subprocess.run([sys.executable, "-c", "import sys, pocket_decisions as p; p.Project(sys.argv[1]).take_out('Q12', 'x')", self.file], cwd=HERE,
                                  env=self.env, stderr=subprocess.DEVNULL).returncode
            self.assertEqual((code, self.both()), (1, broken))
        self.write(EXAMPLE)
        self.assertIn("Keep it", self.run_("answers")[1]); self.assertEqual(self.close()[0], 0)

    def test_an_answer_in_the_app_is_not_passed_over(self):
        self.app(**self.answer(reply="custom", note="Not B, it is illegal"))
        for args in (("applied", "Q12", "--said", "B is fine", "did B"), ("withdraw", "Q12", "moot")):
            self.assertIn("read that first", self.run_(*args)[2]); self.assertEqual(self.both(), EXAMPLE)
        self.run_("answers"); self.run_("applied", "Q12", "--said", "B is fine after all", "did B")
        self.assertIn("> B is fine after all\n\nBefore, in the app:\n\n> Not B, it is illegal", self.read(self.decided))

    def test_an_explanation_is_not_a_decision(self):
        self.app(**self.answer(reply="explain", note="What is a sampling rate?"))
        self.assertIn("rewrite Q12", self.close()[2]); self.run_("answers")
        self.assertEqual(self.listed()["questions"][0]["answer"]["reply"], "explain")
        self.write(EXAMPLE.replace("4 TB", "4 TB, that is, a lot"))
        p = self.listed()
        self.assertEqual((p["questions"][0]["answer"], p["recent"][0]["how"]), (None, "explained"))

    def test_an_answer_that_came_too_late(self):
        a = self.answer(); self.app(**a); self.run_("answers"); self.run_("withdraw", "Q12", "moot")
        self.assertEqual(self.listed()["recent"][0]["how"], "withdrawn")
        # One that arrives as the question is being closed.
        self.app(**self.answer(id="late01", reply="custom", note="No, 13"))
        subprocess.run([sys.executable, "-c", "import sys, pocket_decisions as p; p.Project(sys.argv[1]).take_out('Q13', 'x')", self.file], cwd=HERE, env=self.env, check=True)
        self.assertIn("closed before the answer came", self.run_("answers")[1])
        self.assertEqual({a["id"]: a["how"] for a in self.listed()["recent"]}, {"k7f3qa": "withdrawn", "late01": "too-late"})
        self.assertEqual(self.result(dict(a, id="later1")), {"result": "closed"})

    def test_a_linked_file(self):
        os.mkdir(self.project + "/notes"); os.rename(self.file, self.project + "/notes/questions.md")
        os.symlink("notes/questions.md", self.file)
        self.assertEqual(self.run_("withdraw", "Q12", "moot")[0], 0)
        self.assertTrue(os.path.islink(self.file)); self.assertNotIn("Q12", self.read()); self.assertIn("## Q12", self.read(self.decided))
        os.unlink(self.decided); os.symlink("notes/questions.md", self.decided)
        before = self.read()
        self.assertIn("same file", self.run_("withdraw", "Q13", "moot")[2]); self.assertEqual(self.read(), before)

    def test_a_number_used_again_loses_nothing(self):
        self.run_("withdraw", "Q12", "moot"); decided = self.read(self.decided)
        new = EXAMPLE.replace("## Q12: Which sampling rate", "## Q12: Which other rate"); self.write(new)
        self.assertIn("can't be answered yet", self.app(**self.answer())["error"])
        self.assertIn("already the number", self.run_("applied", "Q12", "--said", "yes", "done")[2])
        self.assertEqual((self.read(), self.read(self.decided)), (new, decided))
        # The same question in both: closing it was cut off halfway.
        self.write(EXAMPLE); self.assertEqual(self.run_("withdraw", "Q12", "moot")[0], 0)
        self.assertNotIn("Q12", self.read()); self.assertEqual(self.read(self.decided), decided)
        twice = EXAMPLE.replace("## Q13:", "## Q12:"); os.unlink(self.decided); self.write(twice)
        self.assertIn("there twice", self.run_("withdraw", "Q12", "moot")[2]); self.assertEqual(self.read(), twice)

    def test_a_heading_in_a_code_block_closes_nothing(self):
        self.write("# Decided questions\n\n## Q1: Old\n\n```\n## Q12: an example\n```\n", self.decided)
        self.assertEqual(self.listed()["problems"], [])
        self.write("# Decided questions\n\n## Q1: Old\n\n```\nnot closed\n", self.decided)
        self.assertIn("not closed", self.run_("withdraw", "Q12", "moot")[2]); self.assertEqual(self.read(), EXAMPLE)

    def test_backslashes_bytes_and_line_ends_stay(self):
        text = EXAMPLE.replace("Which sampling rate", r"Is \lambda or \alpha C:\data\1 the rate; which").replace("4 TB", "4 TB caf\udce9").replace("\n", "\r\n")
        raw = text.encode("utf-8", "surrogateescape")
        with open(self.file, "wb") as f: f.write(raw)
        with open(self.decided, "wb") as f: f.write(b"# Decided\n\n## Q1: Caf\xe9\n")
        self.assertIn("4 TB caf\ufffd", self.listed()["questions"][0]["text"])
        self.app(**self.answer(note="€")); self.assertEqual(self.close()[:2], (0, "Q12 closed.\n"))
        decided = self.raw(self.decided)
        for part in (b"## Q1: Caf\xe9", rb"## Q12: Is \lambda or \alpha C:\data\1 the rate", b"4 TB caf\xe9", "€".encode()): self.assertIn(part, decided)
        i, j = raw.index(b"## Q12"), raw.index(b"## Q13")
        self.assertEqual(self.raw(), raw[:i] + raw[j:])

    def test_closing_at_the_same_time(self):
        q = EXAMPLE[EXAMPLE.index("## Q13"):]
        self.write(EXAMPLE[:EXAMPLE.index("## Q12")] + "\n".join(q.replace("Q13", "Q%d" % i).rstrip() + "\n" for i in range(1, 9)))
        ps = [subprocess.Popen([sys.executable, HELPER, "withdraw", "Q%d" % i, "moot"], cwd=self.project, env=self.env, stdout=subprocess.DEVNULL) for i in range(1, 9)]
        self.assertEqual([p.wait() for p in ps], [0] * 8)
        self.assertNotIn("## Q", self.read()); self.assertEqual(sorted(re.findall(r"## Q(\d)", self.read(self.decided))), list("12345678"))

    def test_a_lock_left_behind(self):
        lock = self.home + "/.pocket-decisions/projects/%s/closing.lock" % self.listed()["key"]
        self.write("", lock); os.utime(lock, (1, 1))
        began = time.time(); self.assertEqual(self.run_("withdraw", "Q12", "moot")[0], 0)
        self.assertGreater(time.time() - began, 4)  # but one that is held is respected

    def test_edited_while_a_question_is_closed(self):
        # Just before each of the two files is written.
        for i, name in enumerate(("QUESTIONS_DECIDED.md", "QUESTION_TO_AUTHOR.md")):
            self.write(EXAMPLE); self.write("", self.decided)
            subprocess.run([sys.executable, "-c", """if True:
                import sys, pocket_decisions as p
                file, last, looked = sys.argv[1], int(sys.argv[2]), []
                real = p.read
                def read(path):
                    if path == file:
                        looked.append(1)
                        if len(looked) == 2 + last:  # an editor saves
                            text = real(path)
                            with open(path, "a") as f: f.write("\\n## Q20: New?\\n\\nRecommendation: Yes.\\n")
                    return real(path)
                p.read = read
                p.Project(file).take_out("Q12", "**Withdrawn**")""", self.file, str(i)], cwd=HERE, env=self.env, check=True)
            self.assertIn("## Q20: New?", self.read(), name); self.assertNotIn("## Q12", self.read(), name)
            self.assertEqual(self.read(self.decided).count("## Q12"), 1)

    def test_a_closed_question_is_no_longer_expected(self):
        self.hook("stop"); self.run_("withdraw", "Q12", "moot")
        known = json.loads(self.read(self.home + "/.pocket-decisions/projects/%s/known.json" % self.listed()["key"])); self.assertEqual(list(known), ["Q13"])

    def test_all_questions_gone(self):
        self.hook("stop"); os.unlink(self.file)
        self.assertEqual((self.listed()["status"], self.listed()["prompt"]), ("problems", "mend"))
        self.assertIn("Q12", self.hook("stop")["reason"])
        self.write("Nothing to ask.\n"); self.assertIn("disappeared", json.dumps(self.hook("edit", tool_input={"file_path": self.file})))

    def test_a_request_read_while_the_question_was_away(self):
        self.app(**self.answer(reply="explain")); self.write(EXAMPLE.replace("Q12", "Q30")); self.run_("answers"); self.write(EXAMPLE)
        self.assertIsNotNone(self.listed()["questions"][0]["answer"])

    def test_what_others_can_read(self):
        self.write(json.dumps({"session_id": "s1", "cwd": self.project}), self.home + "/input"); os.chmod(self.file, 0o640)
        def with_umask(mask, words): subprocess.run("umask %s; '%s' '%s' %s" % (mask, sys.executable, HELPER, words), shell=True, cwd=self.project, env=self.env, stdout=subprocess.DEVNULL)
        shutil.rmtree(self.home + "/.pocket-decisions"); os.mkdir(self.home + "/.pocket-decisions"); os.chmod(self.home + "/.pocket-decisions", 0o775); with_umask("002", "hook start < ../input")
        self.assertEqual(stat.S_IMODE(os.stat(self.home + "/.pocket-decisions").st_mode), 0o700)
        with_umask("077", "withdraw Q12 moot")
        self.assertEqual([stat.S_IMODE(os.stat(p).st_mode) for p in (self.file, self.decided)], [0o640, 0o600])

    def test_one_odd_project_does_not_hide_the_others(self):
        for name, make in (("folder", os.mkdir), ("pipe", os.mkfifo), ("zero", lambda f: os.symlink("/dev/zero", f)),
                           ("digits", lambda f: self.write(EXAMPLE.replace("Q12", "Q" + "1" * 5000).replace("Bridge monitoring", "digits"), f)), ("big", lambda f: self.write("x" * 1000001, f))):
            os.mkdir(self.home + "/" + name); make(self.home + "/%s/QUESTION_TO_AUTHOR.md" % name)
            data = json.dumps({"session_id": name, "cwd": self.home + "/" + name})
            self.run_("add", self.home + "/" + name); self.run_("hook", "start", stdin=data, env={"CLAUDE_PROJECT_DIR": self.home + "/" + name})
        found = {p["name"]: bool(p["problems"]) for p in self.app(op="list")["projects"]}
        self.assertEqual((found.pop("Bridge monitoring"), sorted(found.values())), (False, [True] * len(found))); self.assertGreaterEqual(len(found), 4)

    def test_paths_are_quoted(self):
        folder = self.home + "/a$(touch PWNED) 'b"; os.mkdir(folder); self.write(EXAMPLE, folder + "/QUESTION_TO_AUTHOR.md"); self.run_("add", folder)
        out = self.hook("start", session="s9", env={"CLAUDE_PROJECT_DIR": folder})["hookSpecificOutput"]["additionalContext"]
        line = next(l for l in out.splitlines() if l.endswith(" answers"))
        self.run_("install", "--yes")
        r = subprocess.run(line, shell=True, cwd=self.home, env=self.env, stdout=subprocess.PIPE)
        self.assertEqual((r.returncode, r.stdout, os.path.exists(self.home + "/PWNED")), (0, b"No answers to carry out.\n", False))

    def test_told_of_only_what_was_printed(self):
        self.app(**self.answer(note="for 5 €"))
        with open("/dev/full", "w") as full:
            subprocess.run([sys.executable, HELPER, "answers"], cwd=self.project, env=self.env, stdout=full, stderr=subprocess.DEVNULL)
        self.assertFalse(self.listed()["questions"][0]["answer"]["delivered"])
        self.assertIn("5 €", self.run_("answers", env={"LC_ALL": "C", "PYTHONIOENCODING": "latin-1", "PYTHONUTF8": "0"})[1])

    def test_many_long_answers_come_in_parts(self):
        self.write(EXAMPLE[:EXAMPLE.index("## Q12")] + "\n".join(EXAMPLE[EXAMPLE.index("## Q13"):].replace("Q13", "Q%d" % i) for i in range(1, 6)))
        for i in range(5): self.app(**self.answer(i, id="answer%d" % i, reply="custom", note="%d" % i * 6000))
        first, second = self.run_("answers")[1], self.run_("answers")[1]
        self.assertIn("There are 2 more", first)
        for i in range(5): self.assertIn("%d" % i * 6000, first if i < 3 else second)


    def test_links_that_lead_outside(self):
        self.write("# mine\n", self.home + "/.bashrc"); os.mkdir(self.project + "/.git"); self.write("", self.project + "/.git/config")
        for target in ("../.bashrc", ".git/config", "/etc/passwd"):
            os.symlink(target, self.decided)
            self.assertIn("is a link", self.run_("withdraw", "Q12", "moot")[2])
            self.assertIn("is a link", " ".join(self.listed()["problems"]))
            os.unlink(self.decided)
        self.assertEqual((self.read(), self.read(self.home + "/.bashrc"), self.read(self.project + "/.git/config")), (EXAMPLE, "# mine\n", ""))
        os.unlink(self.file); self.write(EXAMPLE, self.home + "/other.md"); os.symlink("../other.md", self.file)
        self.assertEqual(self.listed()["questions"], []); self.assertIn("is a link", self.run_("withdraw", "Q12", "moot")[2])

    def test_half_a_character(self):
        a = self.answer(reply="custom", note="yes \ud83d", id="half01")
        self.assertEqual([self.result(a), self.result(a)], [{"result": "stored"}] * 2)
        self.assertEqual(self.listed()["questions"][0]["answer"]["note"], "yes \ufffd"); self.assertIn("yes \ufffd", self.run_("answers")[1])

    def test_what_follows_a_question_is_not_taken_along(self):
        self.write(EXAMPLE.replace("## Q13:", "## Notes\n\nMine.\n\n## Q13"))
        self.assertEqual(self.run_("withdraw", "Q12", "moot")[0], 0)
        self.assertIn("## Notes\n\nMine.\n\n## Q13", self.read()); self.assertNotIn("Notes", self.read(self.decided))

    def test_nothing_to_agree_with(self):
        self.write(EXAMPLE.replace("- A: Keep 200", "## Options\n\n- A: Keep 200"))
        self.assertIn("no recommendation", self.app(**self.answer())["error"])

    def test_the_decided_file_is_broken(self):
        self.write("# Decided questions\n\n```\nnot closed\n", self.decided); self.app(**self.answer())
        self.assertEqual(len(self.listed()["questions"]), 2); self.assertIn("not closed", self.run_("answers")[2])
        self.assertIn("not closed", json.dumps(self.hook("edit", tool_input={"file_path": self.file})))
        self.assertIn("not closed", self.hook("stop")["reason"]); self.hook("stop"); self.assertEqual(self.listed()["session"]["state"], "idle")

    def test_reworded_before_the_request_to_explain_was_read(self):
        self.app(**self.answer(reply="explain", note="What is a sampling rate?")); self.write(EXAMPLE.replace("4 TB", "5 TB"))
        self.assertIn("rewrite it again", self.run_("answers")[1])
        self.assertIsNotNone(self.listed()["questions"][0]["answer"])
        self.write(EXAMPLE.replace("4 TB", "4 TB, a lot")); self.assertIsNone(self.listed()["questions"][0]["answer"])

    def test_withdrawing_keeps_their_words_and_dropped_answers_stay_dropped(self):
        self.app(**self.answer(reply="custom", note="Keep it all")); self.run_("answers"); self.run_("reask", "k7f3qa")
        self.assertIn("answered again", self.run_("applied", "k7f3qa", "x")[2])
        self.app(**self.answer(id="second", reply="custom", note="Really all")); self.run_("answers"); self.run_("withdraw", "Q12", "moot")
        self.assertIn("> Really all", self.read(self.decided))


class Projects(Helper):
    """Choosing folders, their status, and the standard prompts."""

    def test_nothing_is_said_or_kept_elsewhere(self):
        other = self.home + "/other"; os.mkdir(other); mine = EXAMPLE.replace("now:", "then:"); self.write(mine, other + "/QUESTION_TO_AUTHOR.md")
        env = {"CLAUDE_PROJECT_DIR": other}
        for name, more in (("start", {}), ("prompt", {}), ("edit", {"tool_input": {"file_path": other + "/QUESTION_TO_AUTHOR.md"}}), ("stop", {})):
            self.assertEqual(self.hook(name, session="s2", env=env, **more), {}, name)
        self.assertEqual([p["name"] for p in self.app(op="list")["projects"]], ["Bridge monitoring"])
        # Chosen while its session runs: from the next prompt on.
        self.assertEqual(self.app(op="add", path=other + "/")["result"], "chosen")
        self.assertIn("One decision per question".lower(), json.dumps(self.hook("prompt", session="s2", env=env)).lower())
        self.assertEqual(len(self.app(op="list")["projects"]), 2)
        self.assertEqual(self.app(op="remove", path=other)["result"], "removed"); self.assertEqual(self.hook("start", session="s2", env=env), {})
        self.assertEqual(self.read(other + "/QUESTION_TO_AUTHOR.md"), mine)

    def test_a_session_started_below_the_project(self):
        os.mkdir(self.project + "/src"); self.hook("end")
        text = self.hook("start", session="s2", env={"CLAUDE_PROJECT_DIR": self.project + "/src"})["hookSpecificOutput"]["additionalContext"]
        self.assertIn(self.file, text); self.assertEqual(self.listed()["session"]["dir"], self.project + "/src")
        self.assertEqual(self.hook("start", session="s3", env={"CLAUDE_PROJECT_DIR": self.project + "2"}), {})

    def test_browsing(self):
        for d in ("bridge/.git", "Alpha", ".hidden", "zeta"): os.mkdir(self.home + "/" + d)
        self.write("", self.home + "/file"); os.symlink("zeta", self.home + "/link"); os.symlink("nowhere", self.home + "/dead")
        home = self.app(op="browse")
        self.assertEqual([(f["name"], f["chosen"], f["questions"], f["project"]) for f in home["folders"]],
                         [("Alpha", False, False, False), ("bridge", True, True, True), ("link", False, False, False), ("zeta", False, False, False)])
        self.assertEqual((home["path"], home["parent"], home["folders"][2]["path"]), (self.home, os.path.dirname(self.home), self.home + "/zeta"))
        self.assertEqual(self.app(op="browse", path=self.project)["chosen"], True); self.assertIsNone(self.app(op="browse", path="/")["parent"])
        for path in (".", 5, "/a\0b", self.home + "/none", self.home + "/file"): self.assertIn("error", self.app(op="browse", path=path), path)
        for path in ("/", self.home, os.path.dirname(self.home), self.home + "/none", self.home + "/file", "bridge", None): self.assertIn("error", self.app(op="add", path=path), path)
        self.assertEqual(self.run_("projects")[1], self.project + "\n")

    def test_the_status(self):
        def status(): p = self.listed(); return p["status"], p["prompt"]
        self.assertEqual(status(), ("ok", None))
        self.write(EXAMPLE.replace("now:", "then:")); self.assertEqual(status(), ("problems", "mend"))
        self.write("# Questions\n\n1. Which?\n"); self.assertEqual(status(), ("older", "convert"))
        # Which is left alone until the author says so.
        self.assertEqual([self.hook("stop"), self.hook("edit", tool_input={"file_path": self.file})], [{}, {}])
        os.unlink(self.file); self.assertEqual(status(), ("missing", "start"))
        os.rename(self.project, self.home + "/gone"); self.assertEqual(status(), ("problems", None))

    def test_sending_a_prompt(self):
        known = {p["kind"]: p for p in self.app(op="prompts")["prompts"]}
        self.assertEqual(sorted(known), ["convert", "mend", "start", "update"])
        a = {"op": "ask", "project": self.listed()["key"], "id": "ask001", "kind": "convert", "at": ""}
        self.assertEqual([self.result(a), self.result(a)], [{"result": "stored"}] * 2)
        self.assertEqual([(x["kind"], x["typed"]) for x in self.listed()["asks"]], [("convert", False)])
        for change in ({"kind": "else"}, {"id": "../x"}, {"project": "0" * 12}, {"kind": 5}): self.assertIn("error", self.app(**dict(a, **change)), change)
        text = self.hook("prompt", prompt=known["convert"]["line"])["hookSpecificOutput"]["additionalContext"]
        self.assertIn("One decision per question".lower(), text.lower()); self.assertIn("Keep the meaning of every open question", text); self.assertIn("check", text)
        self.assertEqual(self.listed()["asks"], []); self.assertEqual(self.result(a), {"result": "stored"}); self.assertEqual(self.listed()["asks"], [])

    MESSAGE = "I wrote to you in Pocket Decisions: read my message and act on it."

    def write_to(self, id, note, **more): return self.result(dict({"op": "ask", "project": self.listed()["key"], "id": id, "kind": "message", "note": note, "at": "2026-12-24T09:00:00Z"}, **more))

    def test_a_message(self):
        self.assertIn("message", self.app(op="list")["can"]); self.assertNotIn("message", [p["kind"] for p in self.app(op="prompts")["prompts"]])
        self.assertEqual([self.write_to("msg001", " Go on with the paper.\n\nFigures first. ")] * 2, [{"result": "stored"}] * 2)
        for bad in (("msg002", " "), ("msg002", "x" * 6001), ("msg002", 5), ("../x", "x")): self.assertIn("error", self.write_to(*bad), bad)
        self.assertIn("error", self.write_to("msg002", "with words", kind="update")); self.assertIn("error", self.write_to("msg002", "x", project="0" * 12))
        p = self.listed(); self.assertEqual(([(a["kind"], a["note"]) for a in p["asks"]], p["message"]), ([("message", "Go on with the paper.\n\nFigures first.")], None))
        # Typed into the session, it only says how to read it.
        said = self.hook("prompt", prompt=self.MESSAGE)["hookSpecificOutput"]["additionalContext"]
        self.assertIn("answers", said); self.assertNotIn("paper", said); self.assertEqual(len(self.listed()["asks"]), 1)
        out = self.run_("answers")[1]; self.assertIn("> Go on with the paper.\n>\n> Figures first.", out); self.assertIn("as if they had typed it", out); self.assertNotIn("No answers", out)
        p = self.listed(); self.assertEqual((p["asks"], p["message"]["note"], p["message"]["at"]), ([], "Go on with the paper.\n\nFigures first.", "2026-12-24T09:00:00Z"))
        self.assertEqual(self.run_("answers")[1], "No answers to carry out.\n"); self.assertEqual(self.hook("prompt", prompt=self.MESSAGE)["decision"], "block")
        # Sent again, as its reply got lost, it isn't there twice. A newer one takes its place.
        self.write_to("msg001", "Go on with the paper.\n\nFigures first."); self.assertEqual(self.listed()["asks"], [])
        self.write_to("msg003", "Stop."); self.app(op="cancel", project=p["key"], id="msg003"); self.assertEqual(self.listed()["message"]["id"], "msg001")
        self.write_to("msg004", "Stop now."); self.run_("answers"); self.assertEqual(self.listed()["message"]["note"], "Stop now.")

    def test_messages_and_answers_are_read_together(self):
        for i in range(4): self.write_to("msg00%d" % i, "Message %d." % i)
        self.app(**self.answer(note="only for 2025")); out = self.run_("answers")[1]
        self.assertIn("> Message 2.", out); self.assertNotIn("Message 3", out); self.assertIn("1 more", out); self.assertNotIn("2025", out)
        self.assertFalse(self.listed()["questions"][0]["answer"]["delivered"])
        out = self.run_("answers")[1]; self.assertLess(out.index("> Message 3."), out.index("> only for 2025")); self.assertTrue(self.listed()["questions"][0]["answer"]["delivered"])

    def test_a_message_when_the_file_is_broken_or_missing(self):
        self.write(EXAMPLE + "\n```\n"); self.write_to("msg001", "Mend it, please."); code, out, err = self.run_("answers")
        self.assertIn("> Mend it, please.", out); self.assertEqual(code, 1); self.assertIn("Mend ", err); self.assertEqual(self.listed()["asks"], [])
        os.unlink(self.file); self.write_to("msg002", "Start."); self.assertIn("> Start.", self.run_("--file", self.file, "answers")[1])

    def test_no_more_is_read_at_once_than_claude_is_shown(self):
        self.write(EXAMPLE + "".join("\n## Q%d: T%d?\n\n- Needed: soon\n\nText.\n\nRecommendation: do it.\n" % (i, i) for i in range(20, 24)))
        for i in range(3): self.write_to("msg00%d" % i, "m" * 5990)
        for i in range(4): self.app(**self.answer(2 + i, id="answ0%d" % i, reply="custom", note="n" * 5000))
        out = self.run_("answers")[1]; self.assertLess(len(out), 25000); self.assertIn("run this again", out); self.assertEqual((out.count("m" * 5990), "nnn" in out), (3, False))
        self.assertFalse(any(q["answer"]["delivered"] for q in self.listed()["questions"][2:]))
        for told in (3, 4): self.assertLess(len(self.run_("answers")[1]), 25000); self.assertEqual(sum(q["answer"]["delivered"] for q in self.listed()["questions"][2:]), told)

    def test_messages_show_whatever_the_file_is(self):
        self.write_to("msg001", "Go on."); os.rename(self.file, self.home + "/out.md"); os.symlink(self.home + "/out.md", self.file); p = self.listed()
        self.assertEqual((p["status"], [a["note"] for a in p["asks"]]), ("problems", ["Go on."]))
        self.app(op="cancel", project=p["key"], id="msg001"); self.assertEqual(self.listed()["asks"], [])

    def test_a_prompt_that_an_older_helper_stored(self):
        key = self.listed()["key"]; self.app(op="ask", project=key, id="old001", kind="update", at=""); path = self.home + "/.pocket-decisions/projects/%s/asks/old001.json" % key
        old = json.loads(self.read(path)); del old["note"]; self.write(json.dumps(old), path); p = self.listed()
        self.assertEqual((p["status"], [(a["kind"], a["note"]) for a in p["asks"]]), ("ok", [("update", None)]))

    def test_how_the_work_stands(self):
        self.assertEqual(self.listed()["work"], "going on")
        for said, work in (("Finished", "finished"), ("paused", "paused"), ("nearly there", None), ("", None)):
            self.write(EXAMPLE.replace("work: going on", "work: " + said)); self.assertEqual((self.listed()["work"], self.listed()["problems"]), (work, []))

    def test_taking_a_prompt_back(self):
        key = self.listed()["key"]; self.app(op="ask", project=key, id="ask001", kind="update", at="")
        self.assertEqual(self.app(op="cancel", project=key, id="ask001")["result"], "cancelled")
        self.assertEqual(self.listed()["asks"], []); self.assertEqual(self.app(op="cancel", project=key, id="ask001")["result"], "cancelled")  # the reply may have got lost
        # One that is still on its way when it is taken back doesn't arrive after all.
        self.assertEqual(self.app(op="cancel", project=key, id="ask002")["result"], "cancelled"); self.app(op="ask", project=key, id="ask002", kind="message", note="Go on.", at=""); self.assertEqual(self.listed()["asks"], [])
        for i in ("msg001", "msg002"): self.write_to(i, "Say " + i)
        self.run_("answers"); self.assertEqual([self.app(op="cancel", project=key, id=i)["result"] for i in ("msg001", "msg002")], ["received"] * 2); self.assertEqual(self.listed()["message"]["id"], "msg002")
        self.app(**self.answer())
        for bad in (dict(id="k7f3qa"), dict(id="../../x"), dict(id=5), dict(project="0" * 12)): self.assertIn("error", self.app(**dict(dict(op="cancel", project=key, id="ask003"), **bad)))
        self.assertTrue(self.listed()["questions"][0]["answer"])

    def test_a_prompt_nobody_took_is_for_the_next_session(self):
        key = self.listed()["key"]; self.app(op="ask", project=key, id="ask001", kind="update", at="")
        folder = self.home + "/.pocket-decisions/projects/%s/typed" % key; os.mkdir(folder); self.write('{"sent": 1, "tries": 3}', folder + "/ask001")
        self.hook("end"); self.hook("start", session="n", source="startup"); self.assertFalse(self.listed()["asks"][0]["typed"])

    def test_one_odd_project_does_not_stop_the_others(self):
        for name in ("a-odd", "z-odd"):
            os.mkdir(self.home + "/" + name); os.symlink("../elsewhere.md", self.home + "/%s/QUESTION_TO_AUTHOR.md" % name); self.run_("add", self.home + "/" + name)
        self.write("x", self.home + "/elsewhere.md"); mine = next(p for p in self.app(op="list")["projects"] if p["folder"] == self.project)
        self.app(op="ask", project=mine["key"], id="ask001", kind="update", at="")
        line = next(p["line"] for p in self.app(op="prompts")["prompts"] if p["kind"] == "update")
        self.assertIn("add every decision", json.dumps(self.hook("prompt", prompt=line)))

    def test_a_settled_question_of_an_older_layout(self):
        text = "# Questions\n\n## Q1: Which?\n\nThis.\n\n## Q2: When?\n\nNow.\n"; self.write(text); edit = dict(tool_input={"file_path": self.file})
        self.hook("edit", **edit); self.hook("stop"); self.write(text[:text.index("## Q2")])
        self.assertEqual((self.hook("edit", **edit), self.hook("stop")), ({}, {})); self.assertEqual((self.listed()["status"], self.listed()["prompt"]), ("older", "convert"))

    def test_bringing_an_older_layout_up_to_date(self):
        for kind, part in (("update", "add every decision"), ("start", "Go through what you know")):
            ask = lambda: self.app(op="ask", project=self.listed()["key"], id="ask%s%d" % (kind, len(self.read())), kind=kind, at="")
            line = next(p["line"] for p in self.app(op="prompts")["prompts"] if p["kind"] == kind)
            self.write(EXAMPLE); ask(); self.assertIn("mend what it reports", json.dumps(self.hook("prompt", prompt=line)))
            self.write("# Questions\n\n1. Which?\n"); ask(); text = json.dumps(self.hook("prompt", prompt=line))
            self.assertIn(part, text); self.assertNotIn("mend what it reports", text)

    def test_trouble_of_an_answer_since_read(self):
        self.app(**self.answer()); info = self.home + "/.pocket-decisions/projects/%s/info.json" % self.listed()["key"]
        self.write(json.dumps(dict(json.loads(self.read(info)), trouble="some")), info); self.run_("answers"); self.assertIsNone(self.listed()["trouble"])

    def test_browsing_many(self):
        many = self.home + "/many"; os.mkdir(many); [os.mkdir(many + "/d%03d" % i) for i in range(201)]; os.symlink("../bridge", many + "/link")
        found = {f["name"]: f for f in self.app(op="browse", path=many)["folders"]}
        self.assertEqual((len(found), found["link"]["chosen"], found["link"]["path"], found["d000"]["chosen"]), (202, True, self.project, False))
        os.makedirs(self.home + "/far/s"); os.mkdir(self.home + "/far/x"); os.symlink("../far/s", many + "/s"); os.symlink("s/../x", many + "/y")
        path = {f["name"]: f for f in self.app(op="browse", path=many)["folders"]}["y"]["path"]; self.assertEqual(os.path.realpath(path), self.home + "/far/x")

    def noted(self, folder, start=None, **more):
        """A session that Claude Code notes, but of which no hook told."""
        p = subprocess.Popen(["sleep", "60"]); self.addCleanup(lambda: (p.kill(), p.wait())); os.makedirs(self.home + "/.claude/sessions", exist_ok=True)
        with open("/proc/%d/stat" % p.pid) as f: real = f.read().rsplit(")", 1)[1].split()[19]
        self.write(json.dumps(dict({"pid": p.pid, "cwd": folder, "kind": "interactive", "procStart": start or real}, **more)), self.home + "/.claude/sessions/%d.json" % p.pid)
        return p.pid, real

    def test_one_that_was_open_before_the_helper(self):
        self.hook("end"); self.app(op="ask", project=self.listed()["key"], id="ask001", kind="update", at="")
        self.assertFalse(self.listed()["silent"]); self.assertIn("no session is running", self.listed()["trouble"])
        os.mkdir(self.project + "/sub"); pid, start = self.noted(self.project + "/sub")
        self.assertTrue(self.listed()["silent"]); self.assertIn("type any message", self.listed()["trouble"]); self.assertEqual(self.app(op="list")["elsewhere"], [])
        # Once a hook told of it, it is as any other.
        path = self.home + "/.pocket-decisions/sessions/s1.json"
        self.write(json.dumps(dict(json.loads(self.read(path)), pid=pid, pid_start=start, state="idle")), path)
        self.assertFalse(self.listed()["silent"]); self.assertTrue(self.listed()["session"]["running"]); self.assertNotIn("type any message", self.listed()["trouble"] or "")

    def test_one_that_a_program_runs_is_not_waited_for(self):
        # No hook will ever tell of it: there is nobody to type in it.
        self.hook("end"); os.mkdir(self.home + "/tools")
        for folder in (self.project, self.home + "/tools"): self.noted(folder, entrypoint="sdk-cli")
        self.assertFalse(self.listed()["silent"]); self.assertEqual(self.app(op="list")["elsewhere"], [])
        self.noted(self.project, entrypoint="cli"); self.assertTrue(self.listed()["silent"])

    def test_one_that_is_heard_of_beside_a_silent_one(self):
        with open("/proc/self/stat") as f: start = f.read().rsplit(")", 1)[1].split()[19]
        path = self.home + "/.pocket-decisions/sessions/s1.json"; self.write(json.dumps(dict(json.loads(self.read(path)), pid=os.getpid(), pid_start=start)), path)
        self.noted(self.project); self.assertFalse(self.listed()["silent"])

    def test_where_claude_runs_outside_the_projects(self):
        self.hook("end")
        for d in ("study", "paper", "zeta"): os.mkdir(self.home + "/" + d)
        os.symlink("study", self.home + "/link"); self.noted(self.home + "/link"); self.noted(self.home + "/study")
        # Not one of another machine, or that has ended; nor what is no session in a terminal, or no project.
        self.noted(self.home + "/paper", start="1"); self.noted(self.home + "/paper", kind="bg"); self.noted(self.home + "/paper", parkedJobId="a1")
        self.noted(self.home); self.noted(self.home + "/none"); self.noted("paper"); self.noted(None); self.write("{", self.home + "/.claude/sessions/1.json"); self.write("[]", self.home + "/.claude/sessions/2.json")
        self.assertEqual(self.app(op="list")["elsewhere"], [self.home + "/study"]); self.assertFalse(self.listed()["silent"])
        self.assertEqual([f["name"] for f in self.app(op="browse")["folders"] if f["session"]], ["link", "study"])
        # One that is heard of, in a folder that isn't chosen.
        self.hook("start", session="s2", env={"CLAUDE_PROJECT_DIR": self.home + "/zeta"}); pid, start = self.noted(self.project)
        path = self.home + "/.pocket-decisions/sessions/s2.json"; self.write(json.dumps(dict(json.loads(self.read(path)), pid=pid, pid_start=start)), path)
        self.assertEqual(self.app(op="list")["elsewhere"], [self.home + "/study", self.home + "/zeta"])
        self.run_("add", self.home + "/study"); found = self.app(op="list"); self.assertEqual(found["elsewhere"], [self.home + "/zeta"])
        self.assertEqual([p["silent"] for p in found["projects"]], [False, True])

    def test_one_that_is_heard_of_is_where_the_hook_said(self):
        self.hook("end"); os.mkdir(self.home + "/tools"); pid, start = self.noted(self.home + "/tools"); path = self.home + "/.pocket-decisions/sessions/s1.json"
        self.assertEqual(self.app(op="list")["elsewhere"], [self.home + "/tools"])
        self.write(json.dumps(dict(json.loads(self.read(path)), pid=pid, pid_start=start, state="idle")), path); self.assertEqual(self.app(op="list")["elsewhere"], [])

    def test_an_older_layout_is_left_as_it_is(self):
        self.write("# Questions\n\n1. Which?\n"); text = json.dumps(self.hook("start", session="n", source="startup")); self.assertIn("Leave it as it is", text)
        self.app(op="ask", project=self.listed()["key"], id="ask001", kind="convert", at="")
        line = next(p["line"] for p in self.app(op="prompts")["prompts"] if p["kind"] == "convert")
        self.assertNotIn("Leave it as it is", json.dumps(self.hook("prompt", session="n", prompt=line)))

    def test_other_folders_are_chosen(self):
        sub = self.project + "/sub"; os.mkdir(sub); env = {"CLAUDE_PROJECT_DIR": sub}; self.hook("end")
        self.hook("start", session="s2", env=env); self.hook("edit", session="s2", env=env, tool_input={"file_path": self.file})
        self.run_("remove", self.project); self.run_("add", sub); self.write(EXAMPLE.replace("now:", "then:"))
        self.assertEqual(self.hook("stop", session="s2", env=env), {})
        self.app(op="ask", project=self.listed()["key"], id="ask001", kind="start", at="")
        line = next(p["line"] for p in self.app(op="prompts")["prompts"] if p["kind"] == "start")
        self.assertIn(sub, self.hook("prompt", session="s2", env=env, prompt=line)["hookSpecificOutput"]["additionalContext"])

    def test_a_line_meant_for_another_session(self):
        lines = ["I answered Q12 and Q13 in Pocket Decisions: read my answers and carry them out."] + [p["line"] for p in self.app(op="prompts")["prompts"]]
        for line in lines: self.assertEqual(self.hook("prompt", prompt=line)["decision"], "block", line)
        self.assertEqual(self.hook("prompt", session="x", env={"CLAUDE_PROJECT_DIR": self.home}, prompt=lines[0])["decision"], "block")
        self.app(**self.answer()); self.assertIn("answers", self.hook("prompt", prompt=lines[0])["hookSpecificOutput"]["additionalContext"])
        self.assertEqual(self.hook("prompt", prompt="I answered your mail"), {})

    def test_a_line_that_came_out_in_another_session(self):
        other = self.home + "/other"; os.mkdir(other); self.write(EXAMPLE, other + "/QUESTION_TO_AUTHOR.md"); self.run_("add", other)
        env = {"CLAUDE_PROJECT_DIR": other}; self.hook("start", session="s2", env=env); self.app(**self.answer())
        theirs = next(p for p in self.app(op="list")["projects"] if p["folder"] == other)
        self.app(**dict(self.answer(id="other1"), project=theirs["key"], wording=theirs["questions"][0]["wording"]))
        line = "I answered Q12 in Pocket Decisions: read my answers and carry them out."
        folder = self.home + "/.pocket-decisions/projects/%s/typed/" % self.listed()["key"]; os.mkdir(folder)
        self.write(json.dumps({"line": line, "at": time.time()}), folder + "k7f3qa")
        self.assertEqual(self.hook("prompt", session="s2", env=env, prompt=line)["decision"], "block")
        state = lambda name: json.loads(self.read(self.home + "/.pocket-decisions/sessions/%s.json" % name))["state"]
        self.assertEqual((state("s1"), state("s2")), ("moved", "idle")); self.assertIn("agent view", json.loads(self.read(self.home + "/.pocket-decisions/projects/%s/info.json" % self.listed()["key"]))["trouble"])
        self.assertNotIn("decision", self.hook("prompt", prompt=line)); self.assertEqual(state("s1"), "working")
        # One typed there longer ago has nothing to do with it.
        self.write(json.dumps({"line": line, "at": time.time() - 70}), folder + "k7f3qa")
        self.assertNotIn("decision", self.hook("prompt", session="s2", env=env, prompt=line)); self.assertEqual(state("s1"), "working")


class Sessions(Helper):
    def change(self, name, **more):
        path = self.home + "/.pocket-decisions/sessions/%s.json" % name
        self.write(json.dumps(dict(json.loads(self.read(path)), **more)), path)
    def owns(self, session): return self.listed_info()["owner"] == session
    def listed_info(self): return json.loads(self.read(self.home + "/.pocket-decisions/projects/%s/info.json" % self.listed()["key"]))

    def test_the_second_in_a_folder_gets_a_file_of_its_own(self):
        # The test itself stands for the first one's claude.
        with open("/proc/self/stat") as f: start = f.read().rsplit(")", 1)[1].split()[19]
        self.change("s1", pid=os.getpid(), pid_start=start)
        text = self.hook("start", session="s2")["hookSpecificOutput"]["additionalContext"]
        self.assertIn("QUESTION_TO_AUTHOR.<topic>.md", text); self.assertIn("leave that file to it", text); self.assertTrue(self.owns("s1"))
        self.change("s1", pid_start="1"); self.hook("start", session="s3"); self.assertTrue(self.owns("s3"))

    def test_one_that_died_on_another_machine(self):
        self.change("s1", host="elsewhere"); sign = self.home + "/.pocket-decisions/sessions/s1.watcher"; self.write("", sign)
        self.hook("start", session="s2"); self.assertTrue(self.owns("s1"))
        self.assertTrue(self.listed()["session"]["running"])
        os.utime(sign, (time.time() - 400,) * 2); self.hook("start", session="s3"); self.assertTrue(self.owns("s3"))

    def test_compacting_in_the_middle_of_a_turn(self):
        self.app(**self.answer()); self.run_("answers"); self.hook("prompt")
        text = json.dumps(self.hook("start", source="compact", hook_event_name="SessionStart"))
        self.assertIn("not carried out yet", text); self.assertEqual(self.listed()["session"]["state"], "working")
        self.assertTrue(self.listed()["questions"][0]["answer"]["delivered"])
        self.hook("start", source="clear"); self.assertFalse(self.listed()["questions"][0]["answer"]["delivered"])

    def alive(self, name):
        with open("/proc/self/stat") as f: self.change(name, pid=os.getpid(), pid_start=f.read().rsplit(")", 1)[1].split()[19])

    def session(self, name): return json.loads(self.read(self.home + "/.pocket-decisions/sessions/%s.json" % name))

    def background(self, session, note=None, **data):
        """A hook of a session of the agent view, and Claude Code's own note of it."""
        path = self.home + "/claude-bg"; os.makedirs(self.home + "/.claude/sessions", exist_ok=True)
        noting = "" if note is None else "echo '%s' > \"$HOME/.claude/sessions/$$.json\"\n" % json.dumps(note)
        self.write('#!/bin/sh\n%s"%s" "%s" hook start\ntrue\n' % (noting, sys.executable, HELPER), path); os.chmod(path, 0o700)
        subprocess.run([path, "--bg-pty-host"], input=json.dumps(dict(data, session_id=session, cwd=self.project, hook_event_name="SessionStart")).encode(),
                       env=self.env, stdout=subprocess.DEVNULL)

    def test_the_agent_view(self):
        self.alive("s1"); self.background("spare", source="startup")
        self.assertFalse(os.path.exists(self.home + "/.pocket-decisions/sessions/spare.json")); self.assertTrue(self.owns("s1"))
        self.background("fork", source="fork")
        self.assertTrue(self.owns("fork")); self.assertEqual(self.state("s1"), "moved")
        self.assertTrue(self.listed()["session"] is not None)
        # It is this one's pane again once it takes a prompt.
        self.hook("prompt"); self.assertEqual(self.state("s1"), "working"); self.assertTrue(self.owns("s1"))
    def note(self, **said):
        os.makedirs(self.home + "/.claude/sessions", exist_ok=True); self.write(json.dumps(said), self.home + "/.claude/sessions/%d.json" % os.getpid())

    def stands(self): p = self.listed()["session"]; return p["state"], p["since"], p["turn"]

    def test_what_it_is_doing(self):
        """What Claude Code notes of itself counts, not only when a turn starts and ends."""
        self.alive("s1"); self.hook("prompt"); self.assertEqual(self.stands()[0], "working")
        self.hook("stop"); state, since, turn = self.stands(); self.assertEqual((state, turn), ("idle", since))
        at = dict(statusUpdatedAt=1798101613140)
        for status, state in (("busy", "working"), ("shell", "background"), ("idle", "idle")):
            self.note(status=status, **at); self.assertEqual(self.stands()[:2], (state, "2026-12-24T08:40:13Z"))
        # The turn is still the same one, but a dialog is news.
        last = self.home + "/.pocket-decisions/sessions/s1.last"; self.write(json.dumps(dict(json.loads(self.read(last)), at="2026-12-24T08:00:00Z")), last)
        self.assertEqual(self.stands()[2], "2026-12-24T08:00:00Z"); self.assertIsNone(self.listed()["session"]["asks"])
        self.note(status="waiting", waitingFor="dialog open", **at); self.assertEqual(self.stands(), ("asking",) + ("2026-12-24T08:40:13Z",) * 2)
        self.assertEqual(self.listed()["session"]["asks"], "dialog open")
        # Something new, or nothing: then it is as the hooks said.
        for odd in (dict(status="dancing"), dict(status=5), {}, dict(status="idle", statusUpdatedAt="?")): self.note(**odd); self.assertEqual(self.stands()[0], "idle", odd)
        self.hook("end"); self.note(status="busy"); self.assertEqual((self.listed()["session"]["running"], self.stands()[0], self.stands()[2]), (False, "ended", None))

    def test_what_goes_on_after_the_turn(self):
        self.alive("s1"); job = {"id": "b1", "type": "shell", "status": "running"}
        self.hook("stop", background_tasks=[job]); self.assertEqual(self.stands()[0], "background")
        self.note(status="idle"); self.assertEqual(self.stands()[0], "idle")  # Claude Code knows better
        self.hook("stop", background_tasks=[], session_crons=[{"id": "c1"}]); self.assertEqual(self.stands()[0], "later")
        self.note(status="busy"); self.assertEqual(self.stands()[0], "working")
        self.hook("stop"); self.note(status="idle"); self.assertEqual(self.stands()[0], "idle")

    def test_a_turn_that_ended_without_saying_so(self):
        """Interrupted, or failed: no hook tells of that, but Claude Code notes that it is idle."""
        self.alive("s1"); self.hook("stop", last_assistant_message="Done."); self.note(status="idle", statusUpdatedAt=1798101613140); before = self.stands()[2]
        time.sleep(1.1); self.hook("prompt"); self.note(status="busy", statusUpdatedAt=1798101813140); self.assertEqual(self.listed()["session"]["last"]["text"], "Done.")
        self.note(status="idle", statusUpdatedAt=1798109913140); state, since, turn = self.stands(); self.assertEqual((state, since), ("idle", "2026-12-24T10:58:33Z"))
        self.assertNotEqual(turn, before); self.assertIsNone(self.listed()["session"]["last"])
        self.note(status="idle", statusUpdatedAt=1798109999140); self.assertEqual(self.stands()[2], turn)  # still the same one

    def test_two_turns_in_a_row_that_failed(self):
        self.alive("s1"); marks = []
        for i in range(2):
            self.hook("prompt"); self.note(status="busy", statusUpdatedAt=1798101813140); self.stands(); self.note(status="idle", statusUpdatedAt=1798109913140 + i); marks.append(self.stands()[2]); time.sleep(1.1)
        self.assertNotEqual(*marks)

    def test_a_turn_ends_whatever_the_questions_file_is(self):
        self.alive("s1"); os.rename(self.file, self.home + "/out.md"); os.symlink(self.home + "/out.md", self.file); marks = []
        for i in range(2):
            for name in ("prompt", "stop"): self.run_("hook", name, stdin=json.dumps({"session_id": "s1", "cwd": self.project, "last_assistant_message": "Done %d." % i}))
            s = self.listed()["session"]; self.assertEqual((s["state"], s["last"]["text"]), ("idle", "Done %d." % i)); marks.append(s["turn"]); time.sleep(1.1)
        self.assertNotEqual(*marks)

    def test_a_turn_that_no_prompt_started(self):
        """After an accepted plan with its context cleared."""
        self.hook("start", source="clear"); self.alive("s1"); self.assertEqual(self.stands()[0], "opened")
        self.hook("stop", last_assistant_message="Carried out."); self.assertEqual(self.stands()[0], "idle"); self.assertTrue(self.stands()[2])

    def test_a_first_turn_that_was_interrupted(self):
        self.hook("start", source="startup"); self.alive("s1"); self.note(status="idle", statusUpdatedAt=1798101613140); self.assertEqual(self.stands()[::2], ("opened", None))
        self.hook("prompt"); self.note(status="idle", statusUpdatedAt=1798101813140); self.assertEqual(self.stands()[0], "idle"); self.assertTrue(self.stands()[2])

    def test_one_that_was_only_opened(self):
        for source in ("startup", "clear"):
            self.hook("end"); self.hook("start", session="s2", source=source); self.alive("s2"); self.assertEqual(self.stands()[::2], ("opened", None))
            self.hook("prompt", session="s2"); self.assertEqual(self.stands()[0], "working"); self.hook("stop", session="s2"); self.assertEqual(self.stands()[0], "idle"); self.assertTrue(self.stands()[2])
        self.hook("end", session="s2"); self.hook("start", session="s2", source="resume"); self.alive("s2"); self.assertEqual(self.stands()[0], "idle")

    def test_odd_notes_and_hooks(self):
        self.alive("s1"); self.hook("stop")
        for odd in (dict(status=["x"]), dict(status="idle", statusUpdatedAt=1e300), dict(status="idle", statusUpdatedAt=1e20), dict(status="idle", statusUpdatedAt=float("nan")), dict(status="waiting", waitingFor={"a": 1})):
            self.note(**odd); self.assertIn(self.stands()[0], ("idle", "asking"), odd); self.assertEqual(self.listed()["status"], "ok")
        self.note(); self.hook("prompt"); self.hook("stop", background_tasks=3, session_crons={"a": 1}); self.assertEqual(self.stands()[0], "idle")

    def test_nothing_is_kept_of_what_is_said_elsewhere(self):
        self.app(op="remove", path=self.project); self.hook("stop", last_assistant_message="Between us.")
        self.assertNotIn("Between", self.read(self.home + "/.pocket-decisions/sessions/s1.last"))

    def test_one_that_is_gone_or_went_away_has_no_turn(self):
        self.alive("s1"); self.hook("stop"); self.note(status="idle"); self.assertTrue(self.stands()[2])
        self.change("s1", state="moved"); self.assertEqual(self.stands()[::2], ("moved", None))
        self.change("s1", state="idle", pid_start="1"); self.assertIsNone(self.stands()[2])

    def test_the_last_message(self):
        self.alive("s1"); self.assertIsNone(self.listed()["session"]["last"]); self.hook("stop"); self.assertIsNone(self.listed()["session"]["last"])
        self.hook("stop", last_assistant_message=" Done:\n\n- all 30 files \n"); last = self.listed()["session"]["last"]
        self.assertEqual((last["text"], last["at"]), ("Done:\n\n- all 30 files", self.stands()[2]))
        self.hook("stop", last_assistant_message="x" * 5000); text = self.listed()["session"]["last"]["text"]; self.assertEqual((len(text), text[-2:]), (4000, "x\u2026"))
        self.hook("stop", last_assistant_message=None); self.assertIsNone(self.listed()["session"]["last"])
        # Also when it ends its turn with a mistake in the file.
        self.write(EXAMPLE.replace("Recommendation: C, because", "It is C, because")); self.assertEqual(self.hook("stop", last_assistant_message="Hm.")["decision"], "block")
        self.assertEqual(self.listed()["session"]["last"]["text"], "Hm.")

    def test_another_terminal_went_to_the_agent_view(self):
        self.alive("s1"); self.note(); self.background("fork", source="fork"); self.assertNotEqual(self.state("s1"), "moved")
        self.note(parkedJobId="a1"); self.background("fork2", source="fork"); self.assertEqual(self.state("s1"), "moved")

    def test_what_the_agent_view_left_behind_keeps_nothing(self):
        self.alive("s1"); self.note(); self.hook("start", session="s2"); self.assertTrue(self.owns("s1"))
        self.note(parkedJobId="a1"); self.hook("start", session="s3"); self.assertTrue(self.owns("s3"))

    def state(self, name): return json.loads(self.read(self.home + "/.pocket-decisions/sessions/%s.json" % name))["state"]

    def test_one_in_the_background_makes_way(self):
        self.background("fork", source="fork"); self.alive("fork"); self.assertTrue(self.owns("fork"))
        self.assertIn("go in " + self.file, self.hook("start", session="s2")["hookSpecificOutput"]["additionalContext"]); self.assertTrue(self.owns("s2"))

    def test_one_at_work_in_the_background_keeps_it(self):
        self.background("fork", source="fork"); self.alive("fork"); self.change("fork", state="working"); self.app(**self.answer()); self.run_("answers")
        self.hook("start", session="s2", source="startup"); self.assertTrue(self.owns("fork")); self.assertTrue(self.listed()["questions"][0]["answer"]["delivered"])
        # Done, it makes way: not to that one, with work of its own, but to the next.
        self.change("fork", state="idle"); self.hook("prompt", session="s2"); self.hook("stop", session="s2"); self.assertTrue(self.owns("fork"))
        self.assertIn("go in " + self.file, json.dumps(self.hook("start", session="s3", source="startup"))); self.assertTrue(self.owns("s3"))

    def other(self, name):
        """Lets it run as a claude of its own."""
        p = subprocess.Popen(["sleep", "60"]); self.addCleanup(lambda: (p.kill(), p.wait()))
        os.makedirs(self.home + "/.claude/sessions", exist_ok=True); self.write("{}", self.home + "/.claude/sessions/%d.json" % p.pid)
        with open("/proc/%d/stat" % p.pid) as f: self.change(name, pid=p.pid, pid_start=f.read().rsplit(")", 1)[1].split()[19])

    def test_a_second_one_does_not_inherit_the_questions(self):
        self.alive("s1"); self.note(); self.hook("start", session="s2", source="startup"); self.other("s2"); self.app(**self.answer())
        def busy(): self.hook("prompt", session="s2"); self.hook("stop", session="s2")
        self.note(parkedJobId="a1"); busy(); self.assertTrue(self.owns("s1"))
        # Nobody has them now, and that is said.
        self.change("s1", state="moved"); busy(); self.assertTrue(self.owns("s1")); self.assertIn("agent view", self.listed()["trouble"])
        self.background("fork", source="fork"); self.assertTrue(self.owns("fork")); self.other("fork"); busy(); self.assertTrue(self.owns("fork"))
        self.assertIn("Another session", json.dumps(self.hook("edit", session="s2", tool_input={"file_path": self.file}))); self.assertTrue(self.owns("fork"))
        # The one that asked is used again.
        self.hook("prompt"); self.assertTrue(self.owns("s1"))

    def test_one_that_is_closed_and_resumed_keeps_its_questions(self):
        self.alive("s1"); self.other("s1"); self.hook("start", session="s2", source="startup"); self.other("s2"); self.app(**self.answer())
        def busy(): self.hook("prompt", session="s2"); self.hook("stop", session="s2")
        self.hook("end"); busy(); self.hook("start", session="s2", source="compact"); busy()
        self.assertTrue(self.owns("s1")); self.assertIn("isn't running", self.listed()["trouble"])
        self.hook("start", source="resume"); self.assertTrue(self.owns("s1")); self.assertNotIn("isn't running", self.listed()["trouble"] or "")
        # The other may be told to take over, or be started again.
        self.hook("end"); self.assertNotIn("Another session", json.dumps(self.hook("edit", session="s2", tool_input={"file_path": self.file}))); self.assertTrue(self.owns("s2"))
        self.hook("start", source="resume"); self.assertTrue(self.owns("s2")); self.hook("end", session="s2"); self.hook("start", source="resume"); self.assertTrue(self.owns("s1"))
        # Without a file, nobody asked anything.
        self.hook("start", session="s3", source="startup"); self.other("s3"); self.hook("end"); os.unlink(self.file); self.hook("prompt", session="s3"); self.assertTrue(self.owns("s3"))

    def test_a_branch_of_the_second_one_does_not_inherit_them_either(self):
        self.alive("s1"); self.other("s1"); path = self.home + "/claude"
        # The same process goes on as another session.
        self.write('#!/bin/sh\nfor i in 1 2 3; do "%s" "%s" hook $1 < "$HOME/in$i"; echo; shift; done\n' % (sys.executable, HELPER), path); os.chmod(path, 0o700)
        def put(i, name, event="SessionStart", **more): self.write(json.dumps(dict(more, session_id=name, cwd=self.project, hook_event_name=event)), self.home + "/in%d" % i)
        put(1, "s2", source="startup"); put(2, "s1", "SessionEnd"); put(3, "s2b", source="fork")
        out = subprocess.run([path, "start", "end", "start"], env=self.env, stdout=subprocess.PIPE).stdout.decode()
        self.assertEqual(out.count("leave that file to it"), 2); self.assertTrue(self.owns("s1"))
        # One of the session that has them does.
        put(1, "s3", source="startup"); put(2, "s3", "UserPromptSubmit", prompt="hello"); put(3, "s3b", source="fork")
        out = subprocess.run([path, "start", "prompt", "start"], env=self.env, stdout=subprocess.PIPE).stdout.decode()
        self.assertNotIn("leave that file to it", out); self.assertTrue(self.owns("s3b"))

    def test_a_branch_is_of_the_session_just_before(self):
        # Known since long, resumed in a Claude that did something else before.
        self.hook("start", session="s2", source="startup"); self.alive("s1"); self.other("s1"); self.project_info(self.listed()["key"], owner="s1")
        data = lambda name, event="SessionStart", **more: json.dumps(dict(more, session_id=name, cwd=self.project, hook_event_name=event)); path = self.home + "/claude"
        for i, text in enumerate((data("e1", source="startup"), data("s2", source="resume"), data("s1", "SessionEnd"), data("b", source="fork"))): self.write(text, self.home + "/in%d" % i)
        run = '"%s" "%s" hook ' % (sys.executable, HELPER); told = 'sed -i \'s/"introduced": "other"/"introduced": false/\' "$HOME/.pocket-decisions/sessions/e1.json"\n'
        self.write("#!/bin/sh\nsleep 1.1\n" + run + 'start < "$HOME/in0"\n' + run + 'end < "$HOME/in0"\n' + told + "sleep 1.1\n" + run + 'start < "$HOME/in1"\n' + run + 'end < "$HOME/in2"\n' + run + 'start < "$HOME/in3"\n', path)
        os.chmod(path, 0o700); subprocess.run([path], env=self.env, stdout=subprocess.DEVNULL); self.assertTrue(self.owns("s1"))

    def test_another_in_the_background_does_not_take_them(self):
        self.alive("s1"); self.note(); self.other("s1"); path = self.home + "/claude-bg"
        self.write('#!/bin/sh\n"%s" "%s" hook prompt\ntrue\n' % (sys.executable, HELPER), path); os.chmod(path, 0o700)
        # Started with work of its own, it is first heard of at its prompt.
        def busy(): return subprocess.run([path, "--bg-pty-host"], input=json.dumps({"session_id": "bg", "cwd": self.project, "prompt": "go on", "hook_event_name": "UserPromptSubmit"}).encode(), env=self.env, stdout=subprocess.PIPE).stdout.decode()
        self.assertIn("leave that file to it", busy()); self.change("s1", state="moved"); busy(); self.assertTrue(self.owns("s1"))
        # The one that goes on with the conversation does.
        self.background("fork", source="fork"); self.assertTrue(self.owns("fork"))

    def test_who_goes_on_is_as_claude_code_notes_it(self):
        """Two went to the agent view: each background session goes on with one."""
        self.alive("s1"); self.other("s1"); pid = lambda name: json.loads(self.read(self.home + "/.pocket-decisions/sessions/%s.json" % name))["pid"]
        def note(name, **said): self.write(json.dumps(said), self.home + "/.claude/sessions/%d.json" % pid(name))
        self.background("b2", source="fork"); self.other("b2"); note("b2", jobId="b2"); self.assertTrue(self.owns("s1"))
        # The first one leaves; what is heard of before its own is of the second.
        note("s1", parkedJobId="b1"); self.hook("prompt", session="b2"); self.hook("stop", session="b2"); self.assertTrue(self.owns("s1"))
        self.background("b1", source="startup"); self.assertTrue(self.owns("s1"))  # one without a conversation is silent at its start
        path = self.home + "/.pocket-decisions/sessions/b1.json"; self.write(json.dumps(dict(json.loads(self.read(path[:-7] + "b2.json")), id="b1", forked=False, introduced="other")), path)
        self.other("b1"); note("b1", jobId="b1"); self.hook("prompt", session="b1"); self.assertTrue(self.owns("b1"))

    def test_one_without_a_conversation_goes_to_the_agent_view(self):
        self.alive("s1"); self.other("s1"); self.change("s1", state="moved"); self.assertTrue(self.owns("s1")); path = self.home + "/claude-bg"
        # Its background session is first heard of at its prompt.
        self.write('#!/bin/sh\n"%s" "%s" hook prompt\ntrue\n' % (sys.executable, HELPER), path); os.chmod(path, 0o700)
        subprocess.run([path, "--bg-pty-host"], input=json.dumps({"session_id": "bg", "cwd": self.project, "prompt": "go on", "hook_event_name": "UserPromptSubmit"}).encode(), env=self.env, stdout=subprocess.DEVNULL)
        self.assertTrue(self.owns("bg"))

    def test_a_branch_in_a_terminal_is_not_the_one_that_goes_on(self):
        self.alive("s1"); self.other("s1"); self.hook("start", session="s2", source="fork"); self.other("s2"); self.change("s2", introduced="other", forked=True)
        self.change("s1", state="moved"); self.hook("prompt", session="s2"); self.hook("stop", session="s2"); self.assertTrue(self.owns("s1"))

    def test_the_second_one_goes_to_the_agent_view_after_the_first_was_closed(self):
        """What goes on in the background has the work of the second one."""
        self.hook("end")
        for i, (new, old) in enumerate((({}, {}), ({"jobId": "j"}, {"parkedJobId": "j"}), ({"jobId": "j"}, None), (None, None))):
            with self.subTest(i):
                first, second, went = "a%d" % i, "b%d" % i, "c%d" % i
                self.hook("start", session=first, source="startup"); self.alive(first); self.assertTrue(self.owns(first))
                self.hook("start", session=second, source="startup"); self.other(second); pid = self.session(second)["pid"]; path = self.home + "/.claude/sessions/%d.json" % pid
                os.remove(path) if old is None else self.write(json.dumps(old), path)
                self.hook("end", session=first); self.background(went, new, source="fork"); self.assertEqual(self.session(went)["introduced"], "other")
                self.assertTrue(self.owns(first)); self.other(went); self.hook("prompt", session=went); self.hook("stop", session=went); self.assertTrue(self.owns(first))
                # The first one is resumed: they are still its own.
                self.hook("start", session=first, source="resume"); self.assertTrue(self.owns(first)); self.change(first, pid=1, state="ended")
                for name in (second, went): self.change(name, state="ended")

    def test_a_note_that_comes_a_moment_late(self):
        self.alive("s1"); self.hook("start", session="s2", source="startup"); self.other("s2"); note = self.home + "/.claude/sessions/%d.json" % self.session("s2")["pid"]
        self.write("{}", note); self.hook("end", session="s1"); self.hook("end")
        late = threading.Timer(.7, self.write, (json.dumps({"parkedJobId": "j"}), note)); late.start()
        self.background("b", {"jobId": "j"}, source="fork"); late.join(); self.assertEqual(self.session("b")["introduced"], "other"); self.assertTrue(self.owns("s1"))

    def test_one_sent_to_the_background_by_its_command(self):
        """/background: Claude Code first ends the one in the terminal."""
        self.alive("s1"); self.hook("start", session="s2", source="startup"); self.other("s2"); self.write("{}", self.home + "/.claude/sessions/%d.json" % self.session("s2")["pid"])
        self.hook("start", session="a0", source="startup"); self.other("a0"); self.change("a0", introduced=False); self.write("{}", self.home + "/.claude/sessions/%d.json" % self.session("a0")["pid"])
        topic = self.project + "/QUESTION_TO_AUTHOR.paper.md"; self.write(EXAMPLE, topic); self.hook("edit", session="s2", tool_input={"file_path": topic}); self.other("s2")
        self.hook("end", session="s1"); self.background("b", {"jobId": "j"}, source="fork"); self.assertTrue(self.owns("b")); self.assertEqual(self.session("b")["introduced"], self.file)
        # Not one that was closed a while ago; nor does it get what the other one has.
        self.change("b", state="ended", since="2026-01-01T00:00:00Z"); self.change("s1", since="2026-01-01T00:00:00Z")
        self.background("c", {"jobId": "k"}, source="fork"); self.assertEqual(self.session("c")["introduced"], "other"); self.assertNotIn("file", self.session("c"))
        self.change("a0", state="ended", since="2026-01-01T00:00:00Z"); self.background("d", {"jobId": "l"}, source="fork"); self.assertNotIn("file", self.session("d"))

    def test_a_fork_just_after_another_was_closed(self):
        """/fork: the one it is a copy of goes on in the terminal, so its note says nothing. Claude Code's job does."""
        self.alive("s1"); self.hook("start", session="s2", source="startup"); self.other("s2"); self.write("{}", self.home + "/.claude/sessions/%d.json" % self.session("s2")["pid"])
        os.makedirs(self.home + "/.claude/jobs/j"); self.write(json.dumps({"forkParentSessionId": "s2"}), self.home + "/.claude/jobs/j/state.json"); self.hook("end", session="s1")
        self.background("b", {"jobId": "j"}, source="fork"); self.assertEqual(self.session("b")["introduced"], "other"); self.assertTrue(self.owns("s1"))
        # One that can't be read is no reason to say nothing.
        os.makedirs(self.home + "/.claude/jobs/k/state.json"); self.change("b", state="ended"); self.change("s1", since="2026-01-01T00:00:00Z")
        self.background("c", {"jobId": "k"}, source="fork"); self.assertEqual(self.session("c")["introduced"], "other")

    def test_of_two_in_the_agent_view_the_right_one_is_the_origin(self):
        self.alive("s1"); self.hook("start", session="s2", source="startup"); self.other("s2"); self.other("s1")
        for name in ("s1", "s2"): self.write(json.dumps({"parkedJobId": "of-" + name}), self.home + "/.claude/sessions/%d.json" % self.session(name)["pid"])
        self.background("b2", {"jobId": "of-s2"}, source="fork"); self.assertTrue(self.owns("s1")); self.assertEqual(self.session("b2")["introduced"], "other")
        self.background("b1", {"jobId": "of-s1"}, source="fork"); self.assertTrue(self.owns("b1")); self.assertEqual(self.session("b1")["introduced"], self.file)
        self.write(json.dumps({"parkedJobId": "x"}), self.home + "/.claude/sessions/%d.json" % self.session("s2")["pid"])
        self.change("b1", state="ended", since="2026-01-01T00:00:00Z"); self.change("b2", state="ended"); self.background("b3", {"jobId": "of-s1"}, source="fork"); self.assertTrue(self.owns("b3"))

    def test_an_older_one_without_notes(self):
        # Any of them may have gone: one that has nothing to do with the questions is the safer guess.
        self.alive("s1")
        for name in ("s0", "s2", "s3"):
            self.hook("start", session=name, source="startup"); self.other(name); os.remove(self.home + "/.claude/sessions/%d.json" % self.session(name)["pid"])
        for name in ("s0", "s3"): self.change(name, introduced=False)
        self.hook("end"); self.background("b", source="fork"); self.assertEqual(self.session("b")["introduced"], "other"); self.assertTrue(self.owns("s1"))

    def test_one_with_a_file_of_its_own_keeps_it_in_the_background(self):
        self.alive("s1"); topic = self.project + "/QUESTION_TO_AUTHOR.paper.md"; self.write(EXAMPLE, topic)
        for name in ("s2", "s3"): self.hook("start", session=name, source="startup"); self.other(name)
        self.hook("edit", session="s2", tool_input={"file_path": topic}); self.other("s2"); self.hook("end")
        owner = lambda: next(json.loads(self.read(i))["owner"] for i in (self.home + "/.pocket-decisions/projects/%s/info.json" % p["key"] for p in self.app(op="list")["projects"] if p["file"] == topic))
        self.assertEqual(owner(), "s2")
        self.change("s3", introduced=False)
        # Not known which of them it was: then it doesn't get that file.
        self.background("b0", {}, source="fork"); self.assertNotIn("file", self.session("b0")); self.assertEqual(owner(), "s2"); self.change("b0", state="ended")
        self.write(json.dumps({"parkedJobId": "j3"}), self.home + "/.claude/sessions/%d.json" % self.session("s2")["pid"])
        self.background("b3", {"jobId": "j3"}, source="fork"); self.assertEqual(owner(), "b3"); self.assertEqual(self.session("b3")["introduced"], topic)

    def test_one_with_a_file_of_its_own_and_no_notes(self):
        self.hook("start", session="s2", source="startup"); topic = self.project + "/QUESTION_TO_AUTHOR.paper.md"; self.write(EXAMPLE, topic)
        self.hook("edit", session="s2", tool_input={"file_path": topic}); self.other("s2"); self.hook("end"); os.remove(self.home + "/.claude/sessions/%d.json" % self.session("s2")["pid"])
        self.background("b", source="fork"); self.assertEqual(self.session("b")["introduced"], topic)

    def test_a_session_that_did_not_leave_keeps_its_questions(self):
        # It was used again, but its note says nothing of the agent view.
        self.alive("s1"); self.other("s1"); self.change("s1", state="moved"); self.background("b", {"jobId": "other"}, source="fork"); self.assertTrue(self.owns("s1"))

    def test_a_project_that_was_removed_and_chosen_again(self):
        self.alive("s1"); self.hook("start", session="s2", source="startup"); self.other("s2"); self.assertEqual(self.session("s2")["introduced"], "other")
        self.app(op="remove", path=self.project); self.hook("start", session="s2", source="resume"); self.hook("end")
        self.app(op="add", path=self.project); self.assertIn("QUESTION_TO_AUTHOR.md", json.dumps(self.hook("prompt", session="s2"))); self.assertTrue(self.owns("s2"))

    def test_what_a_session_was_told_stands_until_it_is_told_again(self):
        self.alive("s1"); self.other("s1"); self.hook("start", session="s2", source="startup"); self.hook("end"); seen = []
        # As the watcher would find it, just before the start hook goes on.
        code = "import sys; sys.argv = ['x']; sys.path.insert(0, %r); import pocket_decisions as p, json; f = p.own_project\n" % HERE
        code += "p.own_project = lambda *a, **k: (sys.stderr.write(str(p.load(p.session_path('s2'))['introduced'])), f(*a, **k))[1]\np.on_start(%r)" % {"session_id": "s2", "cwd": self.project, "source": "compact", "hook_event_name": "SessionStart"}
        seen = subprocess.run([sys.executable, "-c", code], env=self.env, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE).stderr.decode()
        self.assertEqual(seen, "other"); self.assertTrue(self.owns("s1"))

    def test_one_that_took_up_another_file(self):
        self.hook("start"); self.other("s1"); topic = self.project + "/QUESTION_TO_AUTHOR.paper.md"; self.write(EXAMPLE, topic); self.hook("edit", tool_input={"file_path": topic})
        self.app(**self.answer()); main = lambda: next(p for p in self.app(op="list")["projects"] if p["file"] == self.file)
        self.assertIn("no session is running", main()["trouble"])
        # One with work of its own doesn't have them.
        self.hook("start", session="s0"); self.other("s0"); self.change("s0", introduced="other"); self.project_info(main()["key"], owner="s1")
        self.assertIn("the session that asked looks after another file now", main()["trouble"]); self.hook("end", session="s0")
        self.assertIn("go in " + self.file, json.dumps(self.hook("start", session="s2", source="startup"))); self.other("s2")
        self.assertEqual(json.loads(self.read(self.home + "/.pocket-decisions/projects/%s/info.json" % main()["key"]))["owner"], "s2"); self.assertNotIn("no session", main()["trouble"] or "")

    def test_the_background_one_started_before_the_other_was_known_to_have_left(self):
        self.alive("s1"); self.note(); self.background("fork", source="fork"); self.other("fork"); self.assertTrue(self.owns("s1"))
        self.note(parkedJobId="a1"); self.assertIn("go in " + self.file, json.dumps(self.hook("prompt", session="fork"))); self.assertTrue(self.owns("fork"))

    def test_who_has_the_file_is_settled_by_one_at_a_time(self):
        self.hook("end"); lock = self.home + "/.pocket-decisions/projects/%s/owner.lock" % self.listed()["key"]; self.write("", lock)
        p = subprocess.Popen([sys.executable, HELPER, "hook", "start"], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, env=self.env)
        p.stdin.write(json.dumps({"session_id": "s2", "cwd": self.project, "hook_event_name": "SessionStart"}).encode()); p.stdin.close()
        time.sleep(1); self.assertFalse(self.owns("s2")); os.unlink(lock); p.wait(); self.assertTrue(self.owns("s2"))

    def test_started_at_the_same_moment(self):
        for round in range(3):
            topic = "/QUESTION_TO_AUTHOR.<topic>.md"; path = self.home + "/claude"; names = ["r%d%d" % (round, i) for i in range(6)]
            self.write('#!/bin/sh\n"%s" "%s" hook start\nsleep 3\n' % (sys.executable, HELPER), path); os.chmod(path, 0o700)
            for name in ["s1"] + names + ["r%d%d" % (round - 1, i) for i in range(6)]: self.hook("end", session=name)
            ps = [subprocess.Popen([path], env=self.env, stdin=subprocess.PIPE, stdout=subprocess.PIPE) for _ in names]
            for p, name in zip(ps, names): p.stdin.write(json.dumps({"session_id": name, "cwd": self.project, "hook_event_name": "SessionStart"}).encode()); p.stdin.close()
            said = [p.stdout.read().decode() for p in ps]; [(p.wait(), p.stdout.close()) for p in ps]
            self.assertEqual(sorted(topic in t for t in said), [False] + [True] * 5)

    def project_info(self, key, **more):
        path = self.home + "/.pocket-decisions/projects/%s/info.json" % key; self.write(json.dumps(dict(json.loads(self.read(path)), **more)), path)

    def test_a_file_of_its_own_after_clear(self):
        topic = self.project + "/QUESTION_TO_AUTHOR.paper.md"; self.write(EXAMPLE, topic); self.alive("s1")
        self.hook("edit", tool_input={"file_path": topic}); path = self.home + "/claude"
        # The same process goes on as another session.
        self.write('#!/bin/sh\nfor i in 1 2; do "%s" "%s" hook $1 < "$HOME/in$i"; shift; done\n' % (sys.executable, HELPER), path); os.chmod(path, 0o700)
        for i, (name, more) in enumerate((("a", {"tool_input": {"file_path": topic}}), ("b", {"source": "clear"})), 1):
            self.write(json.dumps(dict(more, session_id=name, cwd=self.project, hook_event_name="SessionStart" if i == 2 else "")), self.home + "/in%d" % i)
        self.hook("end"); out = subprocess.run([path, "edit", "start"], env=self.env, stdout=subprocess.PIPE).stdout.decode()
        self.assertIn("go in " + topic, out); self.assertIn("No session looks after QUESTION_TO_AUTHOR.md", out)
        # One that is started later is told of it.
        self.assertIn("QUESTION_TO_AUTHOR.paper.md", self.hook("start", session="c")["hookSpecificOutput"]["additionalContext"])

    def test_editing_the_file_of_another(self):
        self.alive("s1"); other = self.home + "/other"; os.mkdir(other); self.run_("add", other)
        env = {"CLAUDE_PROJECT_DIR": other}; self.hook("start", session="s2", env=env)
        self.hook("edit", session="s2", env=env, tool_input={"file_path": self.file}); self.assertTrue(self.owns("s1"))
        self.hook("start", session="s3"); self.assertIn("Another session looks after", json.dumps(self.hook("edit", session="s3", tool_input={"file_path": self.file}))); self.assertTrue(self.owns("s1"))
        self.assertEqual([p["session"]["dir"] for p in self.app(op="list")["projects"]], [self.project, other])
        for name in ("s1", "s3"): self.hook("end", session=name)
        self.hook("edit", session="s2", env=env, tool_input={"file_path": self.file}); self.assertFalse(self.owns("s2"))

    def test_no_session_for_an_answer(self):
        self.app(**self.answer()); self.hook("end"); self.assertIn("no session is running", self.listed()["trouble"])

    def test_old_sessions_are_forgotten(self):
        folder = self.home + "/.pocket-decisions/sessions/"
        for name in ("old.json", "old.where", "new.json"): self.write("{}", folder + name)
        for name in ("old.json", "old.where", "s1.json"): os.utime(folder + name, (time.time() - 40 * 86400,) * 2)
        self.alive("s1"); os.utime(folder + "s1.json", (1, 1)); self.hook("start", session="s2")
        self.assertEqual(sorted(os.listdir(folder)), ["new.json", "s1.json", "s2.json"])

    def test_not_blocked_twice_in_a_row(self):
        self.write(EXAMPLE.replace("now:", "then:")); self.assertEqual(self.hook("stop", stop_hook_active=True), {}); self.assertIn("decision", self.hook("stop"))


ZELLIJ = r"""#!%s
import os, pty, signal, socket, sys, threading
home = os.environ["HOME"]
def file(name, text=None, mode="w"):
    if text is not None:
        with open(home + "/" + name, mode, encoding="utf-8") as f: f.write(text)
    elif os.path.exists(home + "/" + name):
        with open(home + "/" + name, encoding="utf-8") as f: return f.read()
    return ""
if sys.argv[1] == "--server":  # has a terminal, and in it what the test wants
    s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[2]); s.listen(5)
    pid, fd = pty.fork()
    if pid == 0: os.execve(home + "/pane", ["sh"], dict(os.environ, ZELLIJ_PANE_ID="7", ZELLIJ_SESSION_NAME="old-name", ZELLIJ_SESSION_ID="abc123"))
    def drain():
        try:
            while os.read(fd, 1000): pass
        except OSError: pass
    threading.Thread(target=drain, daemon=True).start()
    while True: s.accept()[0].close()
args = sys.argv[1:]
if args[0] == "list-sessions": print("abc123 [Created 2s ago] (current)\nold [Created 2days ago] (EXITED - attach to resurrect)\n" + ("" if file("nameless") else "my work [Created 1h 2s ago] \n")); sys.exit()
if args[0] == "attach":  # a terminal: the pane gets its size, until another comes
    import fcntl, struct, termios, time
    rows, columns = struct.unpack("4H", fcntl.ioctl(0, termios.TIOCGWINSZ, b"0" * 8))[:2]
    file("attached", "%%s %%d %%d %%s\n" %% (" ".join(args[1:]), rows, columns, "ZELLIJ" in os.environ or "ZELLIJ_PANE_ID" in os.environ), "a"); file("stuck") or file("cut", ""); file("rows", str(rows)); file("astray") or file("here", "1")
    def leave(*a): file("here", ""); file("left", "x", "a"); sys.exit()
    signal.signal(signal.SIGTERM, leave)
    for i in range(10 ** 6):
        print("x" * 5000, flush=True); time.sleep(0.001)
        if i == 30: file("drew", "1")  # more than a terminal takes unread
if args[:2] == ["--session", "abc123"] and "--all" in args: print("[]"); sys.exit()  # another has that name now
if args[0] == "action": file("to", ";" + os.environ["ZELLIJ_SESSION_ID"])
elif args[1] != "my work": file("to", " ".join(args[:args.index("action")]) + ";" + os.environ["ZELLIJ_SESSION_ID"])
args = args[args.index("action") + 1:]
if args[0] == "list-panes": print('[{"id": 7, "is_plugin": true, "tab_name": "no", "pane_x": 0, "pane_columns": 30}, {"id": 7, "is_plugin": false, "tab_name": "Bridge", "pane_x": 30, "pane_columns": 33}]'); sys.exit()
if args[0] in file("fails").split(): sys.exit("no " + args[0])
if args[0] == "list-clients": print("CLIENT_ID  ZELLIJ_PANE_ID RUNNING_COMMAND" + ("\n1  terminal_7  claude" if file("open") or file("here") else "")); sys.exit()
assert args[args.index("--pane-id") + 1] == "7"
rule = "\x1b[38;5;244m\x1b[22m" + "\u2500" * 44
if args[0] == "dump-screen":
    # Wrapped at 40 columns, with a suggestion in faint.
    text = file("prompt")
    more = text and file("low")  # a low pane shows only the end of it
    lines = [text[i:i + 40] for i in range(0, len(text), 40)] or ["\x1b[2msuggestion\x1b[22m"]
    n = int(file("frame") or 0); file("frame", str(n + 1))
    footer = "  mode \u00b7 esc to interrupt" if file("busy") else file("footer") or "  mode"
    shown = ("\n".join([rule, " Do it?", " \u276f 1. Yes", "   2. No"] if file("dialog") else ["\u25cf Done %%d" %% (n if file("moving") else 0), "\u2500\u2500\u2500 \u2191 1 more " + "\u2500" * 9 if more else rule, "\x1b[m" + ("  " if more else "\u276f\xa0") + lines[0]] + ["  " + l for l in lines[1:]] + [rule, footer]))
    if file("scrolled"): shown = "\n".join("- Line %%d" %% i for i in range(30))
    if file("cut"): shown = "\n".join(shown.split("\n")[:int(file("cut"))])
    print(shown + "\n" * max(int(file("rows") or 20) - 1 - shown.count("\n"), 0) if not file("cut") else shown)
    if text and file("opens"): file(file("opens"), '{"parkedJobId": "a1"}')  # just after this look
elif args[0] == "scroll-to-bottom": file("scrolled", "")
elif args[0] == "paste": file("lost", args[-1] + "\n", "a") if file("hangs") else file("prompt", file("intrude") + args[-1], "a")
elif args[0] == "send-keys": file("sent", file("prompt") + "\n", "a"); file("back") or file("prompt", "")
""" % sys.executable


class Typing(Helper):
    """The part that types into a session, with a stand-in for zellij."""

    def setUp(self):
        super().setUp()
        os.mkdir(self.home + "/bin"); os.mkdir(self.home + "/sockets")
        self.script("bin/zellij", ZELLIJ)
        self.script("claude", '#!/bin/sh\nfor h in start wait; do "%s" "%s" hook $h < "$HOME/input"; done\necho over > "$HOME/over"; sleep 60\n' % (sys.executable, HELPER))
        self.script("pane", '#!/bin/sh\n"$HOME/claude"\n')
        self.put("input", json.dumps({"session_id": "s1", "cwd": self.project, "hook_event_name": "SessionStart"}))
        self.env.update(PATH=self.home + "/bin:" + self.env["PATH"], POCKET_DECISIONS_PAUSE="0.05", PYTHONIOENCODING="utf-8")

    def script(self, name, text): self.put(name, text); os.chmod(self.home + "/" + name, 0o700)
    def put(self, name, text):  # at once: the stand-in reads it meanwhile
        self.write(text, self.home + "/" + name + ".new"); os.rename(self.home + "/" + name + ".new", self.home + "/" + name)
    def got(self, name): return self.read(self.home + "/" + name) if os.path.exists(self.home + "/" + name) else ""
    def begin(self, socket="abc123", program=None):
        p = subprocess.Popen(program or [self.home + "/bin/zellij", "--server", self.home + "/sockets/" + socket], env=self.env, cwd=self.project,
                             stdout=subprocess.DEVNULL, start_new_session=True)
        def end():
            os.killpg(p.pid, signal.SIGKILL); p.wait()
            for pid in filter(str.isdigit, os.listdir("/proc")):  # what ran in its terminal
                try:
                    with open("/proc/%s/environ" % pid, "rb") as f:
                        if b"HOME=" + self.home.encode() in f.read().split(b"\0"): os.kill(int(pid), signal.SIGKILL)
                except OSError: pass
        self.addCleanup(end)
        self.until(lambda: self.got(".pocket-decisions/sessions/s1.where"))
    def until(self, done, limit=10):
        end = time.time() + limit
        while not done():
            self.assertLess(time.time(), end, "waited too long: %s" % self.listed()["trouble"])
            time.sleep(0.05)
    def stands(self): a = self.listed()["questions"][0]["answer"]; return a["typed"], a["delivered"]
    def nothing(self, why):
        self.app(**self.answer()); self.until(lambda: self.listed()["trouble"]); time.sleep(0.3)
        self.assertIn(why, self.listed()["trouble"]); self.assertEqual((self.got("prompt"), self.got("sent")), ("", ""))

    def test_typed_once_and_read(self):
        self.begin(); self.app(**self.answer(note="only for 2025"))
        self.until(lambda: self.stands()[0]); time.sleep(0.5)
        self.assertTrue(self.got("sent").startswith("I answered Q12 in Pocket Decisions: read"), self.got("sent"))
        self.assertEqual(self.got("sent").count("\n"), 1)
        self.assertEqual((self.stands(), self.got("to"), self.listed()["session"]["tab"]), ((True, False), ";abc123", "Bridge"))
        self.assertIn("> only for 2025", self.run_("answers")[1])
        self.assertEqual(self.stands(), (True, True))

    def test_the_session_was_renamed_in_an_older_zellij(self):
        self.begin("first-name"); s = self.home + "/sockets/"
        os.rename(s + "first-name", s + "new-name")
        # Another one took the name.
        other = subprocess.Popen([sys.executable, "-c", "import socket,sys,time; s=socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(5); time.sleep(60)", s + "first-name"])
        self.addCleanup(lambda: (other.kill(), other.wait())); self.until(lambda: os.path.exists(s + "first-name"))
        self.app(**self.answer()); self.until(lambda: self.got("sent"))
        self.assertEqual(self.got("to"), "--session new-name;abc123")

    def test_not_in_a_pane_of_its_own(self):
        self.env.update(ZELLIJ_PANE_ID="7", ZELLIJ_SESSION_NAME="old-name")
        self.begin(program=[self.home + "/claude"]); self.nothing("not in a zellij pane")

    def test_in_a_terminal_within_the_pane(self):
        self.script("pane", '#!/bin/sh\nscript -qc "$HOME/claude" /dev/null\n')
        self.begin(); self.nothing("a terminal of its own")

    def test_in_the_background_of_its_pane(self):
        self.script("pane", '#!/bin/sh\nset -m\n"$HOME/claude" &\nwhile sleep 0.1; do test -e "$HOME/front" && fg; done\n')
        self.begin(); self.app(**self.answer()); time.sleep(1)
        self.assertEqual((self.got("prompt"), self.got("sent")), ("", ""))
        self.put("front", ""); self.until(lambda: self.got("sent"))

    def test_waits_for_a_draft_a_dialog_or_a_turn(self):
        self.begin()
        self.put("prompt", "half a thought"); self.app(**self.answer()); time.sleep(0.7)
        self.assertEqual((self.got("prompt"), self.got("sent"), self.stands()), ("half a thought", "", (False, False)))
        for what in ("dialog", "busy"):
            self.put(what, "1"); self.put("prompt", ""); time.sleep(0.7)
            self.assertEqual((self.got("prompt"), self.got("sent")), ("", ""), what)
            if what == "dialog": self.put("busy", "1")
            self.put(what, "")
        self.put("footer", "  enter to open \u00b7 space to reply"); time.sleep(0.5); self.assertEqual(self.got("sent"), ""); self.put("footer", "")
        self.until(lambda: self.got("sent"))

    def test_a_turn_that_never_says_it_ended(self):
        self.begin(); self.hook("prompt"); self.put("moving", "1")
        self.assertEqual(self.listed()["session"]["state"], "working")
        self.app(**self.answer()); time.sleep(1); self.assertEqual(self.got("sent"), "")
        self.put("moving", ""); self.until(lambda: self.got("sent"))

    def test_enter_is_not_pressed_on_something_else(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "1"; self.begin(); self.put("intrude", "rm everything "); self.app(**self.answer())
        self.until(lambda: self.listed()["trouble"]); time.sleep(0.5)
        self.assertEqual((self.got("sent"), self.got("prompt").count("I answered")), ("", 1))
        # Typed again once that is gone.
        self.put("intrude", ""); self.put("prompt", ""); self.until(lambda: self.stands()[0])
        self.assertTrue(self.got("sent").startswith("I answered")); self.until(lambda: not self.listed()["trouble"])

    def test_zellij_fails_halfway(self):
        self.begin(); self.put("fails", "send-keys"); self.app(**self.answer())
        self.until(lambda: self.listed()["trouble"]); time.sleep(0.3)
        self.assertEqual((self.stands(), self.got("prompt").count("I answered")), ((False, False), 1)); self.assertTrue(self.listed()["trouble"])
        self.put("fails", ""); self.until(lambda: self.stands()[0]); self.assertEqual(self.got("sent").count("I answered"), 1)

    def older(self):
        """What types into the session is of another helper, which took over from this one's."""
        self.until(lambda: self.got(".pocket-decisions/sessions/s1.watcher")); self.put(".pocket-decisions/sessions/s1.watcher", "1 2026-12-22T09:00:00Z"); time.sleep(0.4)
    def watcher(self): return self.got(".pocket-decisions/sessions/s1.watcher").split()

    def test_a_newer_helper_takes_over_in_the_sessions_that_are_open(self):
        MESSAGE = "I wrote to you in Pocket Decisions: read my message and act on it."
        self.begin(); self.older(); key = self.listed()["key"]; self.until(lambda: len(self.watcher()) == 3); one = self.watcher()
        self.app(op="ask", project=key, id="msg001", kind="message", note="Go on.", at=""); self.until(lambda: self.got("sent"))
        self.assertEqual(self.got("sent").strip(), MESSAGE); self.listed(); time.sleep(0.3); self.assertEqual(self.watcher()[0], one[0])  # and no other one after it

    def test_one_that_the_phone_asked_for_takes_over(self):
        self.begin(); one = self.watcher(); new = self.read(HELPER).replace('RELEASE = "', 'RELEASE = "9'); self.put("published", new); self.script("bin/curl", '#!/bin/sh\ncat "$HOME/published"\n')
        ask = dict(op="renew", release="99.0.0", sha256=hashlib.sha256(new.encode()).hexdigest()); self.assertEqual(self.app(**dict(ask, seen=self.app(**ask)["change"]))["result"], "renewed")
        two = self.watcher(); self.assertEqual(len(two), 3); self.assertNotEqual(two[0], one[0]); self.assertNotEqual(two[2], one[2])
        mine = self.home + "/.pocket-decisions/bin/pocket-decisions"; a = self.answer(); subprocess.run([mine, "app"], input=json.dumps(a).encode(), env=self.env, stdout=subprocess.PIPE)
        self.until(lambda: self.got("sent")); time.sleep(0.4); self.assertEqual(self.got("sent").count("\n"), 1)

    def test_installing_it_is_enough(self):
        self.begin(); self.older(); self.assertEqual(self.run_("install", "--yes")[0], 0); end = time.time() + 10
        while len(self.watcher()) != 3 and time.time() < end: time.sleep(0.05)  # not until(): it asks for the overview
        one = self.watcher(); self.assertEqual(len(one), 3)
        self.app(**self.answer()); self.until(lambda: self.got("sent")); self.assertEqual(self.watcher()[0], one[0])

    def test_one_that_was_killed_is_replaced(self):
        self.begin(); self.until(lambda: self.watcher()); one = self.watcher(); os.kill(int(one[0]), signal.SIGKILL); time.sleep(0.3)
        self.app(**self.answer()); self.listed(); self.until(lambda: self.got("sent")); self.assertNotEqual(self.watcher()[0], one[0])

    def test_the_line_of_a_message_since_taken_back(self):
        self.begin(); self.put("prompt", "I wrote to you in Pocket Decisions: read my message and act on it."); time.sleep(0.4); self.assertEqual(self.got("sent"), "")
        self.app(op="ask", project=self.listed()["key"], id="msg002", kind="message", note="Go on.", at=""); self.until(lambda: self.got("sent")); self.assertEqual(self.got("sent").count("I wrote"), 1)

    def test_a_message_is_typed_whatever_the_file_is(self):
        self.begin(); key = self.listed()["key"]; os.rename(self.file, self.home + "/out.md"); os.symlink(self.home + "/out.md", self.file)
        self.app(op="ask", project=key, id="msg001", kind="message", note="Go on.", at=""); self.until(lambda: self.got("sent")); self.assertIn("I wrote", self.got("sent"))

    def test_a_low_pane(self):
        self.begin(); self.put("low", "1"); self.app(**self.answer()); self.until(lambda: self.listed()["trouble"]); self.assertEqual(self.got("sent"), "")
        self.put("low", ""); self.until(lambda: self.got("sent")); self.assertEqual(self.got("sent").count("I answered"), 1)

    def test_left_so_low_that_the_prompt_is_cut_off(self):
        for cut in ("3", "2"):  # after the first line of the prompt, or before it
            with self.subTest(cut):
                self.setUp(); self.begin(); self.claude_says(status="idle"); self.put("cut", cut); self.app(**self.answer()); self.until(lambda: self.got("sent"))
                self.assertEqual(self.got("sent").count("I answered"), 1); self.until(lambda: self.got("left")); self.assertTrue(self.got("drew"))
                self.assertEqual(self.got("attached"), "my work options --on-force-close detach 50 63 False\n")  # by its name now, as wide as it was, and not ending it afterwards
    def test_low_with_the_whole_prompt(self):  # but not room for the line
        self.begin(); self.claude_says(status="idle"); self.put("rows", "8"); self.app(**self.answer()); self.until(lambda: self.got("sent")); self.assertIn(" 50 ", self.got("attached"))
    def test_left_scrolled_up(self):
        self.begin(); self.claude_says(status="idle"); self.put("scrolled", "1"); self.app(**self.answer()); self.until(lambda: self.got("sent")); self.until(lambda: self.got("left"))
    def test_open_and_low(self):
        self.begin(); self.claude_says(status="idle"); self.put("open", "1"); self.put("cut", "3"); self.app(**self.answer()); self.until(lambda: self.got("sent"))
        self.assertEqual((self.got("sent").count("I answered"), self.got("attached")), (1, ""))
    def test_open_and_low_with_a_draft(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); self.claude_says(status="idle"); self.put("open", "1"); self.put("cut", "3"); self.put("prompt", "half"); self.app(**self.answer())
        self.until(lambda: "something is written" in (self.listed()["trouble"] or "")); self.assertEqual((self.got("sent"), self.got("prompt")), ("", "half"))
    def test_open_and_low_and_something_else_comes(self):
        self.begin(); self.claude_says(status="idle"); self.put("open", "1"); self.put("cut", "3"); self.put("intrude", "x"); self.app(**self.answer())
        self.until(lambda: "Enter not pressed" in (self.listed()["trouble"] or "")); self.assertEqual(self.got("sent"), "")
    def test_open_and_scrolled_up_is_left_so(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); self.claude_says(status="idle"); self.put("open", "1"); self.put("scrolled", "1"); self.app(**self.answer())
        self.until(lambda: "prompt can't be seen" in (self.listed()["trouble"] or "")); self.assertEqual((self.got("sent"), self.got("attached"), self.got("scrolled")), ("", "", "1"))
    def test_cut_off_while_claude_asks_or_works(self):
        for status in ("waiting", "busy", None):
            with self.subTest(status):
                self.setUp(); self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); self.claude_says(**{"status": status} if status else {}); self.put("cut", "3"); self.app(**self.answer())
                self.until(lambda: "asking something" in (self.listed()["trouble"] or "")); self.assertEqual((self.got("sent"), self.got("prompt"), self.got("attached")), ("", "", ""))
    def test_left_low_with_a_draft(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); self.claude_says(status="idle"); self.put("cut", "2"); self.put("prompt", "half"); self.app(**self.answer())
        self.until(lambda: "something is written" in (self.listed()["trouble"] or "")); time.sleep(0.5); self.assertEqual((self.got("sent"), self.got("attached").count("\n")), ("", 1))
    def test_left_low_and_it_does_not_help(self):  # not again and again
        self.begin(); self.claude_says(status="idle"); self.put("cut", "2"); self.put("stuck", "1"); self.app(**self.answer()); self.until(lambda: self.got("left")); time.sleep(1)
        self.assertEqual((self.got("sent"), self.got("attached").count("\n")), ("", 1))
    def test_taken_back_while_it_looks(self):
        self.begin(); self.claude_says(status="idle"); self.put("cut", "2"); self.put("stuck", "1"); key = self.listed()["key"]; self.app(op="ask", project=key, id="msg001", kind="message", note="Go on.", at="")
        self.until(lambda: self.got("attached")); self.assertEqual(self.app(op="cancel", project=key, id="msg001")["result"], "cancelled"); self.put("cut", ""); self.until(lambda: self.got("left")); time.sleep(0.3)
        self.assertEqual((self.got("prompt"), self.got("sent")), ("", ""))
    def test_only_one_types_at_a_time(self):
        self.begin()
        with open(self.home + "/.pocket-decisions/sessions/s1.typing", "a") as f:
            fcntl.flock(f, fcntl.LOCK_EX); self.app(**self.answer()); time.sleep(0.8); self.assertEqual((self.got("prompt"), self.got("sent")), ("", ""))
        self.until(lambda: self.got("sent"))
    def test_left_low_and_it_cannot_be_shown(self):  # what can be done without is done
        for cut in ("3", "2"):
            with self.subTest(cut):
                self.setUp(); self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); self.claude_says(status="idle"); self.put("cut", cut); self.put("nameless", "1"); self.app(**self.answer())
                if cut == "3": self.until(lambda: self.got("sent"))
                else: self.until(lambda: "not in the tab in front" in (self.listed()["trouble"] or "")); self.assertEqual(self.got("sent"), "")
                self.assertEqual(self.got("attached"), ""); self.assertIn("hook view: Trouble: can't tell the name", self.got(".pocket-decisions/errors.log")); self.assertNotIn("hook wait", self.got(".pocket-decisions/errors.log"))
    def test_shown_in_another_session(self):  # which is left at once, and nothing done there
        self.begin(); self.claude_says(status="idle"); self.put("scrolled", "1"); self.put("astray", "1"); self.app(**self.answer()); self.until(lambda: self.got("left")); time.sleep(0.5)
        self.assertEqual((self.got("sent"), self.got("scrolled"), self.got("attached").count("\n")), ("", "1", 1))
    def test_who_has_it_open_cannot_be_told(self):
        self.begin(); self.claude_says(status="idle"); self.put("fails", "list-clients"); self.app(**self.answer()); self.until(lambda: self.got("sent")); self.assertEqual(self.got("attached"), "")
    def test_low_again_later(self):  # looked at again at once, once it was seen in between
        self.begin(); self.claude_says(status="idle"); self.put("cut", "2"); self.app(**self.answer()); self.until(lambda: self.got("sent")); self.hook("prompt"); self.hook("stop"); self.until(lambda: self.got("left"))
        self.put("cut", ""); self.put("rows", "20"); self.put("prompt", "half"); self.app(**dict(self.answer(), id="ans002")); time.sleep(0.6); self.put("prompt", ""); self.put("cut", "2"); self.put("rows", "8")
        self.until(lambda: self.got("sent").count("\n") == 2)
    def test_why_it_waits(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); self.put("prompt", "half"); self.app(**self.answer())
        self.until(lambda: "something is written" in (self.listed()["trouble"] or "")); self.put("dialog", "1")
        self.until(lambda: "asking something" in (self.listed()["trouble"] or "")); self.put("dialog", ""); self.put("prompt", "")
        self.until(lambda: self.got("sent")); self.until(lambda: not self.listed()["trouble"])

    def test_our_own_line_left_at_the_prompt(self):
        # Long enough that it isn't typed again just as it is put there.
        self.env["POCKET_DECISIONS_AGAIN"] = "3"; self.begin(); self.app(**self.answer()); self.until(lambda: self.got("sent"))
        self.put("prompt", self.got("sent").strip()); self.until(lambda: self.got("sent").count("\n") == 2); self.assertEqual(len(set(self.got("sent").splitlines())), 1)

    def test_moved_to_the_agent_view(self):
        self.begin(); path = self.home + "/.pocket-decisions/sessions/s1.json"
        self.write(json.dumps(dict(json.loads(self.read(path)), state="moved")), path); self.nothing("agent view")

    def claude_says(self, **said):
        """What Claude Code notes of itself."""
        pid = json.loads(self.read(self.home + "/.pocket-decisions/sessions/s1.json"))["pid"]
        os.makedirs(self.home + "/.claude/sessions", exist_ok=True); self.put(".claude/sessions/%d.json" % pid, json.dumps(dict(said, pid=pid)))

    def test_the_agent_view_was_opened(self):
        self.begin(); self.claude_says(parkedJobId="a1"); self.nothing("agent view")
        self.assertEqual(self.state(), "moved"); self.claude_says(); self.hook("prompt"); self.hook("stop"); self.until(lambda: self.got("sent"))
    def state(self): return json.loads(self.read(self.home + "/.pocket-decisions/sessions/s1.json"))["state"]

    def test_the_agent_view_with_nothing_to_tell(self):
        self.begin(); self.claude_says(parkedJobId="a1"); self.until(lambda: self.state() == "moved"); self.assertIsNone(self.listed()["trouble"])

    def test_claude_s_own_note_cannot_be_read(self):
        self.begin(); self.claude_says(); pid = json.loads(self.read(self.home + "/.pocket-decisions/sessions/s1.json"))["pid"]
        note = ".claude/sessions/%d.json" % pid
        self.put(note, '{"parked'); self.nothing("can't tell"); self.assertNotEqual(self.state(), "moved")
        # At once: without any note it would be typed.
        os.symlink(self.home + "/" + note, self.home + "/link"); os.rename(self.home + "/link", self.home + "/" + note); time.sleep(1); self.assertEqual((self.got("prompt"), self.got("sent")), ("", ""))
        self.claude_says(); self.until(lambda: self.got("sent"))

    def test_what_is_typed_does_not_show(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.2"; self.begin(); self.put("hangs", "1"); self.app(**self.answer())
        self.until(lambda: "typed three times" in (self.listed()["trouble"] or ""), 20); time.sleep(0.5); self.assertEqual(self.got("lost").count("\n"), 3)

    def test_it_is_not_typed_again_at_once(self):
        self.begin(); self.put("hangs", "1"); self.app(**self.answer()); self.until(lambda: self.listed()["trouble"]); time.sleep(0.5)
        self.assertEqual(self.got("lost").count("\n"), 1)

    def test_a_prompt_taken_back_but_still_there(self):
        self.begin(); line = next(p["line"] for p in self.app(op="prompts")["prompts"] if p["kind"] == "convert")
        self.put("prompt", line); self.app(**self.answer()); time.sleep(0.7); self.assertEqual((self.got("prompt"), self.got("sent")), (line, ""))
        self.put("prompt", ""); self.until(lambda: self.got("sent")); self.assertTrue(self.got("sent").startswith("I answered"))

    def test_the_watcher_s_own_file_is_gone(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); mine = self.home + "/.pocket-decisions/sessions/s1.watcher"
        os.unlink(mine); self.until(lambda: os.path.exists(mine)); self.app(**self.answer()); self.until(lambda: self.got("sent"))

    def test_the_agent_view_is_opened_before_enter(self):
        self.begin(); self.put("intrude", "x"); self.app(**self.answer()); self.until(lambda: self.got("prompt"))
        self.claude_says(parkedJobId="a1"); self.put("intrude", ""); self.put("prompt", self.got("prompt").replace("x", "")); time.sleep(0.6)
        self.assertEqual(self.got("sent"), ""); self.assertIn("agent view", self.listed()["trouble"])

    def test_the_agent_view_opens_during_the_last_look(self):
        self.begin(); self.claude_says(); pid = json.loads(self.read(self.home + "/.pocket-decisions/sessions/s1.json"))["pid"]
        self.put("opens", ".claude/sessions/%d.json" % pid); self.app(**self.answer())
        self.until(lambda: "agent view" in (self.listed()["trouble"] or "")); self.assertTrue(self.got("prompt")); self.assertEqual(self.got("sent"), "")

    def test_enter_is_not_pressed_for_ever(self):
        # Blocked, the line comes back to the prompt.
        self.env["POCKET_DECISIONS_AGAIN"] = "0.2"; self.begin(); self.put("back", "1"); self.app(**self.answer())
        self.until(lambda: "three times" in (self.listed()["trouble"] or "")); time.sleep(1); self.assertEqual(self.got("sent").count("\n"), 3)

    def test_the_line_of_an_answer_since_replaced(self):
        self.begin(); self.put("fails", "send-keys"); self.app(**self.answer()); self.until(lambda: self.got("prompt"))
        self.app(**self.answer(id="newer1", reply="custom", note="No")); time.sleep(0.6); self.put("fails", ""); self.until(lambda: self.stands()[0])
        self.assertEqual(self.got("sent").count("I answered"), 1)

    def test_the_home_folder_is_away_for_a_moment(self):
        self.begin(); state = self.home + "/.pocket-decisions"; self.app(**self.answer(reply="agree"))
        os.rename(state, state + "-away"); os.symlink(state, state); time.sleep(0.5); os.unlink(state); os.rename(state + "-away", state)
        self.until(lambda: self.got("sent"))

    def test_the_home_folder_is_not_there_for_a_moment(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.6"; self.begin(); state = self.home + "/.pocket-decisions"; time.sleep(1.5)
        os.rename(state, state + "-away"); time.sleep(0.4); os.rename(state + "-away", state); self.app(**self.answer()); self.until(lambda: self.got("sent"))

    def test_no_empty_folder_takes_the_place_of_ours(self):
        script = """import importlib.util, os, sys
spec = importlib.util.spec_from_file_location("h", sys.argv[1]); h = importlib.util.module_from_spec(spec); spec.loader.exec_module(h)
h.save(h.HOME + "/a/b/c.json", 1); os.rename(h.HOME, h.HOME + "-away")
for change in (lambda: h.save(h.HOME + "/a/b/c.json", 2), lambda: h.save(h.HOME + "/new.json", 2), lambda: h.Lock(h.HOME + "/a/x").__enter__()):
    try: change()
    except OSError: print("refused")
h.log("wait", Exception("e")); print(os.path.exists(h.HOME)); os.rename(h.HOME + "-away", h.HOME); h.save(h.HOME + "/a/d/e.json", 3); print(h.load(h.HOME + "/a/d/e.json"))"""
        self.assertEqual(subprocess.run([sys.executable, "-c", script, HELPER], env=self.env, stdout=subprocess.PIPE, check=True).stdout.decode().split(), ["refused"] * 3 + ["False", "3"])

    def test_the_watcher_hangs(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); pid = int(self.read(self.home + "/.pocket-decisions/sessions/s1.watcher").split()[0])
        os.kill(pid, signal.SIGSTOP); self.app(**self.answer()); self.until(lambda: "nothing types" in (self.listed()["trouble"] or ""))

    def test_a_slow_start(self):
        self.script("claude", '#!/bin/sh\n"%s" "%s" hook wait < "$HOME/input" &\nsleep 1; "%s" "%s" hook start < "$HOME/input"; sleep 60\n' % ((sys.executable, HELPER) * 2))
        self.begin(); self.app(**self.answer()); self.until(lambda: self.got("sent"))

    def test_a_prompt_and_then_answers(self):
        self.begin(); self.put("prompt", "busy"); self.app(**self.answer())
        self.app(op="ask", project=self.listed()["key"], id="ask001", kind="update", at=""); time.sleep(0.3); self.put("prompt", "")
        self.until(lambda: self.got("sent").count("\n") == 2)
        first, second = self.got("sent").splitlines()
        self.assertEqual(first, "Bring the questions file for Pocket Decisions up to date."); self.assertIn("I answered Q12", second)
        self.assertTrue(self.listed()["asks"][0]["typed"])

    def test_a_message_is_typed_as_an_answer_is(self):
        self.begin(); self.put("prompt", "busy"); ask = lambda id, note: self.app(op="ask", project=self.listed()["key"], id=id, kind="message", note=note, at="")
        ask("msg001", "Go on."); ask("msg002", "And the figures."); time.sleep(0.5); self.assertEqual(self.got("sent"), ""); self.put("prompt", "")
        self.until(lambda: all(a["typed"] for a in self.listed()["asks"])); time.sleep(0.4)
        self.assertEqual(self.got("sent"), "I wrote to you in Pocket Decisions: read my message and act on it.\n")

    def test_a_background_session(self):
        self.script("pane", '#!/bin/sh\n"$HOME/claude" --bg-pty-host\n')
        self.put("input", json.dumps({"session_id": "s1", "cwd": self.project, "source": "fork", "hook_event_name": "SessionStart"})); self.begin(); self.nothing("agent view")

    def test_the_sign_of_life(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); sign = self.home + "/.pocket-decisions/sessions/s1.watcher"
        os.utime(sign, (1, 1)); self.until(lambda: abs(os.stat(sign).st_mtime - time.time()) < 30)

    def test_told_again_but_not_for_ever(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); self.app(**self.answer())
        self.until(lambda: self.got("sent").count("\n") == 3); time.sleep(1); self.assertEqual(self.got("sent").count("\n"), 3)
        self.assertIn("three times", self.listed()["trouble"])

    def test_one_watcher_and_none_without_claude(self):
        self.begin(); self.put(".pocket-decisions/sessions/s1.watcher", "another"); self.until(lambda: self.got("over"))
        os.unlink(self.home + "/over"); os.unlink(self.home + "/.pocket-decisions/sessions/s1.where"); os.mkdir(self.home + "/sockets2")
        self.begin("../sockets2/abc123"); self.hook("end"); self.until(lambda: self.got("over"))


for part in (Renewing, Files, Projects, Sessions, Typing):
    for name in dir(Helper):  # not all over again
        if name.startswith("test_"): setattr(part, name, None)
del part  # or its tests are found twice


if __name__ == "__main__":
    unittest.main()
