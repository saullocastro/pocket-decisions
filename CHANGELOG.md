# Changelog

## 0.4.4 (2026-12-28)

The helper stays the one of 0.4.1.

- **A refused login is no longer repeated again and again.** When a machine refused this phone's key, the app went on trying: every minute while it was open, and about every 15 minutes in the background. Servers may ban who does that. Now it tries by itself only after an hour, then after six, and then once a day, and says so. *Try again* tries at once, but another refusal makes the app wait longer.
- **The regular looks share one login while the app is open**, instead of a new one every minute.
- A machine that can't be reached is tried less and less often, down to every 15 minutes. Coming back to the app, sending something and *Try again* try at once.
- Pulling down on a project asks only its own machine.

## 0.4.3 (2026-12-27)

The helper stays the one of 0.4.1.

- **Releases are built with the library versions of `pubspec.lock`.** The setup script replaced them with the newest ones allowed, so a build could have others than the source names. Now the script keeps them, and GitHub's builds stop if they changed. The versions named are brought up to date.
- After a machine's address was changed and until the new one is reached, what its sessions were doing is marked "as last known". Before, it looked current, and after a restart it had the date of the old address.
- "Claude has stopped in 1 project" adds that this is only as far as is known, while a machine can't be reached.
- The lock screen fits a small phone with the largest letters.

## 0.4.2 (2026-12-27)

The helper stays the one of 0.4.1.

- **Clearer when a machine can't be reached.** Instead of the system's words, the app says what is known and what may help: that a machine doesn't answer (it may be off, or need a VPN), that its address isn't found, that it refuses the connection, or that this phone has no way to it. A login that was never completed is no longer called a lost connection.
- What a session is doing is marked with its age when it was not fetched in the last minutes: "as it was 13 h ago: Claude is working". Before, it looked current. "Nothing waits for you" then adds that this is only as far as is known.
- What it takes for an answer to be sent is said when its machine can't be reached.
- A machine that worked before and now refuses this phone's key, or lacks the helper, is no longer simply sent to the setup: its home folder may be away for the moment.
- *Set up* and the list of machines no longer speak of what is shown when nothing is.
- About names the authors with what each of them did.

## 0.4.1 (2026-12-25)

After installing it, the app offers to renew the helper on each machine: tap *Renew*. Sessions may stay open.

- **Messages and answers reach an idle Claude however its session was left.** zellij keeps the size of the last screen a session was shown on. After a phone with its keyboard open that could be a few lines, too few to see Claude's prompt, so the app said that Claude might be asking something, and waited until you opened the session. The same happened when a session was left scrolled up. The helper now looks at such a session in a higher view of its own for a moment, when nobody else has it open.
- When it does have to wait because the session is open somewhere with too few lines, or scrolled up, the app says so.

## 0.4.0 (2026-12-24)

After installing it, run the two commands of step 1 of the setup again on each machine, to renew the helper there. It should be the last time: from now on the app does it. Sessions may stay open.

- **Renew the helper from the app.** When a machine's helper is older than the app, the app says so and offers *Renew*. The helper then fetches the newer one from this repository, and takes it only if it is exactly the file that this version of the app knows of. If Claude Code's settings have to change for it, you see how first.
- **Phrases to begin a message with**, such as *Go on*, *What next?* or *Check it*, above the empty box. They are put into the box for you to add to, and never sent by themselves.
- Words between single asterisks in Claude's messages are shown in italics.
- Patterns for files, such as `src/**/*.py`, keep their asterisks. Before, two of them in one line could lose them, and be shown in bold.

## 0.3.0 (2026-12-24)

After installing it, run the two commands of step 1 of the setup again on each machine, to renew the helper there. Sessions may stay open: the new helper takes over in them.

- **Where Claude has stopped comes first.** A project where nothing goes on without you moves to the top of the list, with how long it has been waiting and the beginning of Claude's last message. Its page shows that message in full. Claude can say in its questions file whether the work is finished or paused. *Leave it for now* moves the project down again until Claude has done more.
- **Write to Claude**, from any project: a message in your own words, on how to go on. It gets there as your answers do: saved on the phone first, typed only while Claude is idle at an empty prompt, and shown until Claude has read it. Until then you can take it back, and its words return to the box.
- **"Idle" now means idle.** Before, a session that waited for a background job was shown as idle. The app now goes by Claude Code's own record: working, waiting for a background job, going on later by itself, waiting for you at a dialog in its session, or stopped.
- **Also when Claude stops**: a new switch in the settings, off until you turn it on, to be notified of that too. The notification names the project, not what Claude said.
- After sending an answer, the short message about it no longer covers the replies to the next question for long.
- The files of a release now have the version in their names, as in `pocket-decisions-0.3.0.apk`.

## 0.2.0 (2026-12-22)

- **Notifications of new questions**, on Android. In *Settings*, choose *Blocking* or *All*; they are off until then. While the app is closed, the phone looks about every 15 minutes, less often while it sleeps, and also sends answers that couldn't be sent before. The notification says how many questions wait and in which projects, not what they ask, as it may show on a locked phone. It goes away once you have seen them in the app.
- The helper on your machines has one small fix, for a file of Claude Code's that can't be read. Renewing it can wait.

## 0.1.3 (2026-12-22)

After installing it, run the two commands of step 1 of the setup again on each machine, to renew the helper there. Version 0.1.2 was not released; its fixes are in here.

- **Your own names for projects**: *Rename* in a project's menu, or the pencil while choosing projects. They are kept on the phone.
- **Sessions that were open before the helper was installed are found.** The project says that Claude runs there, and that any message typed in it makes it show up, instead of "no session running".
- **Claude runs in another folder than the one you chose?** A project that has had no session yet says in which, with a button to add it. The page to choose projects lists these folders at the top.
- Two Claude sessions in one folder: when the one that keeps the questions is closed, `/branch` or the agent view in the other no longer takes its questions, and with them your answers.
- When the session that keeps the questions goes to Claude Code's agent view or, with `/background`, to the background, only the one that goes on with its conversation takes them over, as Claude Code itself notes it.
- When answers wait because that session took up another questions file, the app says so, instead of that it isn't running.
- After erasing a key that can't be read, the setup page shows the line with the new key at once.
- Installing the helper over an older one says that it was renewed.

## 0.1.1 (2026-12-22)

- **The licence is now BSD 3-Clause** instead of MIT. You may still use, change and share the app freely; new is that the authors' names may not be used to promote products made from it without permission. Version 0.1.0 stays under the MIT License.
- The About page says who made the app, and the repository has the files `AUTHORS` and `CITATION.cff`.
- The helper on your machines is the same as in 0.1.0: nothing to install again there.

## 0.1.0 (2026-12-22)

The first version: the questions of all your Claude sessions in one list, the three replies with notes, choosing projects by browsing the machine, the status of each questions file, and standard prompts to send.
