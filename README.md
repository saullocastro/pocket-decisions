# Pocket Decisions

Answer the questions of Claude Code sessions running on your own machines, from your phone: every project in one overview, every open question with a recommendation, and your answers taken back to the session that asked.

Early work, nothing to install yet.

- [FORMAT.md](FORMAT.md): the questions file each session keeps, and the answers.
- `helper/`: what runs on each machine. For now, the reader and checker of the questions file: `python3 helper/questions.py QUESTION_TO_AUTHOR.md`.

Tests: `python3 helper/test_questions.py`.
