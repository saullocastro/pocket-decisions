# Changelog

## 0.1.2 (2026-12-22)

Small fixes in the app and the helper. To have those of the helper, run the two commands of step 1 of the setup again on each machine.

- Two Claude sessions in one folder: when the one that keeps the questions is closed, `/branch` in the other no longer takes its questions, and with them your answers.
- When the session that keeps the questions goes to Claude Code's agent view, only the one that goes on with its conversation takes them over, not another one started in the background.
- When answers wait because that session took up another questions file, the app says so, instead of that it isn't running.
- After erasing a key that can't be read, the setup page shows the line with the new key at once.
- The line about the authors on the About page is in line with the text above it.

## 0.1.1 (2026-12-22)

- **The licence is now BSD 3-Clause** instead of MIT. You may still use, change and share the app freely; new is that the authors' names may not be used to promote products made from it without permission. Version 0.1.0 stays under the MIT License.
- The About page says who made the app, and the repository has the files `AUTHORS` and `CITATION.cff`.
- The helper on your machines is the same as in 0.1.0: nothing to install again there.

## 0.1.0 (2026-12-22)

The first version: the questions of all your Claude sessions in one list, the three replies with notes, choosing projects by browsing the machine, the status of each questions file, and standard prompts to send.
