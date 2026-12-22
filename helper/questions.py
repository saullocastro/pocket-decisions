"""Reads and checks a questions file (see FORMAT.md)."""
import hashlib, re, sys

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
    for q in questions:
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

if __name__ == "__main__":
    head, questions, problems = parse(open(sys.argv[1], encoding="utf-8").read())
    for n, message in problems: print(f"line {n}: {message}")
    for q in questions: print(f"{q['id']} [{q['needed']}] {q['title']} options={''.join(q['options'])} wording={q['wording']}")
    sys.exit(bool(problems))
