#!/usr/bin/env python3
"""Pocket Decisions, the part that runs on each machine.

It checks the questions file each Claude Code session keeps (FORMAT.md),
hands them to the app and stores the app's answers. When there is one, it
types a line into the session, for the author who sent it: what Claude Code's
hooks say carries no answer or approval from them, and an answer is just that.
One file, nothing to install but Python 3.6 or later.

What it knows is in ~/.pocket-decisions, never in the project: a cloned
repository must not be able to bring "answers of the author" with it.
"""
import hashlib
import json
import os
import re
import socket
import subprocess
import sys
import tempfile
import time

HOME = os.environ.get("POCKET_DECISIONS_HOME") or os.path.expanduser("~/.pocket-decisions")
SELF = os.path.join(HOME, "bin", "pocket-decisions")
MAIN = "QUESTION_TO_AUTHOR.md"
NAME = re.compile(r"QUESTION_TO_AUTHOR(\.[\w-]+)?\.md$")
ID = re.compile(r"[a-z0-9]{6,32}$")
REPLIES = ("agree", "explain", "custom")
NOTE_LIMIT = 6000

# ---------------------------------------------------------------- the file

NEEDED = ("blocking", "soon", "whenever")
FIELDS = {"needed", "meanwhile", "follows"}
B = r"[*_]{0,2}"  # bold or italic marks, allowed around any label


def parse(text):
    """(head, questions, problems). Problems are (line number, message)."""
    lines, head, questions, problems = text.lstrip("\ufeff").splitlines(), {}, [], []
    i = 0
    if lines and lines[0].strip() == "---":
        i = 1
        while i < len(lines) and lines[i].strip() != "---":
            m = re.match(r"\s*(\w+)\s*:\s*(.*)", lines[i])
            if m: head[m[1].lower()] = m[2].strip().strip("\"'")
            i += 1
        if i == len(lines): return head, [], [(1, "the top part has no closing ---")]
        i += 1
    for key in ("format", "project", "now"):
        if not head.get(key): problems.append((1, f"the top part has no '{key}:'"))
    if head.get("format", "1") != "1": problems.append((1, f"unknown format {head['format']}"))
    q, part, fence = None, None, None
    for n, line in enumerate(lines[i:], i + 1):
        s = line.strip()
        f = re.match(r"(`{3,}|~{3,})", s)
        if f:
            if fence is None: fence = f[1]
            elif s.startswith(fence) and not s.strip(fence[0]): fence = None
        plain = fence is None and not f
        if plain and re.match(r"##?\s", line):
            m = re.match(rf"##?\s+{B}Q\s*(\d+){B}\s*[:.\u2013\u2014-]\s*{B}(.+?){B}\s*$", line, re.I)
            if m:
                q = dict(id=f"Q{int(m[1])}", title=m[2].strip(), line=n, text=[], options={}, recommendation="")
                questions.append(q); part = "text"
            else:
                q = None; problems.append((n, f"heading is not '## Q<number>: title': {s}"))
            continue
        if q is None:
            if s and questions == [] and not problems: problems.append((n, "text before the first question"))
            continue
        if plain:
            m = re.match(rf"\s*[-*+]\s+{B}(\w+){B}\s*:{B}\s*(.*)", line)
            if m and m[1].lower() in FIELDS and part == "text" and not q["options"]:
                q[m[1].lower()] = m[2].strip(); continue
            m = re.match(rf"\s{{0,3}}[-*+]\s+{B}([A-Z]){B}\s*[:.)]{B}\s*(.+)", line)
            if m:
                if m[1] in q["options"]: problems.append((n, f"{q['id']}: option {m[1]} is there twice"))
                q["options"][m[1]] = m[2].strip(); part = m[1]; continue
            m = re.match(rf"\s*(?:[-*+]\s+|#+\s+)?{B}Recommendation{B}\s*:?{B}\s*(.*)", line, re.I)
            if m: q["recommendation"] = m[1].strip(); part = "recommendation"; continue
        if part == "text" or (part in q["options"] and not s): q["text"].append(line) if part == "text" else None
        elif part == "recommendation": q["recommendation"] = f"{q['recommendation']} {s}".strip()
        elif line[:1].isspace(): q["options"][part] += " " + s
        elif s: part = "text"; q["text"].append(line)
    if fence: problems.append((len(lines), "a code block is not closed"))
    seen = {}
    for q, after in zip(questions, questions[1:] + [None]):
        q["end"] = after["line"] - 1 if after else len(lines)
        q["text"] = "\n".join(q["text"]).strip()
        bad = lambda message: problems.append((q["line"], f"{q['id']}: {message}"))
        if q["id"] in seen: bad(f"the number is already used on line {seen[q['id']]}")
        seen.setdefault(q["id"], q["line"])
        q["needed"] = q.get("needed", "").lower().rstrip(".")
        if q["needed"] not in NEEDED: bad("needs '- Needed: blocking', 'soon' or 'whenever'")
        if not q["text"]: bad("has no text explaining it")
        if len(q["options"]) == 1: bad("has a single option")
        if not q["recommendation"]: bad("has no 'Recommendation:'")
        elif q["options"]:
            m = re.match(rf"{B}(?:option\s+)?([A-Z](?:\s*(?:,|and|\+)\s*[A-Z](?![\w']))*){B}(?![\w'])", q["recommendation"], re.I)
            q["recommended"] = re.findall(r"\b[A-Z]\b", m[1]) if m else []
            if not q["recommended"] or set(q["recommended"]) - set(q["options"]):
                bad("the recommendation does not start with the letter of an option")
        parts = [q["title"], q["text"], *(f"{k}:{v}" for k, v in sorted(q["options"].items())), q["recommendation"]]
        q["wording"] = hashlib.sha256("\0".join(" ".join(p.split()) for p in parts).encode()).hexdigest()[:8]
    return head, questions, sorted(problems)


def read(path):
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read()
    except (FileNotFoundError, NotADirectoryError):
        return None


def replace(path, text, mode=0o600):
    """Writes the whole file or nothing."""
    path = os.path.realpath(path)
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    try:
        mode = os.stat(path).st_mode & 0o777
    except OSError:
        pass
    fd, temp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".pocket-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(text)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(temp, mode)
        os.replace(temp, path)
    except BaseException:
        os.unlink(temp)
        raise


def load(path, default=None):
    try:
        return json.loads(read(path) or "null") or default
    except ValueError:
        return default


def save(path, value):
    replace(path, json.dumps(value, ensure_ascii=False, indent=1) + "\n")


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


# ------------------------------------------------------------- one project

class Project:
    """A questions file, and what is kept about it."""

    def __init__(self, file):
        self.file = os.path.realpath(file)
        self.key = hashlib.sha256(self.file.encode("utf-8", "surrogateescape")).hexdigest()[:12]
        self.dir = os.path.join(HOME, "projects", self.key)
        base = os.path.basename(self.file).replace("QUESTION_TO_AUTHOR", "QUESTIONS_DECIDED")
        self.decided_file = os.path.join(os.path.dirname(self.file), base)

    @staticmethod
    def by_key(key):
        if not re.match(r"[0-9a-f]{12}$", str(key)):
            return None
        info = load(os.path.join(HOME, "projects", key, "info.json"))
        return Project(info["file"]) if info else None

    def path(self, *parts):
        return os.path.join(self.dir, *parts)

    def info(self):
        return load(self.path("info.json"), {})

    def register(self, **more):
        info = self.info()
        new = {k: v for k, v in dict(info, file=self.file, **more).items() if v is not None}
        if new != info:
            save(self.path("info.json"), new)

    def questions(self):
        """(head, questions, problems), with what only the past can tell."""
        text = read(self.file)
        if text is None:
            return {}, [], []
        head, questions, problems = parse(text)
        closed = set(re.findall(r"^## (Q\d+):", read(self.decided_file) or "", re.M))
        here = {q["id"] for q in questions}
        for q in questions:
            if q["id"] in closed:
                problems.append((q["line"], q["id"] + ": the number belongs to a question already closed; give it a new one"))
        known = load(self.path("known.json"), {})
        for id, title in sorted(known.items()):
            if id not in here and id not in closed:
                problems.append((1, '%s ("%s") disappeared: put it back, or close it with applied or withdraw' % (id, title)))
        return head, questions, problems

    def remember(self, questions):
        """Notes the open questions, to notice one that disappears."""
        known = load(self.path("known.json"), {})
        new = dict(known, **{q["id"]: q["title"] for q in questions})
        for id in re.findall(r"^## (Q\d+):", read(self.decided_file) or "", re.M):
            new.pop(id, None)
        if new != known:
            save(self.path("known.json"), new)

    # Answers. Each is a file that never changes; what became of it is noted
    # beside it: typed/<id> when Claude was told to read it, delivered/<id>
    # when it did, closed/<id> at the end.

    def answers(self):
        """The newest answer to each question, oldest first."""
        newest = {}
        try:
            names = os.listdir(self.path("answers"))
        except OSError:
            names = []
        for name in names:
            a = load(self.path("answers", name)) if name.endswith(".json") else None
            if a and (a["question"] not in newest or a["received"] > newest[a["question"]]["received"]):
                newest[a["question"]] = a
        return sorted(newest.values(), key=lambda a: a["received"])

    def open_answers(self, questions=None):
        """Answers still to be carried out, each with how it stands."""
        questions = {q["id"]: q for q in (self.questions()[1] if questions is None else questions)}
        result = []
        for a in self.answers():
            if self.closed(a["id"]):
                continue
            q = questions.get(a["question"])
            a["typed"] = os.path.exists(self.path("typed", a["id"]))
            a["delivered"] = os.path.exists(self.path("delivered", a["id"]))
            a["title"] = q["title"] if q else a.get("title", "")
            a["stands"] = "gone" if q is None else "current" if q["wording"] == a["wording"] else "changed"
            if a["delivered"] and (a["stands"] == "gone" or a["reply"] == "explain" and a["stands"] == "changed"):
                self.close(a["id"], "explained" if a["stands"] == "changed" else "too-late")
                continue
            a["recommendation"] = q["recommendation"] if q else ""
            result.append(a)
        return result

    def closed(self, id):
        return load(self.path("closed", id))

    def close(self, id, how, what=""):
        if not self.closed(id):
            save(self.path("closed", id), {"how": how, "what": what, "at": now()})

    def mark(self, what, id):
        """Notes it, and whether it is this process that did."""
        os.makedirs(self.path(what), mode=0o700, exist_ok=True)
        try:
            os.close(os.open(self.path(what, id), os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
            return True
        except FileExistsError:
            return False

    def unmark(self, what, id):
        try:
            os.unlink(self.path(what, id))
        except OSError:
            pass

    def take_out(self, id, ending):
        """Moves question [id] to the decided file, with [ending] below it."""
        text = read(self.file) or ""
        q = next((q for q in parse(text)[1] if q["id"] == id), None)
        if q is None:
            return None
        lines = text.splitlines(True)
        block = "".join(lines[q["line"] - 1:q["end"]]).strip()
        rest = "".join(lines[:q["line"] - 1]).rstrip() + "\n\n" + "".join(lines[q["end"]:]).lstrip()
        block = re.sub(r"^.*", "## %s: %s" % (id, q["title"]), block, count=1)
        decided = read(self.decided_file) or "# Decided questions\n"
        # Decided first: cut off between the two, it is in both, which shows.
        if not re.search(r"^## %s:" % id, decided, re.M):
            replace(self.decided_file, decided.rstrip() + "\n\n" + block + "\n\n" + ending.strip() + "\n", 0o644)
        replace(self.file, rest.rstrip() + "\n", 0o644)
        self.remember(parse(rest)[1])
        return q


def quoted(text):
    return "\n".join("> " + line if line else ">" for line in text.strip().splitlines())


def short(text, limit):
    text = " ".join(text.split())
    return text if len(text) <= limit else text[:limit - 1] + "…"


def command(project, *words):
    return " ".join(['"%s"' % SELF, "--file", '"%s"' % project.file] + list(words))


def answers(project):
    """The answers still to be carried out, for Claude: new ones first, and no
    more than it is shown of a command's output."""
    parts, size = [], 0
    pending = sorted(project.open_answers(), key=lambda a: a["delivered"])
    for a in pending:
        said = {"agree": 'They agree with your recommendation ("%s").' % short(a["recommendation"], 300),
                "explain": "They need more explanation before they can decide.",
                "custom": "Their answer:"}[a["reply"]]
        text = "[%s] %s: %s\n%s" % (a["id"], a["question"], short(a["title"], 200), said)
        if a["note"]:
            text += ("" if a["reply"] == "custom" else "\nTheir note:") + "\n" + quoted(a["note"])
        if a["stands"] == "gone":
            text += "\nThis question was closed before the answer came. If the answer changes anything, act on it or ask again under a new number."
        elif a["stands"] == "changed":
            text += ("\nThe question was reworded after they answered it. Do not act on this unless it plainly still fits. "
                     "If it doesn't, leave the question open and run: " + command(project, "reask", a["id"]))
        elif a["reply"] == "explain":
            text += "\nRewrite the question in the file, under the same number, so that it is clear without opening anything else. Don't act on it yet."
        else:
            text += "\nCarry it out, then run: " + command(project, "applied", a["id"], '"<what was done>"')
        if parts and size + len(text) > 20000:
            parts.append("There are %d more: run this again after these." % (len(pending) - len(parts)))
            break
        project.mark("delivered", a["id"])
        parts.append(text)
        size += len(text)
    if not parts:
        return "No answers to carry out."
    return ("The author answered questions from %s, in the Pocket Decisions app. The quoted lines are their own words.\n\n"
            % project.file + "\n\n".join(parts))


# ---------------------------------------------------------------- sessions

def process_start(pid):
    """When the process started, to tell it from a later one with its number."""
    try:
        with open("/proc/%d/stat" % pid) as f:
            return f.read().rsplit(")", 1)[1].split()[19]
    except (OSError, IndexError):
        return None


def claude_process():
    """The Claude Code process this hook belongs to."""
    pid = os.getppid()
    while pid > 1:
        try:
            with open("/proc/%d/cmdline" % pid, "rb") as f:
                words = f.read().decode("utf-8", "replace").split("\0")
            with open("/proc/%d/stat" % pid) as f:
                parent = int(f.read().rsplit(")", 1)[1].split()[1])
        except (OSError, ValueError, IndexError):
            break
        # Its own program, or a script run by node; not any path with the word.
        if any(os.path.basename(w).startswith("claude") or "/claude-code/" in w for w in words[:2]):
            return pid
        pid = parent
    return None


def session_path(id):
    return os.path.join(HOME, "sessions", re.sub(r"[^\w-]", "_", id) + ".json")


def alive(session):
    """Whether it is running; None when that can't be seen from here."""
    if not session or session.get("state") == "ended":
        return False
    if session.get("host") != socket.gethostname():
        return None
    return bool(session.get("pid")) and process_start(session["pid"]) == session.get("pid_start")


def update_session(data, **changes):
    path = session_path(data["session_id"])
    old = load(path, {})
    new = dict(old, **changes)
    if "host" not in old or data.get("hook_event_name") == "SessionStart":
        root = os.environ.get("CLAUDE_PROJECT_DIR") or data.get("cwd") or os.getcwd()
        pid = claude_process()
        new.update(id=data["session_id"], dir=root, host=socket.gethostname(), pid=pid,
                   pid_start=process_start(pid) if pid else None,
                   zellij=os.environ.get("ZELLIJ_SESSION_NAME"), pane=os.environ.get("ZELLIJ_PANE_ID"))
        new.setdefault("file", os.path.realpath(os.path.join(root, MAIN)))
    if new.get("state") != old.get("state"):
        new["since"] = now()
    if new != old:
        save(path, new)
    return new


def own_project(session):
    """The session's project, if it is the session's to look after. With two
    in one folder, that is the one that last wrote the questions file."""
    project = Project(session["file"])
    owner = project.info().get("owner")
    if owner and owner != session["id"] and alive(load(session_path(owner))) is not False:
        return None
    project.register(owner=session["id"])
    return project


# ------------------------------------------------------------------- hooks

ABOUT = """Questions for the author of this project go in %(file)s, which they read and answer on their phone. Ask there whatever needs their decision, one decision per question, and go on with what doesn't depend on it. The layout:

---
format: 1
project: <name>
now: <what you are doing, in one line; keep it up to date>
---

## Q1: <a question that makes sense on its own in a list>

- Needed: blocking | soon | whenever
- Meanwhile: <optional: what happens until the answer comes>

<What they need to know to decide, without opening anything else. No secrets.>

- A: <option, with its consequence>
- B: <option, with its consequence>

Recommendation: A, because <reason>

Leave out the options for an open question; the recommendation is always there. The author answers in the Pocket Decisions app, which then types a line into this session for them, asking you to read the answers with:
%(command)s answers

 Numbers are never used again: look in %(decided)s too. Never remove a question by hand. When it is settled, run one of:
%(command)s applied <answer id> "<what was done>"
%(command)s applied Q1 --said "<the author's words, if they answered you here>" "<what was done>"
%(command)s withdraw Q1 "<why it no longer matters>\""""


def context(event, text):
    if text:
        print(json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": text}}))


def complaint(project, problems):
    lines = ["%s has %d problem%s to fix:" % (project.file, len(problems), "" if len(problems) == 1 else "s")]
    lines += ["- line %d: %s" % p for p in problems[:20]]
    if not parse(read(project.file) or "")[1]:
        lines.append("If it is in an older layout, convert it: keep every open question, and move the settled ones to %s." % project.decided_file)
    return "\n".join(lines)


def introduction(data, project):
    """The layout and the commands, for a session that doesn't know them: a
    new one, or one that was running when the hooks were added."""
    if update_session(data).get("introduced"):
        return ""
    update_session(data, introduced=True)
    return ABOUT % {"file": project.file, "decided": os.path.basename(project.decided_file), "command": command(project)}


def on_start(data):
    session = update_session(data, state="idle", introduced=False)
    project = own_project(session)
    if not project:
        return
    context("SessionStart", introduction(data, project))
    for a in project.open_answers():
        # A new session knows nothing of what an earlier one was told.
        if not a["delivered"] or data.get("source") in ("startup", "clear"):
            project.unmark("delivered", a["id"])
            project.unmark("typed", a["id"])


def on_prompt(data):
    project = own_project(update_session(data, state="working"))
    if project:
        context("UserPromptSubmit", introduction(data, project))


def on_edit(data):
    path = (data.get("tool_input") or {}).get("file_path") or ""
    if not NAME.match(os.path.basename(path)):
        return
    session = update_session(data, file=os.path.realpath(path))
    project = Project(path)
    project.register(owner=session["id"])
    _, questions, problems = project.questions()
    project.remember(questions)
    if problems:
        context("PostToolUse", complaint(project, problems))


def on_stop(data):
    session = update_session(data)
    project = own_project(session)
    if project and not data.get("stop_hook_active"):
        _, questions, problems = project.questions()
        project.remember(questions)
        # Once for each state of the file, not after every turn.
        mark = hashlib.sha256(json.dumps(problems).encode()).hexdigest()
        if problems and project.info().get("told") != mark:
            project.register(told=mark)
            print(json.dumps({"decision": "block", "reason": "\n\n".join(filter(None, [complaint(project, problems), introduction(data, project)]))}))
            return
    update_session(data, state="idle")


class LeftThere(Exception):
    """What was typed is still at the prompt, not sent."""


class Pane:
    """The zellij pane a session runs in."""

    def __init__(self, session):
        self.session = session

    def action(self, *words):
        r = subprocess.run(["zellij", "--session", self.session["zellij"], "action"] + list(words), stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
        if r.returncode:
            raise OSError("zellij action %s: %s" % (words[0], r.stderr.decode("utf-8", "replace").strip()[:200]))
        return r.stdout.decode("utf-8", "replace")

    def screen(self):
        return self.action("dump-screen", "--ansi", "--pane-id", self.session["pane"])

    def type(self, text):
        """Types [text], and Enter once it is what stands at the prompt."""
        self.action("paste", "--pane-id", self.session["pane"], text)
        wanted = "".join(text.split())
        for _ in range(20):
            time.sleep(0.15)
            if prompt(self.screen()) == wanted:
                self.action("send-keys", "--pane-id", self.session["pane"], "Enter")
                return
        raise LeftThere("typed into the session, but something else is at the prompt; Enter not pressed")


def prompt(screen):
    """What is written at Claude Code's prompt, without spaces (it wraps at the
    edge); None when there is no prompt, as while it shows a dialog. The prompt
    is what is between the last two ruled lines. Faint text is a suggestion."""
    lines = []
    for line in screen.splitlines():
        text, faint = "", False
        for piece in re.split(r"(\x1b\[[0-9;:]*m)", line):
            if piece.startswith("\x1b["):
                codes = piece[2:-1].split(";")
                if codes[0] in ("38", "48", "58"):
                    continue
                for code in codes:
                    faint = code == "2" or faint and code not in ("", "0", "22")
            elif not faint:
                text += piece
        lines.append(text.strip())
    rules = [i for i, line in enumerate(lines) if line.startswith("\u2500" * 10)]
    if len(rules) < 2 or not lines[rules[-2] + 1:rules[-1]] or not lines[rules[-2] + 1].startswith("\u276f"):
        return None
    return "".join("".join(lines[rules[-2] + 1:rules[-1]])[1:].split())


def new_answers(project):
    return [a for a in project.open_answers() if not a["typed"] and not a["delivered"]]


def announce(session, project):
    """Has Claude read the new answers, by typing that into its session, if the
    prompt is empty: not after a draft, nor into a dialog, where Enter would
    say yes to something."""
    pane = Pane(session)
    if prompt(pane.screen()) != "":
        return
    new = new_answers(project)
    names = [a["question"] for a in new]
    names = ", ".join(names[:-1]) + (" and " if names[:-1] else "") + names[-1]
    for a in new:
        project.mark("typed", a["id"])
    try:
        pane.type("I answered %s in Pocket Decisions. Read my answers and carry them out: %s" % (names, command(project, "answers")))
    except LeftThere:
        raise  # not to be typed again
    except Exception:
        for a in new:
            project.unmark("typed", a["id"])
        raise


def on_wait(data):
    """Runs in the background from the end of a turn (or the start of the
    session), and tells Claude of new answers when it is idle."""
    # In a file of its own: the stop hook, running at the same moment, writes
    # the session's.
    mine = session_path(data["session_id"])[:-len(".json")] + ".watcher"
    me = "%d %s" % (os.getpid(), now())
    replace(mine, me)
    pause = float(os.environ.get("POCKET_DECISIONS_PAUSE") or 5)
    before, still = None, 0
    while True:
        time.sleep(pause)
        session = load(session_path(data["session_id"]), {})
        if read(mine) != me or alive(session) is not True:
            return  # a later turn's took over, or Claude is gone
        if not session.get("zellij") or not session.get("pane"):
            continue  # nowhere to type; it may be resumed in zellij
        try:
            project = own_project(session)
            if not project or not new_answers(project):
                before = None
                continue
            if session.get("state") != "idle":
                # A turn the author interrupted doesn't end with a stop hook.
                # While Claude works, its screen keeps changing.
                screen = Pane(session).screen()
                still = still + 1 if screen == before else 0
                before = screen
                if still < 4:
                    continue
            announce(session, project)
            project.register(trouble=None)
        except Exception as e:  # zellij may answer the next time
            if project.info().get("trouble") != str(e):
                project.register(trouble=str(e))
                log("wait", e)


def on_end(data):
    if os.path.exists(session_path(data["session_id"])):
        update_session(data, state="ended")


HOOKS = {"start": on_start, "prompt": on_prompt, "edit": on_edit, "stop": on_stop, "wait": on_wait, "end": on_end}


def log(name, e):
    try:
        os.makedirs(HOME, mode=0o700, exist_ok=True)
        with open(os.path.join(HOME, "errors.log"), "a") as f:
            f.write("%s hook %s: %s: %s\n" % (now(), name, type(e).__name__, e))
    except OSError:
        pass


def hook(name):
    # A trouble of ours must not become one of Claude's.
    try:
        if os.environ.get("CLAUDE_CODE_ENTRYPOINT", "cli") != "cli":
            return  # claude -p and the like: nobody to answer to
        HOOKS[name](json.load(sys.stdin))
    except Exception as e:
        log(name, e)


# ----------------------------------------------------------------- the app

def tab_of(session):
    """The name of the zellij tab the session is in, if zellij says."""
    if not session.get("zellij") or not session.get("pane"):
        return None
    try:
        out = subprocess.run(["zellij", "--session", session["zellij"], "action", "list-panes", "--tab", "--json"],
                             stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=2).stdout
        for pane in json.loads(out.decode("utf-8", "replace")):
            if not pane.get("is_plugin") and str(pane.get("id")) == session["pane"]:
                return pane.get("tab_name")
    except (OSError, ValueError, subprocess.SubprocessError):
        pass
    return None


def overview(_):
    sessions = {}
    try:
        names = os.listdir(os.path.join(HOME, "sessions"))
    except OSError:
        names = []
    for name in names:
        s = load(os.path.join(HOME, "sessions", name)) if name.endswith(".json") else None
        if s and s.get("file"):
            sessions.setdefault(s["file"], []).append(s)
    projects = []
    for file in sorted(sessions):
        project = Project(file)
        running = [s for s in sessions[file] if alive(s) is not False]
        exists = os.path.exists(file)
        if not exists and not running:
            continue
        owner = project.info().get("owner")
        ranked = sorted(running or sessions[file], key=lambda s: (s["id"] == owner, s.get("since", "")))
        s = ranked[-1]
        head, questions, problems = project.questions()
        open_answers = {a["question"]: a for a in project.open_answers(questions)}
        for q in questions:
            a = open_answers.get(q["id"])
            q["answer"] = a and {k: a[k] for k in ("id", "reply", "note", "at", "typed", "delivered", "stands")}
            q.pop("line"), q.pop("end")
        recent = []
        for a in project.answers():
            closed = project.closed(a["id"])
            if closed:
                recent.append({"id": a["id"], "question": a["question"], "title": a.get("title", ""), "reply": a["reply"],
                               "note": a["note"], "how": closed["how"], "what": closed["what"], "at": closed["at"]})
        recent.sort(key=lambda r: r["at"])
        projects.append({
            "key": project.key, "file": file, "name": head.get("project") or os.path.basename(os.path.dirname(file)),
            "topic": head.get("topic"), "now": head.get("now"),
            "changed": int(os.stat(file).st_mtime) if exists else None,
            "trouble": project.info().get("trouble"), "questions": questions, "problems": [m for _, m in sorted(problems)], "recent": recent[-20:],
            "session": {"host": s.get("host"), "dir": s.get("dir"), "zellij": s.get("zellij"), "pane": s.get("pane"),
                        "tab": tab_of(s) if alive(s) else None, "running": alive(s), "state": s.get("state"), "since": s.get("since")},
        })
    return {"host": socket.gethostname(), "time": now(), "projects": projects}


def answer(request):
    project = Project.by_key(request.get("project"))
    if not project:
        return {"error": "no such project"}
    a = {k: request.get(k, "") for k in ("id", "question", "wording", "reply", "note", "at")}
    if not all(isinstance(v, str) for v in a.values()) or not ID.match(a["id"]) or a["reply"] not in REPLIES:
        return {"error": "not a valid answer"}
    a["note"] = a["note"].strip()
    if a["reply"] == "custom" and not a["note"]:
        return {"error": "your own answer needs a note"}
    if len(a["note"]) > NOTE_LIMIT:
        return {"error": "the note is longer than %d characters" % NOTE_LIMIT}
    path = project.path("answers", a["id"] + ".json")
    before = load(path)
    if before:  # sent again: the reply to the first time got lost
        same = all(before.get(k) == a[k] for k in a)
        return {"result": "stored"} if same else {"error": "that id is of another answer"}
    q = next((q for q in project.questions()[1] if q["id"] == a["question"]), None)
    if q is None:
        return {"result": "closed"}
    if q["wording"] != a["wording"]:
        q.pop("line"), q.pop("end")
        return {"result": "changed", "question": q}
    save(path, dict(a, title=q["title"], received=time.time()))
    return {"result": "stored"}


def app():
    """One request from the app on stdin, one reply on stdout. The app's SSH
    key can be limited to this command."""
    try:
        request = json.load(sys.stdin)
        reply = {"list": overview, "answer": answer}[request["op"]](request)
    except (ValueError, KeyError, TypeError) as e:
        reply = {"error": "not a valid request: %s" % type(e).__name__}
    print(json.dumps(dict(reply, version=1), ensure_ascii=True))


# --------------------------------------------------------- run by Claude

def find_project(file):
    if file:
        return Project(file)
    folder = os.getcwd()
    while True:
        found = [n for n in os.listdir(folder) if NAME.match(n)]
        if len(found) == 1:
            return Project(os.path.join(folder, found[0]))
        if found:
            sys.exit("Several questions files here, say which with --file: " + ", ".join(sorted(found)))
        if folder == os.path.dirname(folder):
            sys.exit("No %s here or above." % MAIN)
        folder = os.path.dirname(folder)


def check(project):
    _, questions, problems = project.questions()
    for n, message in sorted(problems):
        print("line %d: %s" % (n, message))
    print("%d open question%s, %s." % (len(questions), "" if len(questions) == 1 else "s", "with problems" if problems else "no problems"))
    sys.exit(bool(problems))


def applied(project, which, what, said=None):
    if not what.strip():
        sys.exit("Say what was done.")
    if ID.match(which) and not re.match(r"[qQ]\d+$", which):
        a = load(project.path("answers", which + ".json"))
        if not a:
            sys.exit("No answer %s." % which)
        newest = next((b for b in project.answers() if b["question"] == a["question"]), a)
        if newest["id"] != a["id"] and not project.closed(newest["id"]):
            sys.exit("The author has since answered %s again: see the answers command." % a["question"])
        id, words = a["question"], {"agree": "Agreed with the recommendation.", "explain": "", "custom": ""}[a["reply"]]
        if a["reply"] == "explain":
            sys.exit("They asked for an explanation: rewrite %s instead." % id)
        words = "\n\n".join(filter(None, [words, a["note"]]))
    else:
        id, a = which.upper(), next((a for a in project.open_answers() if a["question"] == which.upper()), None)
        if a and said is None:
            sys.exit("Give the id of the answer: %s." % a["id"])
        if said is None:
            sys.exit('Give the author\'s words: applied %s --said "..." "what was done".' % id)
        words = said
    ending = "**Answer** (%s):\n\n%s\n\n**Done:** %s" % (now()[:10], quoted(words), what.strip())
    q = project.take_out(id, ending)
    if a:
        project.close(a["id"], "applied", what.strip())
    print("%s closed." % id if q else "%s was already closed." % id)


def withdraw(project, id, why):
    id = id.upper()
    if not why.strip():
        sys.exit("Say why.")
    if not project.take_out(id, "**Withdrawn** (%s): %s" % (now()[:10], why.strip())):
        sys.exit("No open question %s." % id)
    for a in project.open_answers():
        if a["question"] == id:
            print("Note: the author had answered it (%s). Read that with the answers command." % a["id"])
    print("%s withdrawn." % id)


def reask(project, id):
    a = load(project.path("answers", id + ".json")) if ID.match(id) else None
    if not a:
        sys.exit("No answer %s." % id)
    project.close(id, "asked-again")
    print("%s stays open, to be answered again." % a["question"])


# ----------------------------------------------------------------- install

WEEK = 7 * 24 * 3600  # Claude Code ends a hook after 10 minutes otherwise
ENTRIES = [  # event, matcher, our hook, more
    ("SessionStart", None, "start", {}),
    ("SessionStart", None, "wait", {"async": True, "timeout": WEEK}),
    ("UserPromptSubmit", None, "prompt", {}),
    ("PostToolUse", "Edit|Write", "edit", {}),
    ("Stop", None, "stop", {"timeout": 60}),
    ("Stop", None, "wait", {"async": True, "timeout": WEEK}),
    ("SessionEnd", None, "end", {}),
]


def with_hooks(settings, install, allow=False):
    """The settings with our hooks (again), or without them; [allow] lets
    Claude run the helper without asking each time."""
    settings = json.loads(json.dumps(settings))
    hooks = settings.get("hooks", {})
    for event in list(hooks):
        for group in hooks[event]:
            group["hooks"] = [h for h in group.get("hooks", []) if SELF not in h.get("command", "")]
        hooks[event] = [g for g in hooks[event] if g["hooks"]]
        if not hooks[event]:
            del hooks[event]
    if install:
        for event, matcher, name, more in ENTRIES:
            group = {"matcher": matcher} if matcher else {}
            group["hooks"] = [dict({"type": "command", "command": '"%s" hook %s' % (SELF, name)}, **more)]
            hooks.setdefault(event, []).append(group)
    if hooks:
        settings["hooks"] = hooks
    else:
        settings.pop("hooks", None)
    rule = 'Bash("%s" *)' % SELF
    allowed = settings.get("permissions", {}).get("allow", [])
    if install and allow and rule not in allowed:
        settings.setdefault("permissions", {}).setdefault("allow", []).append(rule)
    elif not install and rule in allowed:
        allowed.remove(rule)
        if not allowed:
            del settings["permissions"]["allow"]
        if not settings["permissions"]:
            del settings["permissions"]
    return settings


def install(yes, on=True, allow=False, only=None):
    import difflib
    if only:
        if not os.path.isdir(only):
            sys.exit("No folder %s." % only)
        path = os.path.join(os.path.realpath(only), ".claude", "settings.local.json")
    else:
        path = os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "settings.json")
    old = read(path)
    try:
        settings = json.loads(old) if old and old.strip() else {}
        new = with_hooks(settings, on, allow)
    except (ValueError, AttributeError, TypeError):
        sys.exit("%s is not laid out as expected; nothing changed." % path)
    text = json.dumps(new, ensure_ascii=False, indent=2) + "\n"
    if new == settings:
        print("%s needs no change." % path)
    else:
        print("The change to %s:\n" % path)
        print("".join(difflib.unified_diff((old or "").splitlines(True), text.splitlines(True), "now", "then")))
        if not yes:
            print("Nothing changed yet. To do it, run this again with --yes.")
            return
    if on and yes:
        source = read(os.path.abspath(__file__))
        python = "/usr/bin/python3" if os.path.exists("/usr/bin/python3") else sys.executable
        replace(SELF, "#!%s\n" % python + source.split("\n", 1)[1])
        os.chmod(SELF, 0o700)
    if new != settings:
        if old is not None:
            replace(os.path.join(HOME, "settings-before", "%s-%d.json" % (time.strftime("%Y%m%d-%H%M%S"), os.getpid())), old)
        replace(path, text)
        print("Done." + (" Running sessions join in at their next turn." if on else " Your answers are still in %s." % HOME))


USAGE = """usage: pocket-decisions [--file FILE] COMMAND
  check                             look for mistakes in the questions file
  answers                           the author's answers still to be carried out
  applied ID "what was done"        close a question after carrying out its answer
  applied Q1 --said "words" "what"  the same, when they answered in the session
  withdraw Q1 "why"                 close a question that no longer matters
  reask ID                          drop an answer that no longer fits its question
  install [--only DIR] [--allow] [--yes]
                                    add the hooks to Claude Code's settings, for all
                                    projects or that in DIR; without --yes it only
                                    shows the change. --allow also lets Claude run
                                    this helper without asking you
  uninstall [--only DIR] [--yes]    take all of that out again
  app                               a request from the phone, on stdin"""


def main(args):
    file = said = None
    if args[:1] == ["--file"] and len(args) > 1:
        file, args = args[1], args[2:]
    name, args = (args[0], args[1:]) if args else ("", [])
    if "--said" in args and args.index("--said") + 1 < len(args):
        i = args.index("--said")
        said = args[i + 1]
        del args[i:i + 2]
    only = None
    if name in ("install", "uninstall") and "--only" in args and args.index("--only") + 1 < len(args):
        i = args.index("--only")
        only = args[i + 1]
        del args[i:i + 2]
    if name == "hook" and len(args) == 1 and args[0] in HOOKS:
        hook(args[0])
    elif name == "app" and not args:
        app()
    elif name == "install" and set(args) <= {"--yes", "--allow"}:
        install("--yes" in args, allow="--allow" in args, only=only)
    elif name == "uninstall" and args in ([], ["--yes"]):
        install(bool(args), on=False, only=only)
    elif name == "check" and not args:
        check(find_project(file))
    elif name == "answers" and not args:
        print(answers(find_project(file)))
    elif name == "applied" and len(args) == 2:
        applied(find_project(file), args[0], args[1], said)
    elif name == "withdraw" and len(args) == 2:
        withdraw(find_project(file), *args)
    elif name == "reask" and len(args) == 1:
        reask(find_project(file), args[0])
    else:
        sys.exit(USAGE)


if __name__ == "__main__":
    main(sys.argv[1:])
