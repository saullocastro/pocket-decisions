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
import shlex
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import time

HOME = os.environ.get("POCKET_DECISIONS_HOME") or os.path.expanduser("~/.pocket-decisions")
SELF = os.path.join(HOME, "bin", "pocket-decisions")
ANSWERS = os.path.join(HOME, "bin", "pocket-answers")  # the same, for Claude's commands only
MAIN = "QUESTION_TO_AUTHOR.md"
NAME = re.compile(r"QUESTION_TO_AUTHOR(\.[\w-]+)?\.md")
ID = re.compile(r"[a-z0-9]{6,32}")
REPLIES = ("agree", "explain", "custom")
NOTE_LIMIT = 6000
FILE_LIMIT = 1000000


class Trouble(Exception):
    """Something to tell whoever is waiting for it, in so many words."""


def short(text, limit):
    text = " ".join(text.split())
    return text if len(text) <= limit else text[:limit - 1] + "\u2026"


# ---------------------------------------------------------------- the file

NEEDED = ("blocking", "soon", "whenever")
FIELDS = {"needed", "meanwhile", "follows"}
B = r"[*_]{0,2}"  # bold or italic marks, allowed around any label


class Fence:
    """Follows ``` and ~~~ blocks, line by line."""

    open = None

    def plain(self, line):
        """Whether the line is outside of them."""
        s = line.strip()
        f = re.match(r"(`{3,}|~{3,})", s)
        if self.open:
            if s.startswith(self.open) and not s.strip(self.open[0]):
                self.open = None
            return False
        if f and not (s[0] == "`" and "`" in s[len(f.group(1)):]):
            self.open = f.group(1)
            return False
        return True


UNCLOSED_TOP = "the top part has no closing ---"
UNCLOSED_CODE = "a code block is not closed"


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
        if i == len(lines): return head, [], [(1, UNCLOSED_TOP)]
        i += 1
    for key in ("format", "project", "now"):
        if not head.get(key): problems.append((1, f"the top part has no '{key}:'"))
    if head.get("format", "1") != "1": problems.append((1, f"unknown format {head['format']}"))
    q, part, fence = None, None, Fence()
    for n, line in enumerate(lines[i:], i + 1):
        s = line.strip()
        plain = fence.plain(line)
        if plain and re.match(r"##?\s", line):
            m = re.match(rf"##?\s+{B}Q\s*(\d{{1,6}}){B}\s*[:.\u2013\u2014-]\s*{B}(.+?){B}\s*$", line, re.I)
            if m:
                q = dict(id=f"Q{int(m[1])}", title=m[2].strip(), line=n, text=[], options={}, recommendation="")
                questions.append(q); part = "text"
            else:
                q = None; problems.append((n, f"heading is not '## Q<number>: title', but \u201c{short(s, 60)}\u201d"))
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
            m = re.match(rf"\s*(?:[-*+]\s+|#+\s+)?{B}Recommendation{B}\s*:{B}\s*(.*)", line, re.I)
            if m:
                if q["recommendation"]: problems.append((n, f"{q['id']}: there is a second recommendation"))
                q["recommendation"] = f"{q['recommendation']} {m[1].strip()}".strip(); part = "recommendation"; continue
        if part == "text" or (part in q["options"] and not s): q["text"].append(line) if part == "text" else None
        elif part == "recommendation": q["recommendation"] = f"{q['recommendation']} {s}".strip()
        elif line[:1].isspace(): q["options"][part] += " " + s
        elif s: part = "text"; q["text"].append(line)
    if fence.open: problems.append((len(lines), UNCLOSED_CODE))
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
        q["wording"] = hashlib.sha256("\0".join(" ".join(p.split()) for p in parts).encode("utf-8", "surrogateescape")).hexdigest()[:8]
    return head, questions, sorted(problems)


def sections(text):
    """The closed questions in the decided file: {id: its text}."""
    result, id, fence = {}, None, Fence()
    for line in text.splitlines(True):
        m = fence.plain(line) and re.match(r"## (Q\d+):", line)
        if m:
            id = m.group(1)
            result[id] = ""
        if id:
            result[id] += line
    if fence.open:
        raise Trouble("a code block in the file of decided questions is not closed")
    return result


# ------------------------------------------------------------------- files

def read(path):
    """The text, or None without a file. Line ends, and bytes that are not
    UTF-8, come out the same when it is written again."""
    try:
        if not stat.S_ISREG(os.stat(path).st_mode):
            raise Trouble("%s is not a regular file" % path)
        with open(path, encoding="utf-8", errors="surrogateescape", newline="") as f:
            text = f.read(FILE_LIMIT + 1)
    except (FileNotFoundError, NotADirectoryError):
        return None
    if len(text) > FILE_LIMIT:
        raise Trouble("%s is too big" % path)
    return text


def private():
    """Our folder, closed to others whatever the umask says."""
    os.makedirs(HOME, mode=0o700, exist_ok=True)
    if os.stat(HOME).st_mode & 0o077:
        os.chmod(HOME, 0o700)


def replace(path, text):
    """Writes the whole file or nothing."""
    path = os.path.realpath(path)
    private()
    os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
    try:
        mode = os.stat(path).st_mode & 0o777
    except OSError:
        umask = os.umask(0o077)
        os.umask(umask)
        mode = 0o666 & ~umask
    fd, temp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".pocket-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape", newline="") as f:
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
    replace(path, json.dumps(value, indent=1) + "\n")


def remove(path):
    try:
        os.unlink(path)
    except OSError:
        pass


class Lock:
    """One process at a time, also on a home shared between machines."""

    def __init__(self, path):
        self.path = path + ".lock"

    def __enter__(self):
        private()
        os.makedirs(os.path.dirname(self.path), mode=0o700, exist_ok=True)
        end = time.time() + 10
        while True:
            try:
                os.close(os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
                return self
            except FileExistsError:
                pass
            try:
                # It is held for milliseconds: this one's holder was killed.
                if time.time() - os.stat(self.path).st_mtime > 60:
                    remove(self.path)
                    continue
            except OSError:
                continue
            if time.time() > end:
                raise Trouble("another command is busy with this; try again")
            time.sleep(0.02)

    def __exit__(self, *_):
        remove(self.path)


def now():
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def clean(value):
    """For showing: bytes that weren't UTF-8 become a mark."""
    if isinstance(value, str):
        return value.encode("utf-8", "surrogateescape").decode("utf-8", "replace")
    if isinstance(value, dict):
        return {clean(k): clean(v) for k, v in value.items()}
    return [clean(v) for v in value] if isinstance(value, (list, tuple)) else value


def say(text):
    sys.stdout.buffer.write(clean(text).encode("utf-8") + b"\n")
    sys.stdout.buffer.flush()


def heard():
    return json.loads(sys.stdin.buffer.read().decode("utf-8", "replace"))


# ------------------------------------------------------------- one project

class Project:
    """A questions file, and what is kept about it."""

    def __init__(self, file):
        folder, name = os.path.split(os.path.abspath(file))
        m = NAME.fullmatch(name)
        if not m:
            raise Trouble("%s is not the name of a questions file" % name)
        folder = os.path.realpath(folder)
        self.file = os.path.join(folder, name)
        self.decided_file = os.path.join(folder, "QUESTIONS_DECIDED%s.md" % (m.group(1) or ""))
        self.key = hashlib.sha256(self.file.encode("utf-8", "surrogateescape")).hexdigest()[:12]
        self.dir = os.path.join(HOME, "projects", self.key)

    @staticmethod
    def by_key(key):
        if not re.fullmatch(r"[0-9a-f]{12}", str(key)):
            return None
        info = load(os.path.join(HOME, "projects", key, "info.json"))
        return Project(info["file"]) if info else None

    def path(self, *parts):
        return os.path.join(self.dir, *parts)

    def info(self):
        return load(self.path("info.json"), {})

    def register(self, **more):
        with Lock(self.path("info.json")):
            info = self.info()
            new = {k: v for k, v in dict(info, file=self.file, **more).items() if v is not None}
            if new != info:
                save(self.path("info.json"), new)

    def decided(self):
        if os.path.exists(self.file) and os.path.exists(self.decided_file) and os.path.samefile(self.file, self.decided_file):
            raise Trouble("%s and %s are the same file" % (self.file, self.decided_file))
        return sections(read(self.decided_file) or "")

    def questions(self):
        """(head, questions, problems), with what only the past can tell. A
        question that can't be told from another is marked stuck."""
        text = read(self.file)
        head, questions, problems = parse(text or "") if text is not None else ({}, [], [])
        try:
            closed = self.decided()
        except Trouble as e:
            return head, questions, problems + [(1, str(e))]
        ids = [q["id"] for q in questions]
        for q in questions:
            if q["id"] in closed:
                q["stuck"] = "the number belongs to a question already closed"
                problems.append((q["line"], "%s: %s; give it a new one" % (q["id"], q["stuck"])))
            elif ids.count(q["id"]) > 1:
                q["stuck"] = "two questions have this number"
        if not broken(problems):
            for id, title in sorted(load(self.path("known.json"), {}).items()):
                if id not in ids and id not in closed:
                    problems.append((1, '%s ("%s") disappeared: put it back, or close it with applied or withdraw' % (id, short(title, 60))))
        return head, questions, problems

    def remember(self, questions):
        """Notes the open questions, to notice one that disappears."""
        known = load(self.path("known.json"), {})
        closed = self.decided()
        new = dict(known, **{q["id"]: q["title"] for q in questions})
        new = {id: title for id, title in new.items() if id not in closed}
        if new != known:
            save(self.path("known.json"), new)

    # Answers. Each is a file that never changes; what became of it is noted
    # beside it: typed/<id> on telling Claude to read it, delivered/<id> when
    # it did, closed/<id> at the end.

    def answers(self, questions=None):
        """The newest answer to each question, oldest first, each with how it
        stands. Only looks: a file that is away for a moment, or being edited,
        must not change what is known."""
        questions = self.questions()[1] if questions is None else questions
        decided = self.decided()
        newest = {}
        try:
            names = os.listdir(self.path("answers"))
        except OSError:
            names = []
        for name in names:
            a = load(self.path("answers", name)) if name.endswith(".json") else None
            if a and (a["question"] not in newest or a["received"] > newest[a["question"]]["received"]):
                newest[a["question"]] = a
        for a in newest.values():
            same = [q for q in questions if q["id"] == a["question"]]
            a["stands"] = ("current" if any(q["wording"] == a["wording"] for q in same) else "changed" if same
                           else "closed" if a["question"] in decided else "missing")
            a["typed"] = load(self.path("typed", a["id"]), {})
            a["delivered"] = os.path.exists(self.path("delivered", a["id"]))
            a["closed"] = load(self.path("closed", a["id"]))
            if not a["closed"] and a["delivered"]:
                if a["stands"] == "closed":
                    a["closed"] = {"how": "too-late", "what": "", "at": a["at"]}
                elif a["stands"] == "changed" and a["reply"] == "explain":
                    a["closed"] = {"how": "explained", "what": "", "at": a["at"]}
        return sorted(newest.values(), key=lambda a: a["received"])

    def open_answers(self, questions=None):
        """Those still to be carried out."""
        return [a for a in self.answers(questions) if not a["closed"]]

    def close(self, id, how, what=""):
        if not load(self.path("closed", id)):
            save(self.path("closed", id), {"how": how, "what": what, "at": now()})

    def take_out(self, id, ending):
        """Moves question [id] to the decided file, with [ending] below it.
        None when that was done before."""
        with Lock(self.path("closing")):
            while True:
                text, decided_text = read(self.file), read(self.decided_file)
                closed = self.decided()
                if text is None:
                    raise Trouble("There is no %s." % self.file)
                _, questions, problems = parse(text)
                if broken(problems):
                    raise Trouble("Mend %s first: %s." % (self.file, broken(problems)))
                found = [q for q in questions if q["id"] == id]
                if not found and id in closed:
                    self.remember(questions)
                    return None
                if not found:
                    raise Trouble("%s is not in %s, nor among the decided ones. If it was removed, put it back first." % (id, self.file))
                if len(found) > 1:
                    raise Trouble("%s is there twice: give the newer one another number first." % id)
                q = found[0]
                nl = "\r\n" if "\r\n" in text else "\n"
                block = "## %s: %s" % (id, q["title"]) + nl + block_of(text, q).partition("\n")[2]
                before, after = "".join(text.splitlines(True)[:q["line"] - 1]), "".join(text.splitlines(True)[q["end"]:])
                # Cut off between the two files, it was in both: only the
                # second half is left to do then.
                if id in closed and not closed[id].startswith(block.rstrip()):
                    raise Trouble("%s was already the number of another question, now closed: give this one a new number first." % id)
                if read(self.file) != text:
                    continue  # Claude is editing it
                if id not in closed:
                    replace(self.decided_file, (decided_text or "# Decided questions").rstrip() + nl * 2 + block.rstrip() + nl * 2 + ending.strip().replace("\n", nl) + nl)
                replace(self.file, (before.rstrip() + nl * 2 + after).rstrip() + nl)
                self.remember(parse(after)[1])
                return q


def broken(problems):
    """What makes it unclear where questions begin and end, if anything."""
    return next((m for _, m in problems if m in (UNCLOSED_TOP, UNCLOSED_CODE)), None)


def block_of(text, q):
    return "".join(text.splitlines(True)[q["line"] - 1:q["end"]]).strip() + "\n"


def quoted(text):
    return "\n".join("> " + line if line else ">" for line in text.strip().splitlines())


def command(file, *words):
    return " ".join([shlex.quote(ANSWERS), "--file", shlex.quote(file)] + list(words))


def readable(project):
    """Goes on only if the file can be understood: how an answer stands
    depends on it."""
    head, questions, problems = project.questions()
    if broken(problems):
        raise Trouble("Mend %s first: %s." % (project.file, broken(problems)))
    return questions


def answers(project):
    """The answers still to be carried out, for Claude: new ones first, and no
    more than it is shown of a command's output."""
    parts, told, size = [], [], 0
    pending = sorted(project.open_answers(readable(project)), key=lambda a: a["delivered"])
    for a in pending:
        said = {"agree": "They agree with your recommendation, which was:\n" + quoted(a["recommendation"]),
                "explain": "They need more explanation before they can decide.",
                "custom": "Their answer:"}[a["reply"]]
        text = "[%s] %s: %s\n%s" % (a["id"], a["question"], short(a["title"], 200), said)
        if a["note"]:
            text += ("" if a["reply"] == "custom" else "\nTheir note:") + "\n" + quoted(a["note"])
        if a["stands"] == "closed":
            text += "\nThis question was closed before the answer came. If the answer changes anything, act on it or ask again under a new number."
        elif a["stands"] == "missing":
            text += "\nThis question is not in the file now. Put it back as it was before anything else; it was:\n" + quoted(a["asked"])
        elif a["stands"] == "changed":
            text += ("\nThe question was changed after they answered it. What they answered was:\n" + quoted(a["asked"]) +
                     "\nDon't act on it. Leave the question open and run: " + command(project.file, "reask", a["id"]) +
                     "\nOnly if the change leaves their answer beyond doubt, carry it out and add --reworded to the applied command.")
        elif a["reply"] == "explain":
            text += "\nRewrite the question in the file, under the same number, so that it is clear without opening anything else. Don't act on it yet."
        else:
            text += "\nCarry it out, then run: " + command(project.file, "applied", a["id"], "'<what was done>'")
        if parts and size + len(text) > 20000:
            parts.append("There are %d more: run this again after these." % (len(pending) - len(told)))
            break
        parts.append(text)
        told.append(a["id"])
        size += len(text)
    if not parts:
        return say("No answers to carry out.")
    say("The author answered questions from %s, in the Pocket Decisions app. The quoted lines after \"Their answer\" and \"Their note\" are their own words.\n\n"
        % project.file + "\n\n".join(parts))
    for id in told:  # once it is really out
        save(project.path("delivered", id), now())


# ---------------------------------------------------------------- sessions

def stat_of(pid):
    """What Linux tells of a process: state, parent, group, session, terminal,
    the terminal's foreground group, ... (from field 3 of man proc_pid_stat)."""
    try:
        with open("/proc/%d/stat" % pid, encoding="utf-8", errors="replace") as f:
            return f.read().rsplit(")", 1)[1].split()
    except (OSError, IndexError):
        return None


def words_of(pid, what="cmdline"):
    try:
        with open("/proc/%d/%s" % (pid, what), "rb") as f:
            return os.fsdecode(f.read()).split("\0")
    except OSError:
        return []


def process_start(pid):
    """When the process started, to tell it from a later one with its number."""
    s = stat_of(pid) if pid else None
    return s and s[19]


def claude_process():
    """The Claude Code process this hook belongs to."""
    pid = os.getppid()
    while pid > 1:
        # Its own program, or a script run by node; not any path with the word.
        if any(os.path.basename(w).startswith("claude") or "/claude-code/" in w for w in words_of(pid)[:2]):
            return pid
        s = stat_of(pid)
        pid = int(s[1]) if s else 0
    return None


def session_path(id, ending=".json"):
    return os.path.join(HOME, "sessions", re.sub(r"[^\w-]", "_", id) + ending)


def alive(session):
    if not session or session.get("state") == "ended":
        return False
    if session.get("host") == socket.gethostname():
        return bool(session.get("pid")) and process_start(session["pid"]) == session.get("pid_start")
    # Of another machine that shares this home: its watcher gives a sign of
    # life every minute.
    try:
        return time.time() - os.stat(session_path(session["id"], ".watcher")).st_mtime < 300
    except OSError:
        return False


def update_session(data, **changes):
    path = session_path(data["session_id"])
    with Lock(path):
        old = load(path, {})
        new = dict(old, **changes)
        if "host" not in old or data.get("hook_event_name") == "SessionStart":
            root = os.environ.get("CLAUDE_PROJECT_DIR") or data.get("cwd") or os.getcwd()
            pid = claude_process()
            new.update(id=data["session_id"], dir=root, host=socket.gethostname(), pid=pid, pid_start=process_start(pid))
            new.setdefault("file", os.path.join(os.path.realpath(root), MAIN))
            new.setdefault("state", "working")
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
    if owner and owner != session["id"]:
        other = load(session_path(owner)) or {}
        same = all(other.get(k) == session.get(k) for k in ("host", "pid", "pid_start"))  # it went on as this one
        if alive(other) and not same:
            return None
    project.register(owner=session["id"])
    return project


# ------------------------------------------------------------------- hooks

ABOUT = """%(first)sQuestions for the author of this project go in %(file)s, which they read and answer on their phone. Ask there whatever needs their decision, one decision per question, and go on with what doesn't depend on it. The layout:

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


OTHER = """Another session in this folder keeps %s: leave that file to it, and use one of your own, with a short word for what you work on in place of <topic>, also as 'topic:' in its top part.

"""


def context(event, text):
    if text:
        say(json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": clean(text)}}))


def complaint(project, problems):
    lines = ["%s has %d problem%s to fix:" % (project.file, len(problems), "" if len(problems) == 1 else "s")]
    lines += ["- line %d: %s" % p for p in problems[:20]]
    if not parse(read(project.file) or "")[1]:
        lines.append("If it is in an older layout, convert it: keep every open question, and move the settled ones to %s." % project.decided_file)
    return "\n".join(lines)


def introduction(data, session, project):
    """The layout and the commands, for a session that doesn't know them: a
    new one, or one that was running when the hooks were added."""
    if session.get("introduced"):
        return ""
    update_session(data, introduced=True)
    file = project.file if project else os.path.join(os.path.dirname(session["file"]), "QUESTION_TO_AUTHOR.<topic>.md")
    return ABOUT % {"first": "" if project else OTHER % session["file"], "file": file, "command": command(file),
                    "decided": os.path.basename(file).replace("QUESTION_TO_AUTHOR", "QUESTIONS_DECIDED")}


def on_start(data):
    source = data.get("source")
    # Compacting may happen in the middle of a turn.
    session = update_session(data, introduced=False, **({} if source == "compact" else {"state": "idle"}))
    project = own_project(session)
    texts = [introduction(data, session, project)]
    waiting = project.open_answers() if project else []
    if source in ("startup", "clear"):
        for a in waiting:  # it knows nothing of what an earlier one was told
            remove(project.path("typed", a["id"]))
            remove(project.path("delivered", a["id"]))
    elif any(a["delivered"] for a in waiting):
        texts.append("Some answers you have read are not carried out yet. To see them again: " + command(project.file, "answers"))
    context("SessionStart", "\n\n".join(texts))
    folder = os.path.join(HOME, "sessions")
    for name in os.listdir(folder):  # those of over a month ago
        path = os.path.join(folder, name)
        try:
            if time.time() - os.stat(path).st_mtime > 30 * 86400 and not alive(load(os.path.splitext(path)[0] + ".json")):
                remove(path)
        except OSError:
            pass


def on_prompt(data):
    session = update_session(data, state="working")
    context("UserPromptSubmit", introduction(data, session, own_project(session)))


def on_edit(data):
    path = (data.get("tool_input") or {}).get("file_path") or ""
    if not NAME.fullmatch(os.path.basename(path)):
        return
    project = Project(path)
    session = update_session(data, file=project.file)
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
            text = [complaint(project, problems), introduction(data, session, project)]
            say(json.dumps({"decision": "block", "reason": clean("\n\n".join(filter(None, text)))}))
            return
    update_session(data, state="idle")


def on_end(data):
    if os.path.exists(session_path(data["session_id"])):
        update_session(data, state="ended")


# ------------------------------------------------- typing into the session

class Pane:
    """The zellij pane that Claude, process [claude], shows itself in.

    The names in the environment don't settle which that is: a session can be
    renamed and its name taken by another, and what runs in tmux or in the
    background has them too. So it is found from the process: up to the zellij
    server it runs under, and the pane that server started."""

    def __init__(self, claude):
        self.claude = claude
        me = stat_of(claude)
        if not me:
            raise Trouble("Claude is gone")
        child, server = claude, None
        while not server:
            s = stat_of(child)
            parent = int(s[1]) if s else 0
            if parent <= 1:
                raise Trouble("this session is not in a zellij pane; mention your answers there")
            words = words_of(parent)
            for i, w in enumerate(words[:3]):
                if os.path.basename(w) == "zellij" and words[i + 1:i + 2] == ["--server"]:
                    server, self.zellij, path = parent, w, words[i + 2]
            if not server:
                child = parent
        self.env = dict(w.split("=", 1) for w in words_of(child, "environ") if "=" in w)
        self.id = self.env.get("ZELLIJ_PANE_ID")
        if not self.id or stat_of(child)[4] != me[4]:
            raise Trouble("this session is in a terminal of its own inside the zellij pane; mention your answers there")
        name = self.socket_of(server, path)
        # Newer versions name the socket by an id, and find a pane's own
        # session by it, whatever it is called now; older by the name.
        self.to = [] if name == self.env.get("ZELLIJ_SESSION_ID") else ["--session", name]
        self.session = self.env.get("ZELLIJ_SESSION_NAME") if not self.to else name
        if not os.path.isabs(self.zellij) or not os.path.exists(self.zellij):
            self.zellij = shutil.which("zellij", path=self.env.get("PATH")) or "zellij"

    @staticmethod
    def socket_of(server, path):
        folder = os.path.dirname(path)
        others = [os.path.join(folder, n) for n in sorted(os.listdir(folder))]
        for path in [path] + others:
            try:
                with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
                    s.settimeout(1)
                    s.connect(path)
                    if struct.unpack("3i", s.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, 12))[0] == server:
                        return os.path.basename(path)
            except OSError:
                pass
        raise Trouble("zellij doesn't answer")

    def in_front(self):
        """Whether Claude has the pane's terminal: not stopped with Ctrl+Z,
        nor in the background."""
        s = stat_of(self.claude)
        return bool(s) and s[0] not in "TtZX" and s[2] == s[5]

    def action(self, *words):
        r = subprocess.run([self.zellij] + self.to + ["action"] + list(words), env=self.env, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
        if r.returncode:
            raise Trouble("zellij %s: %s" % (words[0], short(r.stderr.decode("utf-8", "replace"), 200)))
        return r.stdout.decode("utf-8", "replace")

    def screen(self):
        return self.action("dump-screen", "--ansi", "--pane-id", self.id)

    def prompt(self):
        return prompt(self.screen()) if self.in_front() else None

    def paste(self, text):
        self.action("paste", "--pane-id", self.id, text)

    def enter(self, text):
        """Presses Enter once [text], and nothing else, is at the prompt."""
        for _ in range(20):
            if self.prompt() == squeezed(text):
                return self.action("send-keys", "--pane-id", self.id, "Enter")
            time.sleep(0.15)
        raise Trouble("typed into the session, but something else is at the prompt too; Enter not pressed")

    def tab(self):
        for pane in json.loads(self.action("list-panes", "--tab", "--json")):
            if not pane.get("is_plugin") and str(pane.get("id")) == self.id:
                return pane.get("tab_name")


def squeezed(text):
    return "".join(text.split())


def prompt(screen):
    """What is written at Claude Code's prompt, without spaces (it wraps at the
    edge); None when it isn't waiting there, as while it works or shows a
    dialog. The prompt is what is between the last two ruled lines. Faint text
    is a suggestion."""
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
    if len(rules) < 2:
        return None
    top, bottom = rules[-2:]
    if not lines[top + 1].startswith("\u276f") or "esc to i" in " ".join(lines[max(top - 2, 0):top] + lines[bottom:]):
        return None
    return squeezed("".join(lines[top + 1:bottom])[1:])


def untold(project):
    """The answers Claude should be told of now. One it was told of and hasn't
    read is due again after a while."""
    again = float(os.environ.get("POCKET_DECISIONS_AGAIN") or 60)
    return [a for a in project.open_answers() if not a["delivered"]
            and (not a["typed"].get("sent") or time.time() - a["typed"]["sent"] > again)]


def announce(project, pane, new):
    """Has Claude read the new answers, by typing that into its session: only
    at an empty prompt, not after a draft, nor into a dialog, where Enter would
    say yes to something."""
    at = pane.prompt()
    if at is None:
        return
    line = next((a["typed"]["line"] for a in new if a["typed"].get("line") and not a["typed"].get("sent")
                 and squeezed(a["typed"]["line"]) == at), None)
    if line:  # typed before, but not sent
        new = [a for a in new if a["typed"].get("line") == line]
    elif at:
        return
    else:
        new = [a for a in new if a["typed"].get("tries", 0) < 3]
        if not new:
            raise Trouble("Claude was told of your answer three times and hasn't read it; have a look at the session")
        names = [a["question"] for a in new]
        names = ", ".join(names[:-1]) + (" and " if names[:-1] else "") + names[-1]
        line = "I answered %s in Pocket Decisions. Read my answers and carry them out: %s" % (names, command(project.file, "answers"))
        if not line.isprintable():
            raise Trouble("the folder's name has characters that can't be typed")
        pane.paste(line)
        for a in new:
            a["typed"] = {"line": line, "tries": a["typed"].get("tries", 0) + 1}
            save(project.path("typed", a["id"]), a["typed"])
    pane.enter(line)
    for a in new:
        save(project.path("typed", a["id"]), dict(a["typed"], sent=time.time()))


def on_wait(data):
    """Runs in the background from the end of a turn (or the start of the
    session), and tells Claude of new answers when it is idle."""
    claude = claude_process()
    # In a file of its own: the stop hook, running at the same moment, writes
    # the session's.
    mine = session_path(data["session_id"], ".watcher")
    me = "%d %s" % (os.getpid(), now())
    replace(mine, me)
    pause = float(os.environ.get("POCKET_DECISIONS_PAUSE") or 5)
    before, still, sign = None, 0, 0
    while True:
        time.sleep(pause)
        session = load(session_path(data["session_id"])) or {}
        if not claude or read(mine) != me or session.get("pid") != claude or not alive(session):
            return  # a later turn's took over, or Claude is gone
        project = None
        try:
            if time.time() - sign > 60:
                sign = time.time()
                os.utime(mine)
                where(data["session_id"], claude)
            project = own_project(session)
            new = untold(project) if project else []
            if not new:
                before = None
                if project and not any(not a["delivered"] for a in project.open_answers()):
                    project.register(trouble=None)
                continue
            pane = Pane(claude)
            if session.get("state") != "idle":
                # A turn the author interrupted doesn't end with a stop hook.
                # While Claude works, its screen keeps changing.
                screen = pane.screen()
                still = still + 1 if screen == before else 0
                before = screen
                if still < 4:
                    continue
            announce(project, pane, new)
            if any(load(project.path("typed", a["id"]), {}).get("sent") for a in new):
                project.register(trouble=None)
        except Exception as e:  # it may work the next time
            if project and project.info().get("trouble") != str(e):
                project.register(trouble=str(e))
                log("wait", e)


def where(id, claude):
    """Notes where the session shows itself, for the overview."""
    try:
        pane = Pane(claude)
        place = {"zellij": pane.session, "tab": pane.tab()}
    except (Trouble, OSError, ValueError, subprocess.SubprocessError):
        place = {}
    save(session_path(id, ".where"), place)


HOOKS = {"start": on_start, "prompt": on_prompt, "edit": on_edit, "stop": on_stop, "wait": on_wait, "end": on_end}


def log(name, e):
    try:
        private()
        with open(os.path.join(HOME, "errors.log"), "a", encoding="utf-8", errors="replace") as f:
            f.write("%s hook %s: %s: %s\n" % (now(), name, type(e).__name__, e))
    except OSError:
        pass


def hook(name):
    # A trouble of ours must not become one of Claude's.
    try:
        if os.environ.get("CLAUDE_CODE_ENTRYPOINT", "cli") != "cli":
            return  # claude -p and the like: nobody to answer to
        HOOKS[name](heard())
    except Exception as e:
        log(name, e)


# ----------------------------------------------------------------- the app

def shown(q):
    return {k: v for k, v in q.items() if k not in ("line", "end")}


def summary(project, sessions):
    info, exists = project.info(), os.path.lexists(project.file)
    running = [s for s in sessions if alive(s)]
    if not running and not exists and not load(project.path("known.json")):
        return None
    result = {"key": project.key, "file": project.file, "name": os.path.basename(os.path.dirname(project.file)),
              "questions": [], "recent": [], "problems": [], "trouble": info.get("trouble"), "session": None}
    if sessions:
        s = max(running or sessions, key=lambda s: (s["id"] == info.get("owner"), s.get("since", "")))
        place = load(session_path(s["id"], ".where"), {})
        result["session"] = {"host": s.get("host"), "dir": s.get("dir"), "zellij": place.get("zellij"), "tab": place.get("tab"),
                             "running": alive(s), "state": s.get("state"), "since": s.get("since")}
    try:
        head, questions, problems = project.questions()
        result.update(name=head.get("project") or result["name"], topic=head.get("topic"), now=head.get("now"),
                      changed=int(os.stat(project.file).st_mtime) if exists else None, problems=[m for _, m in sorted(problems)])
        everything = project.answers(questions)
        standing = {a["question"]: a for a in everything if not a["closed"]}
        for q in questions:
            a = standing.get(q["id"])
            q["answer"] = a and dict({k: a[k] for k in ("id", "reply", "note", "at", "delivered", "stands")}, typed=bool(a["typed"].get("sent")))
        result["questions"] = [shown(q) for q in questions]
        recent = [dict({k: a[k] for k in ("id", "question", "title", "reply", "note")}, **a["closed"]) for a in everything if a["closed"]]
        result["recent"] = sorted(recent, key=lambda r: r["at"])[-20:]
    except (Trouble, OSError, ValueError, KeyError) as e:
        # One odd file must not hide the other projects.
        result["problems"] = [str(e) or type(e).__name__]
    return result


def overview(_):
    def listed(folder):
        try:
            return sorted(os.listdir(os.path.join(HOME, folder)))
        except OSError:
            return []
    sessions = {}
    for name in listed("sessions"):
        s = load(os.path.join(HOME, "sessions", name)) if name.endswith(".json") else None
        if s and s.get("file"):
            sessions.setdefault(s["file"], []).append(s)
    projects = []
    for key in listed("projects"):
        project = Project.by_key(key)
        if project:
            projects.append(summary(project, sessions.get(project.file, [])))
    return {"host": socket.gethostname(), "time": now(), "projects": sorted(filter(None, projects), key=lambda p: p["file"])}


def answer(request):
    project = Project.by_key(request.get("project"))
    if not project:
        return {"error": "no such project"}
    a = {k: request.get(k, "") for k in ("id", "question", "wording", "reply", "note", "at")}
    if not all(isinstance(v, str) for v in a.values()) or not ID.fullmatch(a["id"]) or a["reply"] not in REPLIES:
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
    text = read(project.file)
    _, questions, problems = project.questions()
    q = next((q for q in questions if q["id"] == a["question"]), None)
    if q is None:
        if a["question"] in project.decided():
            return {"result": "closed"}
        return {"error": "%s is not in the questions file at this moment; try again later" % a["question"]}
    if q.get("stuck"):
        return {"error": "%s can't be answered yet: %s. Claude is asked to mend that." % (q["id"], q["stuck"])}
    if q["wording"] != a["wording"]:
        return {"result": "changed", "question": shown(q)}
    # With what was asked: the file may say something else by the time Claude
    # reads the answer.
    save(path, dict(a, title=q["title"], recommendation=q["recommendation"], asked=block_of(text, q), received=time.time()))
    return {"result": "stored"}


def app():
    """One request from the app on stdin, one reply on stdout. The app's SSH
    key can be limited to this command."""
    try:
        request = heard()
        reply = {"list": overview, "answer": answer}[request["op"]](request)
    except Trouble as e:
        reply = {"error": str(e)}
    except (ValueError, KeyError, TypeError) as e:
        reply = {"error": "not a valid request: %s" % type(e).__name__}
    say(json.dumps(clean(dict(reply, version=1))))


# --------------------------------------------------------- run by Claude

def find_project(file):
    if file:
        return Project(file)
    folder = os.getcwd()
    while True:
        found = [n for n in os.listdir(folder) if NAME.fullmatch(n)]
        if len(found) == 1:
            return Project(os.path.join(folder, found[0]))
        if found:
            raise Trouble("Several questions files here, say which with --file: " + ", ".join(sorted(found)))
        if folder == os.path.dirname(folder):
            raise Trouble("No %s here or above." % MAIN)
        folder = os.path.dirname(folder)


def check(project):
    _, questions, problems = project.questions()
    for n, message in sorted(problems):
        say("line %d: %s" % (n, message))
    say("%d open question%s, %s." % (len(questions), "" if len(questions) == 1 else "s", "with problems" if problems else "no problems"))
    sys.exit(bool(problems))


def in_words(a):
    """The answer, for the file of decided questions."""
    words = quoted("\n\n".join(filter(None, ["Agreed with the recommendation: " + a["recommendation"] if a["reply"] == "agree" else "", a["note"]])))
    if a["stands"] == "changed":
        words += "\n\nThis was their answer before the question was reworded. It said:\n\n" + quoted(a["asked"])
    return words


def applied(project, which, what, said=None, reworded=False):
    what = " ".join(what.split())
    if not what:
        raise Trouble("Say what was done.")
    everything = project.answers(readable(project))
    if re.fullmatch(r"[qQ]\d+", which):
        id, a = which.upper(), next((a for a in everything if a["question"] == which.upper() and not a["closed"]), None)
        if said is None or not said.strip():
            raise Trouble('Give the id of the author\'s answer (see the answers command), or their words: applied %s --said "..." "what was done".' % id)
        if a and not a["delivered"]:
            raise Trouble("The author also answered %s in the app: read that first, with the answers command." % id)
        words = quoted(said)
        if a and a["reply"] != "explain":
            words += "\n\nBefore, in the app:\n\n" + in_words(a)
    else:
        a = load(project.path("answers", which + ".json")) if ID.fullmatch(which) else None
        if not a:
            raise Trouble("No answer %s." % which)
        id = a["question"]
        newest = next(b for b in everything if b["question"] == id)
        if newest["id"] != a["id"]:
            raise Trouble("The author has since answered %s again: see the answers command." % id)
        a = newest
        if a["reply"] == "explain":
            raise Trouble("They asked for an explanation: rewrite %s instead." % id)
        if a["stands"] == "changed" and not reworded and not a["closed"]:
            raise Trouble("%s was changed after they answered it. See the answers command." % id)
        words = in_words(a)
    q = project.take_out(id, "**Answer** (%s):\n\n%s\n\n**Done:** %s" % (now()[:10], words, what))
    if a:
        project.close(a["id"], "applied", what)
    say("%s closed." % id if q else "%s was already closed." % id)


def withdraw(project, id, why):
    id, why = id.upper(), " ".join(why.split())
    if not why:
        raise Trouble("Say why.")
    if any(a["question"] == id and not a["delivered"] for a in project.open_answers(readable(project))):
        raise Trouble("The author has answered %s: read that first, with the answers command." % id)
    say("%s withdrawn." % id if project.take_out(id, "**Withdrawn** (%s): %s" % (now()[:10], why)) else "%s was already closed." % id)


def reask(project, id):
    a = load(project.path("answers", id + ".json")) if ID.fullmatch(id) else None
    if not a:
        raise Trouble("No answer %s." % id)
    project.close(id, "asked-again")
    say("%s stays open, to be answered again." % a["question"])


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
            group["hooks"] = [dict({"type": "command", "command": "%s hook %s" % (shlex.quote(SELF), name)}, **more)]
            hooks.setdefault(event, []).append(group)
    if hooks:
        settings["hooks"] = hooks
    else:
        settings.pop("hooks", None)
    rule = "Bash(%s *)" % shlex.quote(ANSWERS)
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


def keep_out_of_git(path):
    """The settings have paths of this machine in them."""
    folder = os.path.dirname(os.path.dirname(path))
    git = lambda *words: subprocess.run(["git", "-C", folder] + list(words), stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        if git("check-ignore", "-q", path).returncode != 1:
            return
        exclude = os.path.join(folder, os.fsdecode(git("rev-parse", "--git-path", "info/exclude").stdout.rstrip(b"\n")))
    except OSError:
        return
    replace(exclude, ((read(exclude) or "").rstrip() + "\n**/.claude/settings.local.json\n").lstrip())
    say("Git here is told to leave out .claude/settings.local.json (in %s)." % exclude)


def install(yes, on=True, allow=False, only=None):
    import difflib
    if only:
        if not os.path.isdir(only):
            sys.exit("No folder %s." % only)
        path = os.path.join(os.path.realpath(only), ".claude", "settings.local.json")
    else:
        path = os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "settings.json")
    try:
        old = read(path)
    except Trouble as e:
        sys.exit("%s; nothing changed." % e)
    try:
        settings = json.loads(old) if old and old.strip() else {}
        new = with_hooks(settings, on, allow)
    except (ValueError, AttributeError, TypeError):
        sys.exit("%s is not laid out as expected; nothing changed." % path)
    text = json.dumps(new, ensure_ascii=False, indent=2) + "\n"
    if new == settings:
        say("%s needs no change." % path)
    else:
        say("The change to %s:\n" % path)
        say("".join(difflib.unified_diff((old or "").splitlines(True), text.splitlines(True), "now", "then")))
        if not yes:
            say("Nothing changed yet. To do it, run this again with --yes.")
            return
    if on and yes:
        source = read(os.path.abspath(__file__))
        python = "/usr/bin/python3" if os.path.exists("/usr/bin/python3") else sys.executable
        replace(SELF, "#!%s -I\n" % python + source.split("\n", 1)[1])
        os.chmod(SELF, 0o700)
        if not os.path.islink(ANSWERS):
            os.symlink(os.path.basename(SELF), ANSWERS)
        if only:
            keep_out_of_git(path)
    if new != settings:
        if old is not None:
            replace(os.path.join(HOME, "settings-before", "%s-%d.json" % (time.strftime("%Y%m%d-%H%M%S"), os.getpid())), old)
        replace(path, text)
        say("Done." + (" Running sessions join in at their next turn." if on else " Your answers are still in %s." % HOME))


USAGE = """usage: pocket-decisions [--file FILE] COMMAND
  check                             look for mistakes in the questions file
  answers                           the author's answers still to be carried out
  applied ID "what was done"        close a question after carrying out its answer
          [--reworded]              though the question was changed since
  applied Q1 --said "words" "what"  the same, when they answered in the session
  withdraw Q1 "why"                 close a question that no longer matters
  reask ID                          drop an answer that no longer fits its question"""
MORE = """
  install [--only DIR] [--allow] [--yes]
                                    add the hooks to Claude Code's settings, for all
                                    projects or that in DIR; without --yes it only
                                    shows the change. --allow also lets Claude use
                                    the commands above without asking you
  uninstall [--only DIR] [--yes]    take all of that out again
  app                               a request from the phone, on stdin"""


def main(args):
    # Whatever the locale is, they are UTF-8.
    args = [os.fsencode(a).decode("utf-8", "replace") for a in args]
    everything = os.path.basename(sys.argv[0]) != os.path.basename(ANSWERS)

    def option(name):
        if name in args and args.index(name) + 1 < len(args):
            i = args.index(name)
            value = args[i + 1]
            del args[i:i + 2]
            return value
    file = option("--file") if args[:1] == ["--file"] else None
    name = args.pop(0) if args else ""
    if everything and name == "hook" and len(args) == 1 and args[0] in HOOKS:
        return hook(args[0])
    if everything and name == "app" and not args:
        return app()
    if everything and name in ("install", "uninstall"):
        only = option("--only")
        if set(args) <= ({"--yes", "--allow"} if name == "install" else {"--yes"}):
            return install("--yes" in args, name == "install", "--allow" in args, only)
    said = option("--said") if name == "applied" else None
    reworded = name == "applied" and "--reworded" in args
    if reworded:
        args.remove("--reworded")
    todo = {"check": (check, 0), "answers": (answers, 0), "applied": (applied, 2), "withdraw": (withdraw, 2), "reask": (reask, 1)}.get(name)
    if not todo or len(args) != todo[1]:
        sys.exit(USAGE + (MORE if everything else ""))
    try:
        todo[0](find_project(file), *args, **({"said": said, "reworded": reworded} if name == "applied" else {}))
    except Trouble as e:
        sys.exit(str(e))


if __name__ == "__main__":
    main(sys.argv[1:])
