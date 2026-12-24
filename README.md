# Pocket Decisions

Answer the questions of Claude Code sessions running on your own machines, from your phone: every project in one overview, every open question with a recommendation, and your answers taken back to the session that asked.

Free and open source, for Android and iPhone. No ads, accounts or tracking, and no server in between: the phone talks to your machines over SSH.

- **Every question in one list**, the blocking ones first, with what each project is doing now.
- **Where Claude has stopped**, first: what it said last, and a box to tell it how to go on.
- **Three replies**: *Agree* with the recommendation, *Explain more*, or *My answer*. Each takes a note.
- **Nothing gets lost**: an answer is saved on the phone first and sent when there is a connection. If Claude reworded or closed the question meanwhile, you are told and see the new wording.
- **Where it runs**: machine, folder, zellij session and tab of each project's session.
- **Notifications**, if you want them, on Android: of all new questions or only the blocking ones, and when Claude stops.
- **Locked** with your fingerprint, face or PIN. Light and dark.

It has two parts: the app, and a helper on each machine, one Python file. [FORMAT.md](FORMAT.md) describes the questions file each session keeps, and the answers.

## Setting it up

1. Install the APK from the [releases](https://github.com/saullocastro/pocket-decisions/releases). For an iPhone, the IPA there has to be signed first, with AltStore or Sideloadly for example.
2. In the app, add a machine. It shows three commands to run there once, in a terminal such as [Pocket SSH](https://github.com/saullocastro/pocket-ssh): two for the helper, one to let the phone in.
3. Choose which folders are projects.

The phone has an SSH key of its own. On the machine it can only talk to the helper: no shell, no forwarding. The helper can replace itself when the app asks for it, but only with a release published here. To shut the phone out, delete the line that ends in `pocket-decisions` from `~/.ssh/authorized_keys`.

## What a session is doing

The app shows whether Claude is working, waits for a command or an agent in the background, goes on later by itself, waits for you at a dialog in its session, or has stopped. The helper takes that from what Claude Code notes of itself in `~/.claude/sessions`, and from its hooks. Projects where nothing goes on without you come first, with Claude's last message, until you reply or leave them for now.

A command that Claude left running in the background may be a server that never ends. The app can't tell, and shows such a project as going on, unless Claude's questions file says that the work is `finished` or `paused`.

*Write to Claude* sends a message in your own words. Until Claude has read it you can take it back, and it returns to the box, once the machine has confirmed that. It isn't tied to a question, and works without a questions file too. A dialog in the session, such as a request for permission, can't be answered from here: that takes a terminal.

## How an answer or a message gets to Claude

The app stores it on the machine, over SSH. The helper then types one line into the session's zellij pane, asking Claude to read it: only while Claude is idle, at an empty prompt, never after something you are writing or into a dialog. If Claude is busy, the answer waits. Outside zellij, in tmux inside it, or in Claude Code's agent view (the left arrow key at an empty prompt), it waits until you mention it there. Tried with zellij 0.46.

So whoever holds the app's key can instruct your Claude sessions as you.

## Projects

You choose which folders are projects, by browsing the machine from the app. In all others the helper stays silent. Each project shows whether its questions file is fine, missing, in an older layout or has mistakes, and for each there is a standard prompt you can send to its session, such as to convert the file. Nothing is converted before you say so.

A project is called what its questions file or its folder says, or what you rename it to; your names stay on the phone. If a project has had no session yet, but Claude runs in folders you didn't choose, it names them and offers to add them; so does the page to choose projects. A session that was open before the helper was installed shows up once you type any message in it.

## Notifications

Off until you choose *Blocking* or *All* in the settings, or *Also when Claude stops*. While the app is closed, Android starts it about every 15 minutes to ask your machines itself, so there is no server in between and nobody else is told. The notification says how many questions wait in which projects, also on a locked phone, and where Claude has stopped, but not what is asked or said there. Android decides when exactly: less often while the phone sleeps or saves power, and on some phones not at all, unless you exempt the app from battery optimisation. On an iPhone this isn't possible in a way that could be relied on, so the app doesn't offer it there.

## The helper by hand

Needs Python 3.6 or later. The first of these shows the change to Claude Code's settings, the second makes it:

```
curl -fsSLO https://raw.githubusercontent.com/saullocastro/pocket-decisions/main/helper/pocket_decisions.py
python3 pocket_decisions.py install --allow
python3 pocket_decisions.py install --allow --yes
~/.pocket-decisions/bin/pocket-decisions add ~/path/to/project
```

`--allow` also lets Claude read your answers and close questions without asking you. Without it, Claude asks before reading your first answer. To renew the helper, tap *Renew* in the app, or fetch it and run `install` again; sessions may stay open. The app has it fetched with `curl` from the tag of the app's own version, and compared with the checksum the app carries. If the settings have to change for it, the app shows how, and it is done only once you agree. Where machines share a home folder, sessions on the others get the new one after their next turn. `uninstall` takes it all out again. What it knows is in `~/.pocket-decisions`.

## Building

```
python3 tool/setup_platforms.py     # creates android/ and ios/
flutter pub get
flutter test                        # the sync tests need Python with asyncssh: POCKET_TEST_PYTHON says which
flutter build apk
```

The notifications are tried on an emulated phone by `tool/phone_check.py`; CI does so for branches named `claude/…`.

`flutter test tool/screenshots_test.dart` draws every screen into `build/shots`.

### Releasing

A new `version:` in `pubspec.yaml` on `main` is the release, with `lib/version.dart`, `CITATION.cff` and a `## X.Y.Z (date)` section in `CHANGELOG.md` to match. If the helper changed, its `RELEASE` becomes that version too, and `helperRelease` and `helperSha256` in `lib/version.dart` follow; a test compares them, and CI checks that no helper differs from the one published under its `RELEASE`. CI builds both apps, makes the tag and publishes the release. The APK is signed with a key that is only in the repository's Actions secrets: `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS` and `ANDROID_KEY_PASSWORD`. Its certificate has to match `tool/release-cert-sha256.txt`. Other builds are signed with a throwaway key, and don't install over a release.

## Authors

- **Claude** (Anthropic): design and implementation.
- **Saullo Castro**: conceptualisation and requirements definition.

## License

[BSD 3-Clause](LICENSE). Version 0.1.0 was released under the MIT License.
