# Pocket Decisions

Answer the questions of Claude Code sessions running on your own machines, from your phone: every project in one overview, every open question with a recommendation, and your answers taken back to the session that asked.

Early work: the part for your machines can be tried, the app is still to come.

- [FORMAT.md](FORMAT.md): the questions file each session keeps, and the answers.
- `helper/`: what runs on each machine. One Python file: `python3 helper/pocket_decisions.py` lists its commands.

## How an answer gets to Claude

The app stores it on the machine, over SSH. The helper then types one line into the session's zellij pane, asking Claude to read it: only while Claude is idle, at an empty prompt, never after something you are writing or into a dialog. If Claude is busy, the answer waits. Outside zellij, in tmux inside it, or in Claude Code's agent view (the left arrow key at an empty prompt), it waits until you mention it there. Tried with zellij 0.46.

So who holds the app's key can instruct your Claude sessions as you. No server in between, no account, no tracking.

## Projects

You choose which folders are projects, by browsing the machine from the app. In all others the helper stays silent. Each project shows whether its questions file is fine, missing, in an older layout or has mistakes, and for each there is a standard prompt you can send to its session, such as to convert the file. Nothing is converted before you say so.

## Trying the helper

Needs Python 3.6 or later. The first of these shows the change to Claude Code's settings, the second makes it:

```
curl -fsSLO https://raw.githubusercontent.com/saullocastro/pocket-decisions/main/helper/pocket_decisions.py
python3 pocket_decisions.py install --allow
python3 pocket_decisions.py install --allow --yes
~/.pocket-decisions/bin/pocket-decisions add ~/path/to/project
```

`--allow` also lets Claude read your answers and close questions without asking you. Without it, Claude asks before reading your first answer. `uninstall` takes it all out again. What it knows is in `~/.pocket-decisions`.
