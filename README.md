# Pocket Decisions

Answer the questions of Claude Code sessions running on your own machines, from your phone: every project in one overview, every open question with a recommendation, and your answers taken back to the session that asked.

Early work: the part for your machines can be tried, the app is still to come.

- [FORMAT.md](FORMAT.md): the questions file each session keeps, and the answers.
- `helper/`: what runs on each machine. One Python file: `python3 helper/pocket_decisions.py` lists its commands.

## How an answer gets to Claude

The app stores it on the machine, over SSH. The helper then types one line into the session's zellij pane, asking Claude to read it: only while Claude is idle, at an empty prompt, never after something you are writing or into a dialog. If Claude is busy, the answer waits. Outside zellij, or in tmux inside it, it waits until you mention it there.

So who holds the app's key can instruct your Claude sessions as you. No server in between, no account, no tracking.

## Trying the helper

Needs Python 3.6 or later. This shows the change to Claude Code's settings for one project; add `--yes` to make it, leave out `--only …` for all projects:

```
curl -fsSLO https://raw.githubusercontent.com/saullocastro/pocket-decisions/main/helper/pocket_decisions.py
python3 pocket_decisions.py install --only ~/path/to/project
```

`--allow` also lets Claude read your answers and close questions without asking you. Without it, Claude asks before reading your first answer. `uninstall` takes it all out again. What it knows is in `~/.pocket-decisions`.

A questions file in another layout is converted by Claude at the end of its next turn.

Tests: `python3 -m unittest discover helper`.
