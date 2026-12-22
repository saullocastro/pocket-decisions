import json, os, re, shutil, signal, stat, subprocess, sys, tempfile, time, unittest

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
        # For one project only.
        self.assertIn("No folder", self.run_("install", "--only", "nowhere", "--yes")[2])
        subprocess.run(["git", "init", "-q", "."], cwd=self.project, env=self.env)
        self.run_("install", "--only", ".", "--yes")
        status = subprocess.run(["git", "status", "--porcelain", "-uall"], cwd=self.project, env=self.env, stdout=subprocess.PIPE).stdout.decode()
        self.assertNotIn("settings.local", status)
        self.assertEqual(json.loads(self.read(settings)), before)
        self.assertIn("hook wait", self.read(self.project + "/.claude/settings.local.json"))
        self.run_("uninstall", "--only", ".", "--yes")
        self.assertEqual(json.loads(self.read(self.project + "/.claude/settings.local.json")), {})
        self.write("{ // a comment\n}", settings)
        self.assertIn("nothing changed", self.run_("install", "--yes")[2])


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
        self.assertEqual(self.listed()["recent"][0]["how"], "too-late")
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
        self.assertEqual(self.run_("withdraw", "Q12", "moot")[0], 0)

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
            self.run_("hook", "start", stdin=data, env={"CLAUDE_PROJECT_DIR": self.home + "/" + name})
        found = {p["name"]: bool(p["problems"]) for p in self.app(op="list")["projects"]}
        self.assertEqual((found.pop("Bridge monitoring"), sorted(found.values())), (False, [True] * len(found))); self.assertGreaterEqual(len(found), 4)

    def test_paths_are_quoted(self):
        folder = self.home + "/a$(touch PWNED) 'b"; os.mkdir(folder); self.write(EXAMPLE, folder + "/QUESTION_TO_AUTHOR.md")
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

    def test_not_blocked_twice_in_a_row(self):
        self.write("# Old\n"); self.assertEqual(self.hook("stop", stop_hook_active=True), {}); self.assertIn("decision", self.hook("stop"))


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
file("to", " ".join(args[:args.index("action")]) + ";" + os.environ["ZELLIJ_SESSION_ID"])
args = args[args.index("action") + 1:]
if args[0] == "list-panes": print('[{"id": 7, "is_plugin": true, "tab_name": "no"}, {"id": 7, "is_plugin": false, "tab_name": "Bridge"}]'); sys.exit()
assert args[args.index("--pane-id") + 1] == "7"
if args[0] in file("fails").split(): sys.exit("no " + args[0])
rule = "\x1b[38;5;244m\x1b[22m" + "\u2500" * 44
if args[0] == "dump-screen":
    # Wrapped at 40 columns, with a suggestion in faint.
    text = file("prompt")
    lines = [text[i:i + 40] for i in range(0, len(text), 40)] or ["\x1b[2msuggestion\x1b[22m"]
    n = int(file("frame") or 0); file("frame", str(n + 1))
    footer = "  mode \u00b7 esc to interrupt" if file("busy") else "  mode"
    print("\n".join([rule, " Do it?", " \u276f 1. Yes", "   2. No"] if file("dialog") else ["\u25cf Done %%d" %% (n if file("moving") else 0), rule, "\x1b[m\u276f\xa0" + lines[0]] + ["  " + l for l in lines[1:]] + [rule, footer]))
elif args[0] == "paste": file("prompt", file("intrude") + args[-1], "a")
elif args[0] == "send-keys": file("sent", file("prompt") + "\n", "a"); file("prompt", "")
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
    def put(self, name, text): self.write(text, self.home + "/" + name)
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
        self.assertTrue(self.got("sent").startswith("I answered Q12 in Pocket Decisions."), self.got("sent"))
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
        self.until(lambda: self.got("sent"))

    def test_a_turn_that_never_says_it_ended(self):
        self.begin(); self.hook("prompt"); self.put("moving", "1")
        self.assertEqual(self.listed()["session"]["state"], "working")
        self.app(**self.answer()); time.sleep(1); self.assertEqual(self.got("sent"), "")
        self.put("moving", ""); self.until(lambda: self.got("sent"))

    def test_enter_is_not_pressed_on_something_else(self):
        self.begin(); self.put("intrude", "rm everything "); self.app(**self.answer())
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

    def test_told_again_but_not_for_ever(self):
        self.env["POCKET_DECISIONS_AGAIN"] = "0.3"; self.begin(); self.app(**self.answer())
        self.until(lambda: self.got("sent").count("\n") == 3); time.sleep(1); self.assertEqual(self.got("sent").count("\n"), 3)
        self.assertIn("three times", self.listed()["trouble"])

    def test_one_watcher_and_none_without_claude(self):
        self.begin(); self.put(".pocket-decisions/sessions/s1.watcher", "another"); self.until(lambda: self.got("over"))
        os.unlink(self.home + "/over"); os.unlink(self.home + "/.pocket-decisions/sessions/s1.where"); os.mkdir(self.home + "/sockets2")
        self.begin("../sockets2/abc123"); self.hook("end"); self.until(lambda: self.got("over"))


for part in (Files, Sessions, Typing):
    for name in dir(Helper):  # not all over again
        if name.startswith("test_"): setattr(part, name, None)


if __name__ == "__main__":
    unittest.main()
