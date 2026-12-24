# Questions file, format 1

One file per Claude session: `QUESTION_TO_AUTHOR.md` in the project folder. A second session in the same project uses `QUESTION_TO_AUTHOR.<topic>.md`.

It holds **only what the author still has to answer**. Decided questions move to `QUESTIONS_DECIDED.md`, so the file stays short.

## Example

```markdown
---
format: 1
project: Bridge monitoring
topic: data pipeline
now: Importing the 2025 sensor data, 12 of 30 files done
work: going on
---

## Q12: Which sampling rate do we keep for the archive?

- Needed: blocking
- Meanwhile: the import goes on; only the archive step waits.

The sensors record at 200 Hz. Everything at that rate needs 4 TB, and we have
1.5 TB. No analysis so far used anything above 40 Hz.

- A: Keep 200 Hz and buy storage. About 300 euros, a week's delay.
- B: Keep 50 Hz. Fits, and covers every analysis so far. Cannot be undone.
- C: Keep 200 Hz for the last year and 50 Hz before that. Fits, more code.

Recommendation: C, because it fits and the recent raw data stays available.

## Q13: What should the public dataset be called?

- Needed: whenever

It appears in the paper and in the repository's name.

Recommendation: "Bridge vibration records 2020 to 2025", as it says what is in it.
```

## Rules

**At the top:** `format`, `project` and `now` (one line on what the session is doing). `work` is optional: `going on`, `paused` or `finished`; the app shows it once Claude has stopped. `topic` only when a project has several files.

**Each question**

| Part | Rule |
|---|---|
| `## Q12: Title` | The number is permanent and never used again. The title is a question that makes sense on its own in a list. |
| `- Needed:` | `blocking` (work has stopped), `soon` (it will stop) or `whenever`. |
| `- Meanwhile:` | Optional. What happens until the answer comes. |
| `- Follows: Q9` | Optional. The question this one came from. |
| Text | What the author needs to decide without opening anything else: they read it on a phone. |
| `- A: …` | Two or more options, each with its consequence. Leave them out for an open question. |
| `Recommendation:` | Always there, so that "Agree" always means something. It starts with the option's letter, or letters, if there are options, and gives the reason. |

One decision per question. No secrets in the file.

## What is left out on purpose

- **Host, folder, zellij session, times:** the helper records them, as they change and would go stale here.
- **Open or answered:** a question in this file is open, so nothing can contradict it.
- **A version of each question:** the helper takes a fingerprint of the title, text, options and recommendation. Changing `Needed` or `Meanwhile`, or only the spacing, does not count as a new wording.

## Answers

The app never edits the questions file. Each answer is a new file in `~/.pocket-decisions` on that machine, never changed afterwards. It is not in the project folder: a cloned repository must not be able to bring "answers" with it.

```json
{"id": "k7f3qa", "question": "Q12", "wording": "5d1c9a02", "reply": "agree", "note": "", "at": "2026-12-22T09:15:00Z"}
```

| `reply` | Meaning |
|---|---|
| `agree` | Do what is recommended. |
| `explain` | Not clear yet: rewrite the question, same number, so that it is, answering `note`. |
| `custom` | The author's own answer, in `note`. |

`note` is optional with `agree` ("only for 2025") and `explain`, and required with `custom`. Tapping an option in the app starts a custom answer with that option written in the note. A newer answer to the same question replaces an older one.

A message that belongs to no question is kept there too, and read with the same command, before the answers.

## Closing a question

Claude carries out the answer, then runs `applied k7f3qa "what was done"`. The helper moves the question to `QUESTIONS_DECIDED.md` with the author's exact words and that note. `withdraw Q14 "why"` closes one that no longer matters. When the author answered in the session itself, `applied Q12 --said "their words" "what was done"`. `reask k7f3qa` drops an answer that no longer fits a reworded question, which stays open. If the rewording leaves the answer beyond doubt, `applied` takes `--reworded`, and what the author had answered is kept with it. Nothing is closed while the file can't be read clearly (an unclosed code block, a number used twice). Claude never removes a question by hand: the checker reports any that disappear.
