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
import contextlib
import fcntl
import hashlib
import json
import os
import pty
import re
import shlex
import shutil
import socket
import stat
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time

HOME = os.environ.get("POCKET_DECISIONS_HOME") or os.path.expanduser("~/.pocket-decisions")
SELF = os.path.join(HOME, "bin", "pocket-decisions")
ANSWERS = os.path.join(HOME, "bin", "pocket-answers")  # the same, for Claude's commands only
RELEASE = "0.4.1"  # of the app: the one in which this file changed last
SOURCE = "https://raw.githubusercontent.com/saullocastro/pocket-decisions/v%s/helper/pocket_decisions.py"
MAIN = "QUESTION_TO_AUTHOR.md"
NAME = re.compile(r"QUESTION_TO_AUTHOR(\.[\w-]+)?\.md")
ID = re.compile(r"[a-z0-9]{6,32}")
REPLIES = ("agree", "explain", "custom")
WORK = ("going on", "paused", "finished")
NOTE_LIMIT = 6000
SAID_LIMIT = 4000  # of Claude's last message, for the app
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


def short_text(text, limit):
    """Its beginning, with its lines as they are."""
    text = text.strip()
    return text if len(text) <= limit else text[:limit - 1].rstrip() + "\u2026"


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
            if questions: questions[-1].setdefault("end", n - 1)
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
    for q in questions:
        q.setdefault("end", len(lines))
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
            m = re.match(rf"{B}(?:option\s+)?([A-Z](?:\s*(?:,|and|\+)\s*[A-Z](?=\s*(?:[,+.:;(\u2013\u2014-]|and\b|because\b|$)))*){B}(?![\w'])", q["recommendation"], re.I)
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


made = False


def private():
    """Our folder, closed to others whatever the umask says. Made once at
    most: if it goes away later, the home folder did, and an empty one must
    not take its place."""
    global made
    if not made:
        os.makedirs(HOME, mode=0o700, exist_ok=True)
        made = True
    if os.stat(HOME).st_mode & 0o077:
        os.chmod(HOME, 0o700)


def make_folder(path):
    """Makes a folder and those above it, but not ours."""
    private()
    missing = []
    while not os.path.isdir(path) and os.path.realpath(path) != os.path.realpath(HOME):
        missing.append(path)
        path = os.path.dirname(path)
    for folder in reversed(missing):
        try:
            os.mkdir(folder, 0o700)
        except FileExistsError:
            pass


def replace(path, text):
    """Writes the whole file or nothing."""
    path = os.path.realpath(path)
    make_folder(os.path.dirname(path))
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
        make_folder(os.path.dirname(self.path))
        start, seen, looks = time.time(), None, 0
        while True:
            try:
                os.close(os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600))
                return self
            except FileExistsError:
                pass
            try:
                this = os.stat(self.path)
                this = (this.st_ino, this.st_mtime)
            except OSError:
                continue
            if this != seen:
                seen, looks = this, 0
            looks += 1
            if looks > 250:
                # It is held for milliseconds: this one's holder was killed.
                # Counted, as time also passes while this process is stopped.
                remove(self.path)
                continue
            if time.time() - start > 20:
                raise Trouble("another command is busy with this; try again")
            time.sleep(0.02)

    def __exit__(self, *_):
        remove(self.path)


def now(more=0):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(time.time() + more))


def clean(value):
    """For showing: bytes that weren't UTF-8, and halves of characters, become
    a mark."""
    if isinstance(value, str):
        return value.encode("utf-16-le", "surrogatepass").decode("utf-16-le", "replace")
    if isinstance(value, dict):
        return {clean(k): clean(v) for k, v in value.items()}
    return [clean(v) for v in value] if isinstance(value, (list, tuple)) else value


def say(text):
    sys.stdout.buffer.write(clean(text).encode("utf-8") + b"\n")
    sys.stdout.buffer.flush()


def heard():
    return clean(json.loads(sys.stdin.buffer.read().decode("utf-8", "replace")))


# ------------------------------------------------------- the projects' folders

def chosen():
    """The folders the author chose as projects. In all others nothing is
    said to Claude, and nothing typed."""
    return load(os.path.join(HOME, "folders.json"), [])


def unfit(folder):
    """Why this folder can't be a project, if so."""
    if not os.path.isdir(folder):
        return "There is no folder %s." % folder
    # They would take in every other project.
    if (os.path.realpath(os.path.expanduser("~")) + "/").startswith(folder.rstrip("/") + "/"):
        return "%s is no project: choose a folder inside it." % folder
    if not folder.isprintable():
        return "The folder's name has characters that can't be shown."
    return None


def choose(path, on=True):
    folder = os.path.realpath(path)
    list_path = os.path.join(HOME, "folders.json")
    if on and unfit(folder):
        raise Trouble(unfit(folder))
    with Lock(list_path):
        old = chosen()
        new = sorted(set(old) | {folder}) if on else [f for f in old if f not in (folder, path)]
        if new != old:
            save(list_path, new)
    return folder


def folder_of(path):
    """The chosen folder this one is, or is in."""
    path = os.path.realpath(path)
    return max((f for f in chosen() if (path + "/").startswith(f.rstrip("/") + "/")), key=len, default=None)


def projects_in(folder):
    """One for each questions file; without any, for the one to come."""
    try:
        names = [n for n in sorted(os.listdir(folder)) if NAME.fullmatch(n)]
    except OSError:
        names = []
    return [Project(os.path.join(folder, n)) for n in names or [MAIN]]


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
        return next((p for folder in chosen() for p in projects_in(folder) if p.key == key), None)

    def path(self, *parts):
        return os.path.join(self.dir, *parts)

    def info(self):
        return load(self.path("info.json"), {})

    def register(self, **more):
        def changed():
            info = self.info()
            new = {k: v for k, v in dict(info, file=self.file, **more).items() if v is not None}
            return new if new != info else None
        if changed():
            with Lock(self.path("info.json")):
                if changed():
                    save(self.path("info.json"), changed())

    def inside(self, path):
        """The path, if it is one to touch: a repository can bring links, and
        what they lead to is written to."""
        real = os.path.realpath(path)
        if not real.startswith(os.path.dirname(self.file).rstrip("/") + "/") or not real.endswith(".md"):
            raise Trouble("%s is a link to something that is not a .md file in the same folder" % path)
        return path

    def decided(self):
        """The closed questions; see sections()."""
        if os.path.exists(self.file) and os.path.exists(self.decided_file) and os.path.samefile(self.file, self.decided_file):
            raise Trouble("%s and %s are the same file" % (self.file, self.decided_file))
        return sections(read(self.inside(self.decided_file)) or "")

    def questions(self):
        """(head, questions, problems), with what only the past can tell. A
        question that can't be told from another is marked stuck."""
        self.text = text = read(self.inside(self.file))
        head, questions, problems = parse(text or "") if text is not None else ({}, [], [])
        self.gone = []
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
                    self.gone.append((1, '%s ("%s") disappeared: put it back, or close it with applied or withdraw' % (id, short(title, 60))))
        return head, questions, problems + self.gone

    def to_tell(self, head, problems):
        """The problems to tell Claude of. A file in an older layout is left
        alone until the author says when to convert it; but a question that
        was there and is gone always counts."""
        return problems if head.get("format") else self.gone

    def remember(self, head, questions):
        """Notes the open questions, to notice one that disappears. Not those
        of an older layout, where a settled one may just be removed."""
        if not head.get("format"):
            return
        known = load(self.path("known.json"), {})
        try:
            closed = self.decided()
        except Trouble:
            return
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
        try:
            decided = self.decided()
        except Trouble:
            decided = {}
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
            a["delivered"] = load(self.path("delivered", a["id"]))
            a["closed"] = load(self.path("closed", a["id"]))
            if not a["closed"] and a["delivered"]:
                if a["stands"] == "closed":
                    a["closed"] = {"how": "too-late", "what": "", "at": a["at"]}
                elif a["reply"] == "explain" and same and a["delivered"]["wording"] and a["delivered"]["wording"] not in [q["wording"] for q in same]:
                    a["closed"] = {"how": "explained", "what": "", "at": a["at"]}
        return sorted(newest.values(), key=lambda a: a["received"])

    def open_answers(self, questions=None):
        """Those still to be carried out."""
        return [a for a in self.answers(questions) if not a["closed"]]

    def asks(self):
        """The standard prompts the author sent, oldest first, that Claude
        hasn't received."""
        try:
            found = [load(self.path("asks", n)) for n in os.listdir(self.path("asks")) if n.endswith(".json")]
        except OSError:
            found = []
        found = [dict(a, typed=load(self.path("typed", a["id"]), {})) for a in found if a and not load(self.path("closed", a["id"]))]
        return sorted(found, key=lambda a: a["received"])

    def last_message(self):
        """The author's newest message that Claude has read."""
        newest = None
        try:
            names = os.listdir(self.path("asks"))
        except OSError:
            names = []
        for name in names:
            a = load(self.path("asks", name)) if name.endswith(".json") else None
            if a and a["kind"] == "message" and (not newest or a["received"] > newest["received"]):
                closed = load(self.path("closed", a["id"]))
                if closed and closed["how"] == "received":
                    newest = dict(a, read=closed["at"])
        return newest and {k: newest[k] for k in ("id", "note", "at", "read")}

    def close(self, id, how, what=""):
        if not load(self.path("closed", id)):
            save(self.path("closed", id), {"how": how, "what": what, "at": now()})

    def take_out(self, id, ending):
        """Moves question [id] to the decided file, with [ending] below it.
        None when that was done before."""
        with Lock(self.path("closing")):
            while True:
                text, decided_text = read(self.inside(self.file)), read(self.inside(self.decided_file))
                closed = self.decided()
                if text is None:
                    raise Trouble("There is no %s." % self.file)
                head, questions, problems = parse(text)
                if broken(problems):
                    raise Trouble("Mend %s first: %s." % (self.file, broken(problems)))
                found = [q for q in questions if q["id"] == id]
                if not found and id in closed:
                    self.remember(head, questions)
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
                    if read(self.file) != text:
                        continue  # edited just now: the second half is left, as above
                replace(self.file, (before.rstrip() + nl * 2 + after).rstrip() + nl)
                self.remember(head, [o for o in questions if o is not q])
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
    project.decided()  # says what is wrong with it
    return questions


def answers(project):
    """The answers still to be carried out, for Claude: new ones first, and no
    more than it is shown of a command's output."""
    parts, told, size = [], [], 0
    mail = [a for a in project.asks() if a["kind"] == "message"]
    if mail:
        # First, and also when the file can't be read: they don't depend on it.
        some = mail[:3]
        say("The author wrote to you in the Pocket Decisions app; the quoted lines are their own words. Act on it as if they had typed it here.\n\n"
            + "\n\n".join(quoted(a["note"]) for a in some)
            + ("\n\nThere are %d more: run this again after these." % (len(mail) - len(some)) if mail[3:] else ""))
        for a in some:  # once it is really out
            project.close(a["id"], "received")
        if mail[3:]:
            return
        size = sum(len(a["note"]) for a in some)
    questions = readable(project)
    pending = sorted(project.open_answers(questions), key=lambda a: bool(a["delivered"]))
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
        elif a["reply"] == "explain" and a["stands"] == "changed" and not a["delivered"]:
            text += ("\nThe question was reworded since; what they had read was:\n" + quoted(a["asked"]) +
                     "\nIf the new wording doesn't explain what they ask, rewrite it again. If it does, run: " + command(project.file, "reask", a["id"]))
        elif a["reply"] == "explain":
            text += "\nRewrite the question in the file, under the same number, so that it is clear without opening anything else. Don't act on it yet."
        elif a["stands"] == "changed":
            text += ("\nThe question was changed after they answered it. What they answered was:\n" + quoted(a["asked"]) +
                     "\nDon't act on it. Leave the question open and run: " + command(project.file, "reask", a["id"]) +
                     "\nOnly if the change leaves their answer beyond doubt, carry it out and add --reworded to the applied command.")
        else:
            text += "\nCarry it out, then run: " + command(project.file, "applied", a["id"], "'<what was done>'")
        if (parts or mail) and size + len(text) > 20000:
            if not parts:
                return say("\nThey also answered questions: run this again after that.")
            parts.append("There are %d more: run this again after these." % (len(pending) - len(told)))
            break
        parts.append(text)
        told.append(a["id"])
        size += len(text)
    if not parts:
        return None if mail else say("No answers to carry out.")
    if mail:
        say("")
    say("The author answered questions from %s, in the Pocket Decisions app. The quoted lines after \"Their answer\" and \"Their note\" are their own words.\n\n"
        % project.file + "\n\n".join(parts))
    for id in told:  # once it is really out
        if not load(project.path("delivered", id)):
            a = next(a for a in pending if a["id"] == id)
            save(project.path("delivered", id), {"at": now(), "wording": next((q["wording"] for q in questions if q["id"] == a["question"]), None)})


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


def background(claude):
    """Whether it is a session of Claude Code's agent view, which has no
    terminal of its own: some pane may show it, now or later."""
    while claude and claude > 1:
        words = words_of(claude)
        if "--bg-spare" in words or "--bg-pty-host" in words:
            return True
        s = stat_of(claude)
        claude = int(s[1]) if s else 0
    return False


OTHERS = "the session that asked %s, and the one here has work of its own; a session that you start or resume here is told"
SILENT = "Claude runs here, but was open before the helper was there: type any message in it, and it is told"
AGENT_VIEW = ("this session is in Claude Code's agent view (the left arrow key opens it), where a pane can show any session; mention your answers there, "
              "or start Claude again in the pane")


def notes_folder():
    """Where Claude Code keeps a note of each session, by its process."""
    return os.path.join(os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), "sessions")


def parked(claude):
    """Whether the terminal of this Claude was given to the agent view, and may
    show any session, as Claude Code notes for itself. None without a note, as
    of an older version. When it can't be read, better not to type."""
    try:
        with open(os.path.join(notes_folder(), "%d.json" % claude), encoding="utf-8") as f:
            return bool(json.load(f).get("parkedJobId"))
    except FileNotFoundError:
        return None
    except (OSError, ValueError, AttributeError):  # or it is being written
        raise Trouble("can't tell whether this session is in Claude Code's agent view; mention your answers there")


def unheard():
    """The folders of the sessions in a terminal of this machine that Claude
    Code notes for itself, but of which no hook told anything: they were
    there before the helper, and nothing happened in them since."""
    folder = notes_folder()
    known = [(s.get("pid"), s.get("pid_start")) for s in everyone() if s.get("host") == socket.gethostname()]
    found = []
    try:
        names = sorted(os.listdir(folder))
    except OSError:
        return found
    for name in names:
        if not re.fullmatch(r"[0-9]+\.json", name):
            continue
        try:
            with open(os.path.join(folder, name), encoding="utf-8") as f:
                note = json.load(f)
            pid, start, path = int(name[:-5]), note.get("procStart"), note.get("cwd")
            # In a home that machines share, it may be of another one.
            if (start and process_start(pid) == str(start) and (pid, str(start)) not in known and note.get("kind", "interactive") == "interactive"
                    and note.get("entrypoint", "cli") == "cli"  # not claude -p and the like, of which no hook tells
                    and not note.get("parkedJobId") and isinstance(path, str) and os.path.isabs(path)):
                found.append(os.path.realpath(path))
        except (OSError, ValueError, AttributeError):
            pass  # of another version, or being written
    return found


def noted(session, name):
    """What Claude Code notes of a session: "" if nothing, None if there is no
    note that can be read."""
    try:
        with open(os.path.join(notes_folder(), "%d.json" % session["pid"]), encoding="utf-8") as f:
            return json.load(f).get(name) or "" if session.get("host") == socket.gethostname() else None
    except (OSError, ValueError, AttributeError, KeyError, TypeError):
        return None


DOING = {"busy": "working", "shell": "background", "waiting": "asking", "idle": "idle"}


def doing(session):
    """What the session is doing, since when, and a mark of its last turn. Its
    hooks tell when a turn starts and ends, but not that a command or an agent
    goes on in the background after it, nor that a dialog is open: that,
    Claude Code notes for itself."""
    last = load(session_path(session["id"], ".last"), {})
    state, since = session.get("state"), session.get("since")
    if state in ("moved", "ended") or not alive(session):
        return state, since, None
    noticed, turn = DOING.get(str(noted(session, "status"))), last.get("at")
    if noticed:
        if noticed == "idle" and state == "working":
            turn = session.get("started") or since  # interrupted, or it failed: no hook tells of that
        state, at = noticed, noted(session, "statusUpdatedAt")
        if isinstance(at, (int, float)) and 0 < at < 4e12:
            since = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(at / 1000))
    elif state == "idle" and last.get("jobs"):  # an older version, or another machine
        state = "background"
    if state == "idle" and last.get("wakes"):
        state = "later"
    if state == "idle" and session.get("fresh"):
        return "opened", since, None  # it hasn't been given anything to do
    return state, since, (turn if state != "asking" else None) or since


def goes_on(session, other):
    """Whether this one goes on, in the background, with the conversation of
    another that went to the agent view."""
    if not session.get("background"):
        return False
    job, left = noted(session, "jobId"), noted(other, "parkedJobId")
    if job and left is not None:
        return job == left
    # An older version doesn't say. Not one with work of its own, then.
    return bool(session.get("forked")) or session.get("introduced") != "other"


def came_from(session):
    """The session in a terminal whose conversation this new one in the
    background goes on with, as far as can be told, and whether it is sure."""
    here = [s for s in everyone() if s["id"] != session["id"] and s.get("dir") == session["dir"] and s.get("host") == session["host"]
            and not s.get("background")]
    there, job = [s for s in here if alive(s)], noted(session, "jobId")
    if job:
        # /fork says it: that one goes on in the terminal.
        try:
            state = load(os.path.join(os.path.dirname(notes_folder()), "jobs", re.sub(r"[^\w-]", "_", str(job)), "state.json"))
        except (Trouble, OSError):
            state = None  # not ours to mend
        parent = state.get("forkParentSessionId") if isinstance(state, dict) else None
        parent = next((s for s in everyone() if s["id"] == parent), None)
        if parent:
            return parent, True
    for _ in range(10):
        left = [noted(s, "parkedJobId") for s in there] if job else []
        same = [s for s, to in zip(there, left) if to == job]
        if same or not left or None in left:
            break
        time.sleep(0.1)  # it may be about to be written
    if job and not same and None not in left:
        # /background ends the one in the terminal just before.
        gone = [s for s in here if s.get("state") == "ended" and s.get("since", "") >= now(-10)]
        if gone:
            return max(gone, key=lambda s: s["since"]), True
    # Without notes: one that isn't known to be still there, or else any.
    likely = same or [s for s in there if s.get("state") == "moved" or in_view(s)] or there
    # If one of these has work of its own, better to take it for that one: the
    # questions of another are not lost for being left alone.
    return next((s for s in likely if s.get("introduced") == "other" or s.get("file")), likely[0] if likely else {}), bool(same) or left in ([], [None]) and len(there) == 1


def in_view(session):
    """Whether it is known to be in the agent view."""
    try:
        return session.get("host") == socket.gethostname() and bool(session.get("pid")) and bool(parked(session["pid"]))
    except Trouble:
        return False


def everyone():
    """What is known of all sessions."""
    folder = os.path.join(HOME, "sessions")
    names = sorted(os.listdir(folder)) if os.path.isdir(folder) else []
    return [s for s in (load(os.path.join(folder, n)) for n in names if n.endswith(".json")) if s and s.get("dir")]


def same_process(a, b):
    return bool(a.get("pid")) and all(a.get(k) == b.get(k) for k in ("host", "pid", "pid_start"))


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
            new.update(id=data["session_id"], dir=root, host=socket.gethostname(), pid=pid, pid_start=process_start(pid),
                       background=background(pid))
            if "file" not in new:
                # After /clear it is a new session, at the same work.
                before = [s for s in everyone() if same_process(s, new) and s["dir"] == root and s.get("file")]
                if before:
                    new["file"] = max(before, key=lambda s: s.get("since", ""))["file"]
            new.setdefault("state", "working")
        if (new.get("state"), new.get("pid")) != (old.get("state"), old.get("pid")):
            new["since"] = now()
        if new != old:
            save(path, new)
    return new


def claim(session, project, starting=False, writing=False):
    """Whether the project is the session's to look after: it is unless
    another one does. One that went to the agent view, or is idle there,
    leaves it to the session that goes on with its conversation in the
    background, or to one that is just starting. Not to any other in the
    folder: that has work of its own, and never asked these questions. Nor
    does such a one inherit them from a session that has ended, which may be
    resumed in a moment, unless it writes the file itself."""
    if project.info().get("owner") == session["id"]:
        return True
    with Lock(project.path("owner")):
        other = load(session_path(project.info().get("owner") or "")) or {}
        if same_process(other, session):
            pass
        elif alive(other) and file_of(other) == project.file:
            left = other.get("state") == "moved" or in_view(other)
            makes_way = other.get("background") and not session.get("background") and other.get("state") != "working"
            if not (left and (starting or goes_on(session, other)) or makes_way and starting):
                return False
        elif session.get("introduced") == "other" and not (starting or writing) and os.path.lexists(project.file):
            return False
        project.register(owner=session["id"])
    return True


def file_of(session):
    """Its questions file: the one it wrote, or else the folder's main one."""
    folder, file = folder_of(session["dir"]), session.get("file")
    if file and folder in (None, os.path.dirname(file)):
        return file
    return os.path.join(folder or os.path.realpath(session["dir"]), MAIN)


def own_project(session, starting=False):
    if not folder_of(session["dir"]):
        return None
    project = Project(file_of(session))
    return project if claim(session, project, starting) else None


# ------------------------------------------------------------------- hooks

ABOUT = """%(first)sQuestions for the author of this project go in %(file)s, which they read and answer on their phone. Ask there whatever needs their decision, one decision per question, and go on with what doesn't depend on it. When you end a turn, let 'now:' and 'work:' in its top part say how things stand: the author goes by them, and by your last message, to tell you how to go on. The layout:

---
format: 1
project: <name>
now: <what you are doing, in one line; keep it up to date>
work: going on | paused | finished
---

## Q1: <a question that makes sense on its own in a list>

- Needed: blocking | soon | whenever
- Meanwhile: <optional: what happens until the answer comes>

<What they need to know to decide, without opening anything else. No secrets.>

- A: <option, with its consequence>
- B: <option, with its consequence>

Recommendation: A, because <reason>

Leave out the options for an open question; the recommendation is always there. The author answers, and may write to you, in the Pocket Decisions app, which then types a line into this session for them, asking you to read that with:
%(command)s answers

 Numbers are never used again: look in %(decided)s too. Never remove a question by hand. When it is settled, run one of:
%(command)s applied <answer id> '<what was done>'
%(command)s applied Q1 --said '<the author's words, if they answered you here>' '<what was done>'
%(command)s withdraw Q1 '<why it no longer matters>'"""


OTHER = """Another session in this folder keeps %s: leave that file to it, and use one of your own, with a short word for what you work on in place of <topic>, also as 'topic:' in its top part.

"""


def context(event, text):
    if text:
        say(json.dumps({"hookSpecificOutput": {"hookEventName": event, "additionalContext": clean(text)}}))


def complaint(project, problems):
    lines = ["%s has %d problem%s to fix:" % (project.file, len(problems), "" if len(problems) == 1 else "s")]
    lines += ["- line %d: %s" % p for p in problems[:20]]
    return "\n".join(lines)


OLDER = """The file there now is in an older layout. Leave it as it is, and add to it in its own way, until the author asks you to convert it.

"""


def older(file):
    try:
        text = read(file)
        return bool((text or "").strip()) and not parse(text)[0].get("format")
    except (Trouble, OSError):
        return False


def told_of(project):
    """What a session was introduced to: another file asks for it again."""
    return project.file if project else "other"


def introduction(session, project, converting=False):
    """The layout and the commands."""
    file = project.file if project else os.path.join(os.path.dirname(file_of(session)), "QUESTION_TO_AUTHOR.<topic>.md")
    return ABOUT % {"first": OTHER % file_of(session) if not project else OLDER if not converting and older(file) else "", "file": file, "command": command(file),
                    "decided": os.path.basename(file).replace("QUESTION_TO_AUTHOR", "QUESTIONS_DECIDED")}


def moved(session):
    """This one, in the background, goes on with a conversation from a
    terminal, which from now on may show any other. Which of the terminals in
    this folder it was isn't said: any that isn't known to be elsewhere."""
    for s in everyone():
        if s["id"] != session["id"] and s.get("dir") == session["dir"] and s.get("host") == session["host"] and not s.get("background") and alive(s):
            try:
                still_there = parked(s["pid"]) is False
            except Trouble:
                still_there = False
            if not still_there:
                update_session({"session_id": s["id"]}, state="moved")


def forget():
    """The sessions of over a month ago."""
    folder = os.path.join(HOME, "sessions")
    for name in os.listdir(folder):
        path = os.path.join(folder, name)
        try:
            if time.time() - os.stat(path).st_mtime > 30 * 86400 and not alive(load(os.path.splitext(path)[0] + ".json")):
                remove(path)
        except OSError:
            pass


def on_start(data):
    source = data.get("source")
    claude = claude_process()
    if background(claude) and source != "fork":
        return  # may be one that is kept ready, with nothing to do yet
    # Compacting may happen in the middle of a turn.
    before = load(session_path(data["session_id"])) or {}
    # What has work of its own is not to be taken for a new one meanwhile.
    session = update_session(data, introduced=before.get("introduced") == "other" and "other", **({} if source == "compact" else {"state": "idle"}),
                             **({"fresh": True} if source in ("startup", "clear") else {}),
                             **({"forked": True} if source == "fork" else {}))
    if source == "fork" and not before:
        # After /branch it is a new session, with the work of the one before.
        before = max((s for s in everyone() if s["id"] != session["id"] and same_process(s, session)), key=lambda s: s.get("since", ""), default={})
    if session.get("background"):
        moved(session)
        if source == "fork" and not before:
            before, sure = came_from(session)
            if before.get("file"):
                if sure:
                    session = update_session(data, file=before["file"])
                else:  # work of its own in any case, but not known to be with that file
                    before = dict(before, introduced="other")
    forget()
    if not folder_of(session["dir"]):
        if session.get("introduced"):
            update_session(data, introduced=False)  # to be told, should it be chosen again
        return
    project = own_project(dict(session, introduced=before.get("introduced")), starting=source not in ("compact", "fork"))
    texts = [introduction(session, project)]
    waiting = project.open_answers() if project else []
    if source in ("startup", "clear"):
        for a in waiting + (project.asks() if project else []):  # it knows nothing of what an earlier one was told
            remove(project.path("typed", a["id"]))
            remove(project.path("delivered", a["id"]))
    elif any(a["delivered"] for a in waiting):
        texts.append("Some answers you have read are not carried out yet. To see them again: " + command(project.file, "answers"))
    folder = os.path.dirname(file_of(session))
    cared_for = [file_of(s) for s in everyone() if alive(s)]
    left = [n for n in sorted(os.listdir(folder)) if NAME.fullmatch(n) and os.path.join(folder, n) not in cared_for]
    if left:
        texts.append("No session looks after %s in %s now. If you go on with that work, edit that file: it is then yours." % (", ".join(left), folder))
    context("SessionStart", "\n\n".join(texts))
    update_session(data, introduced=told_of(project))


LINE = "I answered %s in Pocket Decisions: read my answers and carry them out."
# What the author can send from the app: a title, the line that is typed, and
# what Claude is told with it, after the layout.
PROMPTS = {
    "start": ("Set up the questions file",
              "Set up the questions file for Pocket Decisions, with everything you need me to decide.",
              "Go through what you know of this project. Write each decision that is the author's to make as a question of its own in %(file)s, with your recommendation; "
              "leave out what you can settle yourself. If there is nothing to ask, write only the top part."),
    "convert": ("Convert the questions file",
                "Convert the questions file to the Pocket Decisions layout, and keep every open question.",
                "Convert %(file)s. Keep the meaning of every open question, and its number if it has one; split those that ask more than one thing; add what the author needs to know "
                "to decide without opening anything else, and your recommendation. Move the settled ones, with their answers, to %(decided)s, each under '## Q<number>: <title>'."),
    "mend": ("Mend the questions file",
             "Mend the questions file for Pocket Decisions.",
             "Mend what the check command reports in %(file)s, without changing what is asked."),
    "update": ("Bring the questions up to date",
               "Bring the questions file for Pocket Decisions up to date.",
               "Go through %(file)s: add every decision you now need from the author, correct what has changed since, close what is settled, and renew the 'now:' line."),
}
# A message of the author's own is read with the answers command, as answers are.
MESSAGE = "I wrote to you in Pocket Decisions: read my message and act on it."
LINES = dict({kind: v[1] for kind, v in PROMPTS.items()}, message=MESSAGE)
CHECK = " Then run this, and mend what it reports: "


def prompt_text(kind, file):
    text = PROMPTS[kind][2] % {"file": file, "decided": os.path.basename(file).replace("QUESTION_TO_AUTHOR", "QUESTIONS_DECIDED")}
    # The check would ask for the new layout.
    return text if kind in ("start", "update") and older(file) else text + CHECK + command(file, "check")


def ours(text):
    """Whether this line, without spaces, is one that is typed here."""
    return (text in [squeezed(v) for v in LINES.values()]
            or bool(re.fullmatch("Q[Q0-9,and]+".join(re.escape(squeezed(part)) for part in LINE.split("%s")), text)))


def astray(line, session):
    """Projects for whose own session this line was typed a moment ago, but it
    came out in [session]: the pane showed another than was thought. Nothing
    more is typed there."""
    found = []
    for project in [p for folder in chosen() for p in projects_in(folder)]:
        # Without a look at the questions: one odd file must not stop this.
        try:
            notes = [load(project.path("typed", n), {}) for n in os.listdir(project.path("typed"))]
        except (Trouble, OSError):
            continue
        if any(squeezed(t.get("line") or "") == line and time.time() - (t.get("at") or 0) < 60 for t in notes):
            found.append((project, project.info().get("owner")))
    if any(owner == session["id"] for _, owner in found):
        return False
    for project, owner in found:
        project.register(trouble=AGENT_VIEW)
        if owner and os.path.exists(session_path(owner)):
            update_session({"session_id": owner}, state="moved")
    return bool(found)


def on_prompt(data):
    before = load(session_path(data["session_id"])) or {}
    session = update_session(data, state="working", fresh=False, started=now())
    # One that seemed to have moved, but is used again.
    project = own_project(session, starting=before.get("state") == "moved")
    typed = squeezed(str(data.get("prompt", "")))
    kind = next((k for k in LINES if squeezed(LINES[k]) == typed), None)
    texts = []
    if folder_of(session["dir"]) and (kind in PROMPTS or session.get("introduced") != told_of(project)):
        texts.append(introduction(session, project, kind in ("convert", "mend")))
    if ours(typed):
        asks = [a for a in project.asks() if a["kind"] == kind] if project else []
        if astray(typed, session) or not project or not (asks if kind else project.open_answers()):
            # The last guard against telling the wrong session.
            say(json.dumps({"decision": "block", "reason": "Pocket Decisions typed this, but it is not for this session. Please delete it from the prompt."}))
            update_session(data, state="idle")
            return
        for a in asks if kind in PROMPTS else []:
            project.close(a["id"], "received")
        texts.append(prompt_text(kind, project.file) if kind in PROMPTS
                     else "To read %s: " % ("it" if kind else "them") + command(project.file, "answers"))
    context("UserPromptSubmit", "\n\n".join(texts))
    if texts:
        update_session(data, introduced=told_of(project))


def on_edit(data):
    path = (data.get("tool_input") or {}).get("file_path") or ""
    if not NAME.fullmatch(os.path.basename(path)):
        return
    project = Project(path)
    session = update_session(data)
    if os.path.dirname(project.file) != folder_of(session["dir"]):
        return
    texts = []
    if claim(session, project, writing=True):
        update_session(data, file=project.file, introduced=session.get("introduced") and project.file)
    else:
        texts.append("Another session looks after %s, and only that one is told of the answers. Unless the author asked you to edit it, "
                     "undo that and use a file of your own, QUESTION_TO_AUTHOR.<topic>.md." % project.file)
    head, questions, problems = project.questions()
    problems = project.to_tell(head, problems)
    if problems:
        texts.append(complaint(project, problems))
    context("PostToolUse", "\n\n".join(texts))
    project.remember(head, questions)


def on_stop(data):
    session = update_session(data, fresh=False)  # with an accepted plan it starts without a prompt
    said = data.get("last_assistant_message")
    # Only of the projects: the others are none of the author's app's business.
    said = said if isinstance(said, str) and folder_of(session["dir"]) else ""
    jobs, wakes = (len(v) if isinstance(v, list) else 0 for v in (data.get("background_tasks"), data.get("session_crons")))
    save(session_path(data["session_id"], ".last"), {"text": short_text(said, SAID_LIMIT), "at": now(), "jobs": jobs, "wakes": wakes})
    goes_on = False
    try:
        goes_on = has_to_mend(session, data)
    finally:  # whatever the file is like, the turn is over
        if not goes_on:
            update_session(data, state="idle")


def has_to_mend(session, data):
    """Whether Claude goes on, as its questions file has mistakes to mend."""
    project = own_project(session)
    if not project or data.get("stop_hook_active"):
        return False
    head, questions, problems = project.questions()
    project.remember(head, questions)
    problems = project.to_tell(head, problems)
    # Once for each state of the file, not after every turn.
    mark = hashlib.sha256(json.dumps(problems).encode()).hexdigest()
    if not problems or project.info().get("told") == mark:
        return False
    project.register(told=mark)
    text = [complaint(project, problems)] + ([] if session.get("introduced") == told_of(project) else [introduction(session, project)])
    say(json.dumps({"decision": "block", "reason": clean("\n\n".join(text))}))
    update_session(data, introduced=told_of(project))
    return True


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
        if background(claude):
            raise Trouble(AGENT_VIEW)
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

    def action(self, *words, to=None):
        r = subprocess.run([self.zellij] + (to or self.to) + ["action"] + list(words), env=self.env, stdin=subprocess.DEVNULL,
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=5)
        if r.returncode:
            raise Trouble("zellij %s: %s" % (words[0], short(r.stderr.decode("utf-8", "replace"), 200)))
        return r.stdout.decode("utf-8", "replace")

    def screen(self):
        return self.action("dump-screen", "--ansi", "--pane-id", self.id)

    def at_rest(self):
        """Whether Claude Code notes for itself that it waits at its prompt:
        not working, and no dialog is open."""
        me = {"pid": self.claude, "host": socket.gethostname()}
        return self.in_front() and noted(me, "status") in ("idle", "shell")

    def prompt(self):
        screen = self.screen()
        text, self.cut = prompt(screen) if self.in_front() else None, False
        if text is None and self.at_rest():
            text = beginning(screen)
            self.cut = text is not None
        # After the look at the screen: the view may open during it.
        if parked(self.claude):
            raise Trouble(AGENT_VIEW)
        return text

    def paste(self, text):
        self.action("paste", "--pane-id", self.id, text)

    def only(self, text):
        """Waits until [text], and nothing else, is at the prompt."""
        for _ in range(20):
            at = self.prompt()
            if at == squeezed(text) or self.cut and at and squeezed(text).startswith(at):
                return
            time.sleep(0.15)
        raise Trouble("typed into the session, but something else is at the prompt too; Enter not pressed")

    def enter(self):
        self.action("send-keys", "--pane-id", self.id, "Enter")

    def hidden(self):
        """Whether the prompt can't be seen, or hardly, only because of how the
        session was left: zellij keeps the size of the last terminal it was
        shown in, as of a phone with its keyboard open, and where it was
        scrolled to. Not when it is shown somewhere now."""
        try:
            if not self.at_rest() or self.clients():
                return False
            screen = self.screen()
        except (Trouble, OSError, subprocess.SubprocessError):
            return False  # nothing that is needed otherwise
        text = prompt(screen)
        return text is None or not text and len(screen.splitlines()) < 14

    def clients(self):
        return self.action("list-clients").splitlines()[1:]

    def name(self):
        """What the session is called now: a client can only attach by that.
        The environment has the name it began with, which another may have
        by now, so it is the one that has the same panes."""
        if self.to:
            return self.to[1]
        said = subprocess.run([self.zellij, "list-sessions", "--no-formatting"], env=self.env, stdin=subprocess.DEVNULL,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, timeout=5).stdout.decode("utf-8", "replace")
        look, found = ["list-panes", "--all", "--json"], []
        for name in re.findall(r"(?m)^(.+) \[Created [^]]*\] ?(?:\(current\))?$", said):
            try:
                if self.action(*look, to=["--session", name]) == self.action(*look):
                    found.append(name)
            except (Trouble, subprocess.TimeoutExpired):
                pass
        if len(found) != 1:
            raise Trouble("can't tell the name of this zellij session")
        return found[0]

    @contextlib.contextmanager
    def shown(self):
        """Shows the session, meanwhile, in a higher terminal that nobody
        sees, scrolled down. Without it, if that doesn't work."""
        client = ours = None
        try:
            try:
                client, ours = self.attach()
                for turn in range(20):
                    time.sleep(0.15)
                    if client.poll() is not None or prompt(self.screen()) is not None:
                        break
                    if turn == 6:
                        if not self.clients():
                            break  # it is in another one, whatever the name said
                        self.action("scroll-to-bottom", "--pane-id", self.id)
            except (Trouble, OSError, ValueError, subprocess.SubprocessError) as e:
                log("view", e)
            yield
        finally:
            if client:
                client.terminate()
                try:
                    client.wait(3)
                except subprocess.TimeoutExpired:
                    client.kill()
                    client.wait()
                os.close(ours)

    def attach(self):
        """Such a terminal with the session in it: the process, and the end
        of the terminal to close after it."""
        name = self.name()
        try:
            # As wide as it is: else its text would be wrapped anew.
            columns = max(p["pane_x"] + p["pane_columns"] for p in json.loads(self.action("list-panes", "--all", "--json")))
        except (Trouble, ValueError, KeyError, TypeError):
            columns = 100
        inside = ("ZELLIJ", "ZELLIJ_PANE_ID", "ZELLIJ_SESSION_NAME", "ZELLIJ_SESSION_ID")
        env = dict({k: v for k, v in self.env.items() if k not in inside}, TERM="xterm-256color")
        ours, its = pty.openpty()
        try:
            fcntl.ioctl(its, termios.TIOCSWINSZ, struct.pack("HHHH", 50, max(columns, 40), 0, 0))
            # Zellij can be set to end the session with a client that is
            # stopped: never this one.
            client = subprocess.Popen([self.zellij, "attach", name, "options", "--on-force-close", "detach"],
                                      env=env, stdin=its, stdout=its, stderr=its, start_new_session=True)
        except BaseException:
            os.close(ours)
            raise
        finally:
            os.close(its)

        def drain():  # or it would come to a halt
            try:
                while os.read(ours, 65536):
                    pass
            except OSError:
                pass
        threading.Thread(target=drain, daemon=True).start()
        return client, ours

    def tab(self):
        for pane in json.loads(self.action("list-panes", "--tab", "--json")):
            if not pane.get("is_plugin") and str(pane.get("id")) == self.id:
                return pane.get("tab_name")


def squeezed(text):
    return "".join(text.split())


def plain(screen):
    """The lines of [screen], without what is faint, which is a suggestion."""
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
    return lines


def ruled(lines):
    # With more text than fits, the upper one says so: "--- 3 more ---".
    return [i for i, line in enumerate(lines) if re.match(r"\u2500{3}.*\u2500$", line)]


# Said around the prompt while it works, or by the agent view's, for new tasks.
BUSY = r"esc to i|enter to \w|ctrl\+x to"


def beginning(screen):
    """What can be seen of the prompt in a pane so low that its end is cut
    off; None if nothing. Not enough to tell that Claude waits there."""
    lines = plain(screen)
    top = (ruled(lines) or [len(lines)])[-1]
    if not "".join(lines[top + 1:top + 2]).startswith("\u276f") or re.search(BUSY, " ".join(lines[max(top - 2, 0):top])):
        return None
    return squeezed("".join(lines[top + 1:])[1:])


def prompt(screen):
    """What is written at Claude Code's prompt, without spaces (it wraps at the
    edge); None when it isn't waiting there, as while it works or shows a
    dialog. The prompt is what is between the last two ruled lines."""
    lines = plain(screen)
    rules = ruled(lines)
    if len(rules) < 2:
        return None
    top, bottom = rules[-2:]
    around = " ".join(lines[max(top - 2, 0):top] + lines[bottom:])
    if not lines[top + 1].startswith("\u276f") or re.search(BUSY, around):
        return None
    return squeezed("".join(lines[top + 1:bottom])[1:])


def patience():
    return float(os.environ.get("POCKET_DECISIONS_AGAIN") or 60)


def untold(project):
    """The prompts and answers Claude should be told of now. One it was told
    of and hasn't read is due again after a while."""
    asks = project.asks()
    try:
        waiting = [a for a in project.open_answers() if not a["delivered"]]
    except (Trouble, OSError):
        if not asks:
            raise
        waiting = []  # the file can't be read; these don't depend on it
    return [a for a in asks + waiting
            if (not a["typed"].get("sent") or time.time() - a["typed"]["sent"] > patience())]


def announce(project, pane, new):
    """Has Claude read what is new, by typing a line into its session: only
    at an empty prompt, not after a draft, nor into a dialog, where Enter would
    say yes to something. Returns what it waits for, if anything."""
    at = pane.prompt()
    if at is None:
        if pane.at_rest():
            return "Claude is idle, but its prompt can't be seen: " + (
                "the session is open somewhere, scrolled up or with only a few lines; scroll down there, or close the keyboard" if pane.clients()
                else "its pane is too low, or not in the tab in front; open the session")
        return "Claude doesn't show an empty prompt; it may be asking something"
    line = next((a["typed"]["line"] for a in new if a["typed"].get("line") and squeezed(a["typed"]["line"]) == at), None)
    if line:  # typed before, but not sent
        new = [a for a in new if a["typed"].get("line") == line]
    elif ours(at):  # about something that was taken back, or that a newer one has replaced
        kind = next((k for k in LINES if squeezed(LINES[k]) == at), None)
        new, line = [a for a in new if a.get("kind") == kind], LINES.get(kind, at)
    if at and not (line and new):
        return "something is written at Claude's prompt"
    new = [a for a in new if a["typed"].get("tries", 0) < 3]
    if not new:
        raise Trouble("Claude was told three times and hasn't reacted; have a look at the session")

    def note(**more):
        for a in new:
            a["typed"] = dict(a["typed"], line=line, **more)
            save(project.path("typed", a["id"]), a["typed"])
    if not line:
        # Typed, but it didn't show: Claude, or the machine, may hang.
        if any(time.time() - (a["typed"].get("pasted") or 0) < patience() for a in new):
            return "what was typed doesn't show in the session"
        new = [a for a in new if a["typed"].get("pastes", 0) < 3]
        if not new:
            raise Trouble("typed three times, but it doesn't show in the session; have a look at it")
        if new[0].get("kind"):
            new = [a for a in new if a.get("kind") == new[0]["kind"]]
            line = LINES[new[0]["kind"]]
        else:
            names = [a["question"] for a in new]
            line = LINE % (", ".join(names[:-1]) + (" and " if names[:-1] else "") + names[-1])
        # First, to know it for ours whatever happens.
        note(sent=None, pasted=time.time(), pastes=max(a["typed"].get("pastes", 0) for a in new) + 1)
        pane.paste(line)
    note(at=time.time())  # for the session that gets it, if it is another
    pane.only(line)
    pane.enter()  # at once: nothing slow in between
    note(sent=time.time(), tries=max(a["typed"].get("tries", 0) for a in new) + 1)


def version():
    """Tells this helper from another one, whatever Python runs it."""
    return hashlib.sha256((read(os.path.abspath(__file__)) or "").split("\n", 1)[-1].encode("utf-8", "surrogateescape")).hexdigest()[:12]


def take_over(program):
    """What types into the sessions that are open may still be of an older
    helper, as it was when their last turn ended: that one doesn't know of
    what is new here. Has [program], this helper, take its place, and that of
    one that is gone."""
    for s in everyone():
        try:
            sign = read(session_path(s["id"], ".watcher")) if s.get("host") == socket.gethostname() and alive(s) else None
            if not sign or sign.split()[2:] == [version()] and "wait" in words_of(int(sign.split()[0])):
                continue
            env = {k: v for k, v in os.environ.items() if k != "CLAUDE_CODE_ENTRYPOINT"}
            env.update(w.split("=", 1) for w in words_of(s["pid"], "environ") if w.startswith("CLAUDE_CONFIG_DIR="))
            p = subprocess.Popen([sys.executable, "-I", program, "hook", "wait"], env=env, cwd="/", stdin=subprocess.PIPE,
                                 stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, start_new_session=True)
            with p.stdin:
                # For it, so that the next overview doesn't start another one meanwhile.
                replace(session_path(s["id"], ".watcher"), "%d %s %s" % (p.pid, now(), version()))
                p.stdin.write(json.dumps({"session_id": s["id"], "claude": s["pid"]}).encode())
        except (Trouble, OSError, ValueError) as e:
            log("wait", e)


@contextlib.contextmanager
def alone(path):
    """Whether no other process has this open now: one that takes over begins
    while the one before may still be typing."""
    with open(path, "a") as f:
        try:
            fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
            free = True
        except BlockingIOError:
            free = False
        except OSError:
            free = True  # there are no locks on this file system
        yield free


def on_wait(data):
    """Runs in the background from the end of a turn (or the start of the
    session), and tells Claude of new answers when it is idle."""
    claude = data.get("claude") or claude_process()
    # In a file of its own: the stop hook, running at the same moment, writes
    # the session's.
    mine = session_path(data["session_id"], ".watcher")
    me = "%d %s %s" % (os.getpid(), now(), version())
    replace(mine, me)
    pause = float(os.environ.get("POCKET_DECISIONS_PAUSE") or 5)
    before, still, sign, waiting, seen, showed = None, 0, 0, None, time.time(), 0
    while True:
        time.sleep(pause)
        project = None
        # Nothing that passes, such as a home folder that is away for a
        # moment, may end this: nobody would notice.
        try:
            if not claude or not process_start(claude) or read(mine) not in (me, None):
                return  # Claude is gone, or a later turn's took over
            session = load(session_path(data["session_id"])) or {}
            if session.get("pid") != claude or not alive(session):
                if session.get("pid") == claude or time.time() - seen > 2 * patience():
                    return
                continue  # the start hook may still be busy, or the folder away
            seen = time.time()
            if time.time() - sign > patience():
                sign = time.time()
                if read(mine) is None:
                    replace(mine, me)
                os.utime(mine)
                where(data["session_id"], claude)
            if session.get("state") != "moved" and in_view(session):
                session = update_session({"session_id": data["session_id"]}, state="moved")
            if session.get("state") == "moved":
                continue  # the one in the background goes on with it
            project = own_project(session)
            new = untold(project) if project else []
            if not new:
                before = waiting = None
                if project and not project.asks() and not any(not a["delivered"] for a in project.open_answers()):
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
            with alone(session_path(data["session_id"], ".typing")) as free:
                if not free:
                    continue
                hidden = pane.hidden()
                look = hidden and time.time() - showed > 10 * patience()
                # Not soon again if it doesn't help, as in a split.
                showed = (time.time() if look else showed) if hidden else 0
                with pane.shown() if look else contextlib.suppress():
                    # What was to be told may be told or taken back by now.
                    new = untold(project) if read(mine) in (me, None) else []
                    reason = announce(project, pane, new) if new else None
            if not reason:
                waiting = None
                project.register(trouble=None)
            elif not waiting:
                waiting = time.time()
            elif time.time() - waiting > patience():
                project.register(trouble="waiting: " + reason)
        except Exception as e:  # it may work the next time
            try:
                if project and project.info().get("trouble") != str(e):
                    project.register(trouble=str(e))
                    log("wait", e)
            except Exception:
                pass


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


def watched(session):
    """Whether what types into the session gave a sign of life lately."""
    for ending in (".watcher", ".json"):  # none yet: it has just started
        try:
            return time.time() - os.stat(session_path(session["id"], ending)).st_mtime < 3 * max(patience(), 1)
        except OSError:
            pass
    return False


def summary(folder, project, sessions, silent=False):
    info, exists = project.info(), os.path.lexists(project.file)
    there = [s for s in sessions if alive(s)]
    # Those that are told of answers: see claim().
    owner = [s for s in there if s["id"] == info.get("owner")]
    running = [s for s in owner or there if s.get("state") != "moved" and (owner or s.get("introduced") != "other" or not exists)]
    result = {"key": project.key, "folder": folder, "file": project.file, "name": os.path.basename(folder), "status": "missing", "prompt": "start",
              "questions": [], "recent": [], "problems": [], "asks": [], "message": None, "work": None, "trouble": None, "session": None, "silent": silent and not running}

    def in_the_way():
        if not running:
            return (AGENT_VIEW if any(s.get("state") == "moved" for s in there)
                    else OTHERS % ("looks after another file now" if alive(load(session_path(info.get("owner") or ""))) else "isn't running") if there
                    else SILENT if silent else "no session is running here; the next one is told")
        return info.get("trouble") or (None if watched(s) else "nothing types into this session at the moment; that starts again after its next turn")
    if sessions:
        s = max(running or there or sessions, key=lambda s: (s["id"] == info.get("owner"), s.get("since", "")))
        place, last = load(session_path(s["id"], ".where"), {}), load(session_path(s["id"], ".last"), {})
        state, since, turn = doing(s)
        result["session"] = {"host": s.get("host"), "dir": s.get("dir"), "zellij": place.get("zellij"), "tab": place.get("tab"),
                             "running": alive(s), "state": state, "since": since, "turn": turn, "asks": state == "asking" and short(str(noted(s, "waitingFor") or ""), 80) or None,
                             # Not as if it were of a turn that ended without one.
                             "last": {k: last.get(k) for k in ("text", "at")} if last.get("text") and (state != "idle" or turn == last.get("at")) else None}
    try:
        # First what doesn't depend on the questions file.
        result["asks"] = [{"id": a["id"], "kind": a["kind"], "note": a.get("note"), "at": a["at"], "typed": bool(a["typed"].get("sent"))} for a in project.asks()]
        result["message"] = project.last_message()
        if result["asks"]:
            result["trouble"] = in_the_way()
        head, questions, problems = project.questions()
        result.update(name=head.get("project") or result["name"], topic=head.get("topic"), now=head.get("now"), work=head.get("work", "").lower() if head.get("work", "").lower() in WORK else None,
                      changed=int(os.stat(project.file).st_mtime) if exists else None, problems=[m for _, m in sorted(problems)])
        everything = project.answers(questions)
        standing = {a["question"]: a for a in everything if not a["closed"]}
        for q in questions:
            a = standing.get(q["id"])
            q["answer"] = a and dict({k: a[k] for k in ("id", "reply", "note", "at", "stands")}, typed=bool(a["typed"].get("sent")), delivered=bool(a["delivered"]))
        result["questions"] = [shown(q) for q in questions]
        result["status"], result["prompt"] = (("problems", "mend") if project.gone else ("missing", "start") if not exists
                                              else ("older", "convert") if not head.get("format")
                                              else ("problems", "mend") if problems else ("ok", None))
        if any(not a["delivered"] for a in standing.values()):
            result["trouble"] = in_the_way()
        recent = [dict({k: a[k] for k in ("id", "question", "title", "reply", "note")}, **a["closed"]) for a in everything if a["closed"]]
        result["recent"] = sorted(recent, key=lambda r: r["at"])[-20:]
    except (Trouble, OSError, ValueError, KeyError) as e:
        # One odd file must not hide the other projects.
        result.update(status="problems", problems=[str(e) or type(e).__name__], prompt=None)
    if not os.path.isdir(folder):
        result.update(status="problems", problems=["the folder is not there now"], prompt=None)
    return result


def overview(_):
    take_over(os.path.abspath(__file__))
    sessions = {}
    for s in everyone():
        sessions.setdefault(file_of(s), []).append(s)
    silent = unheard()
    here = [folder_of(d) for d in silent]
    found = [summary(folder, p, sessions.get(p.file, []), folder in here) for folder in chosen() for p in projects_in(folder)]
    # Where Claude runs, but in none of the projects.
    places = {os.path.realpath(s["dir"]) for s in everyone() if alive(s)} | set(silent)
    elsewhere = sorted(d for d in places if not folder_of(d) and not unfit(d))
    return {"host": socket.gethostname(), "time": now(), "projects": found, "elsewhere": elsewhere, "can": ["message", "renew"], "release": RELEASE}


def browse(request):
    """The folders in one, to choose projects from."""
    path = request.get("path") or os.path.expanduser("~")
    if not isinstance(path, str) or not os.path.isabs(path) or "\0" in path:
        return {"error": "not a valid folder"}
    path = os.path.realpath(path)
    known, live = chosen(), [os.path.realpath(s["dir"]) for s in everyone() if alive(s)] + unheard()
    with os.scandir(path) as entries:
        found = sorted(((e.name, e.is_symlink()) for e in entries if not e.name.startswith(".") and e.name.isprintable() and (e.is_symlink() or e.is_dir(follow_symlinks=False))), key=lambda e: e[0].lower())
    # A look inside each may take long, as with the home folders of a cluster.
    folders, inside = [], len(found) <= 200
    for name, link in found[:1000]:
        full = os.path.join(path, name)
        try:
            if inside:
                full = os.path.realpath(full)
            elif link:
                parts = os.readlink(full).split("/")
                while parts[0] == ".." and parts[1:]:
                    parts = parts[1:]
                if ".." not in parts:  # behind another link it would lead elsewhere
                    full = os.path.normpath(os.path.join(path, os.readlink(full)))
        except OSError:
            continue  # just removed
        if inside and not os.path.isdir(full):
            continue
        folders.append({"name": name, "path": full, "chosen": full in known, "session": full in live,
                        "questions": inside and os.path.lexists(os.path.join(full, MAIN)),
                        "project": inside and any(os.path.exists(os.path.join(full, n)) for n in (".git", "CLAUDE.md", ".claude"))})
    return {"path": path, "parent": os.path.dirname(path) if path != "/" else None, "chosen": path in known,
            "folders": folders, "more": max(0, len(found) - 1000)}


def pick(request):
    if not isinstance(request.get("path"), str) or not os.path.isabs(request["path"]):
        return {"error": "not a valid folder"}
    return {"result": "chosen" if request["op"] == "add" else "removed", "path": choose(request["path"], request["op"] == "add")}


def prompts(_):
    """What the author can send, to show it before it is."""
    file = "<project>/" + MAIN
    return {"prompts": [{"kind": k, "title": v[0], "line": v[1], "text": prompt_text(k, file)} for k, v in PROMPTS.items()],
            "layout": ABOUT % {"first": "", "file": file, "command": command(file), "decided": "QUESTIONS_DECIDED.md"}}


def ask(request):
    project = Project.by_key(request.get("project"))
    if not project:
        return {"error": "no such project"}
    a = {k: request.get(k, "") for k in ("id", "kind", "at", "note")}
    if not all(isinstance(v, str) for v in a.values()) or not ID.fullmatch(a["id"]) or a["kind"] not in LINES:
        return {"error": "not a valid prompt"}
    a["note"] = a["note"].strip()
    if (a["kind"] == "message") != bool(a["note"]):
        return {"error": "not a valid message"}
    if len(a["note"]) > NOTE_LIMIT:
        return {"error": "the message is longer than %d characters" % NOTE_LIMIT}
    path = project.path("asks", a["id"] + ".json")
    if not load(path):
        save(path, dict(a, received=time.time()))
    return {"result": "stored"}


def cancel(request):
    """Takes back a prompt or message that Claude hasn't received. Says what
    became of it, also when asked again: the first reply may have got lost."""
    project, id = Project.by_key(request.get("project")), request.get("id")
    if not project:
        return {"error": "no such project"}
    if not isinstance(id, str) or not ID.fullmatch(id) or load(project.path("answers", id + ".json")):
        return {"error": "not a valid prompt"}
    # Also one that isn't here: it may still be on its way.
    project.close(id, "cancelled")
    return {"result": (load(project.path("closed", id)) or {}).get("how")}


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
    _, questions, problems = project.questions()
    q = next((q for q in questions if q["id"] == a["question"]), None)
    if q is None:
        if a["question"] in project.decided():
            return {"result": "closed"}
        return {"error": "%s is not in the questions file at this moment; try again later" % a["question"]}
    if q.get("stuck"):
        return {"error": "%s can't be answered yet: %s. Claude is asked to mend that." % (q["id"], q["stuck"])}
    if a["reply"] == "agree" and not q["recommendation"]:
        return {"error": "%s has no recommendation to agree with" % q["id"]}
    if q["wording"] != a["wording"]:
        return {"result": "changed", "question": shown(q)}
    # With what was asked: the file may say something else by the time Claude
    # reads the answer.
    save(path, dict(a, title=q["title"], recommendation=q["recommendation"], asked=block_of(project.text, q), received=time.time()))
    return {"result": "stored"}


def clear_away(folder, names):
    """What a renewal left there that was killed."""
    for name in os.listdir(folder) if os.path.isdir(folder) else []:
        old = os.path.join(folder, name)
        try:
            if re.fullmatch(names, name) and time.time() - os.lstat(old).st_mtime > 3600:
                remove(old)
        except OSError:
            pass  # another one, at the same moment, is done with it


def renew(request):
    """Puts a newer helper in the place of this one: the one that was
    published with [release], and only if it is the very file the app knows of.
    So this can't be used to run anything else here. That one does the rest;
    see renewal()."""
    release, digest = request.get("release"), request.get("sha256")
    if not all(isinstance(v, str) for v in (release, digest)) or not re.fullmatch(r"\d{1,4}(\.\d{1,4}){2}", release, re.A) or not re.fullmatch(r"[0-9a-f]{64}", digest):
        return {"error": "not a valid release"}
    if [int(n) for n in release.split(".")] < [int(n) for n in RELEASE.split(".")]:
        return {"error": "the helper here is newer than the app"}
    try:
        got = subprocess.run(["curl", "-fsSL", "--proto", "=https", "--max-time", "20", "--max-filesize", str(FILE_LIMIT), SOURCE % release],
                             stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=25)
    except FileNotFoundError:
        return {"error": "there is no curl here to fetch it with"}
    except subprocess.TimeoutExpired:
        return {"error": "it could not be fetched in time"}
    if got.returncode:
        return {"error": "it could not be fetched: %s" % (short(got.stderr.decode("utf-8", "replace"), 200) or "curl failed")}
    if hashlib.sha256(got.stdout).hexdigest() != digest:
        return {"error": "what was fetched is not the helper that belongs to the app; nothing changed"}
    clear_away(HOME, r"new-\w+-\d+\.py")
    path = os.path.join(HOME, "new-%s-%d.py" % (digest[:12], os.getpid()))
    try:
        replace(path, got.stdout.decode("utf-8"))
        r = subprocess.run([sys.executable, "-I", path, "renewal"], input=json.dumps({"seen": request.get("seen")}).encode(),
                           stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=15)
        try:
            return dict(json.loads(r.stdout.decode("utf-8").strip().split("\n")[-1]))
        except (ValueError, TypeError):
            return {"error": "the new helper doesn't run here: %s" % short(r.stderr.decode("utf-8", "replace").strip().split("\n")[-1], 200)}
    except subprocess.TimeoutExpired:
        return {"error": "the new helper took too long"}
    finally:
        remove(path)


def app():
    """One request from the app on stdin, one reply on stdout. The app's SSH
    key can be limited to this command."""
    try:
        request = heard()
        reply = {"list": overview, "answer": answer, "browse": browse, "add": pick, "remove": pick, "prompts": prompts, "ask": ask, "cancel": cancel, "renew": renew}[request["op"]](request)
    except (Trouble, OSError) as e:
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
        if a["closed"]:
            if a["closed"]["how"] == "asked-again":
                raise Trouble("That answer was dropped with reask: %s is to be answered again." % id)
            return say("%s was already closed." % id)
        if a["stands"] == "changed" and not reworded:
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
    a = next((a for a in project.open_answers(readable(project)) if a["question"] == id), None)
    if a and not a["delivered"]:
        raise Trouble("The author has answered %s: read that first, with the answers command." % id)
    ending = "**Withdrawn** (%s): %s" % (now()[:10], why)
    if a and a["reply"] != "explain":
        ending = "**Answer:**\n\n%s\n\n%s" % (in_words(a), ending)
    done = project.take_out(id, ending)
    if a:
        project.close(a["id"], "withdrawn", why)
    say("%s withdrawn." % id if done else "%s was already closed." % id)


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
    ours = [(event, dict({"matcher": matcher} if matcher else {}, hooks=[dict({"type": "command", "command": "%s hook %s" % (shlex.quote(SELF), name)}, **more)]))
            for event, matcher, name, more in ENTRIES]
    there = [(event, group) for event in hooks for group in hooks[event] if any(SELF in h.get("command", "") for h in group.get("hooks", []))]
    # Already as it should be: then the author's own order stays.
    as_it_is = install and sorted(json.dumps(o, sort_keys=True) for o in there) == sorted(json.dumps(o, sort_keys=True) for o in ours)
    for event in list(hooks) if not as_it_is else []:
        for group in hooks[event]:
            group["hooks"] = [h for h in group.get("hooks", []) if SELF not in h.get("command", "")]
        hooks[event] = [g for g in hooks[event] if g["hooks"]]
        if not hooks[event]:
            del hooks[event]
    if install and not as_it_is:
        for event, group in ours:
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


def zellij_fits():
    """Whether answers can be typed here, for whoever installs this."""
    try:
        said = [subprocess.run(["zellij", "action", a, "--help"], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, stdin=subprocess.DEVNULL, timeout=5).stdout
                for a in ("dump-screen", "paste", "send-keys", "list-panes")]
    except (OSError, subprocess.SubprocessError):
        return "There is no zellij here: answers will wait until you mention them in the session."
    if all(b"--pane-id" in s for s in said[:3]) and b"--json" in said[3]:
        return "The zellij here has what is needed."
    return "The zellij here is too old to type into a session: answers will wait until you mention them there. 0.46 has what is needed."


def laid_out(settings):
    return json.dumps(settings, ensure_ascii=False, indent=2) + "\n"


def prepared():
    """This file, ready to be the helper that is used, beside its place."""
    source = read(os.path.abspath(__file__))
    python = next((p for p in ("/usr/bin/python3", sys.executable) if os.path.exists(p) and subprocess.run(
        [p, "-c", "import sys; sys.exit(sys.version_info < (3, 6))"], stderr=subprocess.DEVNULL).returncode == 0), sys.executable)
    folder, name = os.path.split(os.path.realpath(SELF))
    clear_away(folder, re.escape(name) + r"\.\d+\.new")
    path = os.path.join(folder, "%s.%d.new" % (name, os.getpid()))
    replace(path, "#!%s -I\n" % python + source.split("\n", 1)[1])
    os.chmod(path, 0o700)
    return path


def put_in_place(path):
    """Makes what is [prepared] the helper that is used. Takes no more room on
    the disk."""
    os.replace(path, os.path.realpath(SELF))
    if not os.path.islink(ANSWERS):
        os.symlink(os.path.basename(SELF), ANSWERS)


def save_settings(path, old, text):
    if old is not None:
        replace(os.path.join(HOME, "settings-before", "%s-%d.json" % (time.strftime("%Y%m%d-%H%M%S"), os.getpid())), old)
    replace(path, text)


def renewal():
    """Has this helper, just fetched by the one that is in use, take its
    place. If that takes a change to Claude Code's settings, the author sees it
    first: it is done once the app sends it back as [seen]. What a helper of
    one release asks of another here has to stay as it is."""
    import difflib
    try:
        seen = heard().get("seen")
        noted = load(os.path.join(HOME, "installed.json"))
        path = isinstance(noted, dict) and noted.get("settings") or os.path.join(os.path.expanduser("~/.claude"), "settings.json")
        old = read(path)
        try:
            settings = json.loads(old) if old and old.strip() else {}
            new = with_hooks(settings, True)
        except (ValueError, AttributeError, TypeError):
            raise Trouble("%s is not laid out as expected; nothing changed" % path)
        # Few lines around it: there may be secrets in there.
        change = "" if new == settings else clean("".join(difflib.unified_diff(laid_out(settings).splitlines(True), laid_out(new).splitlines(True), "now", "then", n=1)))
        if change and seen != change:
            reply = {"result": "asks", "path": path, "change": change}
        else:
            # In this order: cut off in between, the app offers it again.
            ready = prepared()
            try:
                if change:
                    save_settings(path, old, laid_out(new))
                put_in_place(ready)
            finally:
                remove(ready)
            take_over(SELF)
            reply = {"result": "renewed", "release": RELEASE}
    except (Trouble, OSError, ValueError) as e:
        reply = {"error": str(e)}
    say(json.dumps(clean(reply)))


def install(yes, on=True, allow=False):
    import difflib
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
    text = laid_out(new)
    source = read(os.path.abspath(__file__))
    if new == settings:
        say("%s needs no change." % path)
        if on and not yes and (read(SELF) or "").split("\n", 1)[1:] != source.split("\n", 1)[1:]:
            say("The helper itself is of another version. To replace it with this one, run this again with --yes.")
    else:
        say("The change to %s:\n" % path)
        say("".join(difflib.unified_diff((old or "").splitlines(True), text.splitlines(True), "now", "then")))
        if not yes:
            say("Nothing changed yet. To do it, run this again with --yes.")
            return
    if on and yes:
        put_in_place(prepared())
        save(os.path.join(HOME, "installed.json"), {"settings": os.path.abspath(path)})  # for renewal()
        take_over(SELF)
        if new == settings:
            say("The helper is up to date now.")
    if new != settings:
        save_settings(path, old, text)
        say("Done." + (" Claude hears of it only in the folders you choose as projects, in the app or with the add command.\n" + zellij_fits() if on else " Your answers are still in %s." % HOME))


USAGE = """usage: pocket-decisions [--file FILE] COMMAND
  check                             look for mistakes in the questions file
  answers                           the author's answers still to be carried out
  applied ID "what was done"        close a question after carrying out its answer
          [--reworded]              though the question was changed since
  applied Q1 --said "words" "what"  the same, when they answered in the session
  withdraw Q1 "why"                 close a question that no longer matters
  reask ID                          drop an answer that no longer fits its question"""
MORE = """
  add DIR | remove DIR | projects   choose the folders that are projects
  install [--allow] [--yes]         add the hooks to Claude Code's settings; without
                                    --yes it only shows the change. --allow also lets
                                    Claude use the commands above without asking you
  uninstall [--yes]                 take all of that out again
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
    if everything and name == "renewal" and not args:
        return renewal()
    if everything and name in ("install", "uninstall") and set(args) <= ({"--yes", "--allow"} if name == "install" else {"--yes"}):
        return install("--yes" in args, name == "install", "--allow" in args)
    if everything and (name in ("add", "remove") and len(args) == 1 or name == "projects" and not args):
        try:
            if args:
                choose(args[0], name == "add")
        except Trouble as e:
            sys.exit(str(e))
        return say("\n".join(chosen()) or "No projects yet.")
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
