#!/usr/bin/env python3
"""Tries the checks in the background on a running Android emulator.

    python3 tool/phone_check.py APK SHOTS_DIR

APK is a release build of tool/phone_check.dart; the emulator's image has to
allow `adb root`, for its clock. What the tests of the app can't show: that
Android starts the check with the app closed, that it can read the storage
and reach the machine from there, and that the notification has its icon.
"""
import base64
import io
import os
import re
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APP = "io.github.saullocastro.pocket_decisions"
QUESTION = "\n## %s: %s\n\n- Needed: %s\n\nIt matters.\n\nRecommendation: yes, because it fits.\n"


def adb(*args, check=True):
    r = subprocess.run(["adb", *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    out = r.stdout.decode(errors="replace").strip()
    if check and r.returncode:
        sys.exit("adb %s: %s" % (" ".join(args), out))
    return out


def shell(command, check=True):
    return adb("shell", command, check=check)


def until(what, look, seconds=60):
    end = time.time() + seconds
    while time.time() < end:
        found = look()
        if found:
            print("ok  ", what, flush=True)
            return found
        time.sleep(1)
    shot("failed")
    log = adb("logcat", "-d", check=False).split("\n")
    print("\n".join([line for line in log if re.search(r"flutter|WM-|AndroidRuntime|JobScheduler|" + re.escape(APP), line)][-150:]))
    sys.exit("FAILED " + what)


def shot(name):
    with open(os.path.join(SHOTS, name + ".png"), "wb") as f:
        subprocess.run(["adb", "exec-out", "screencap", "-p"], stdout=f)
    try:
        from PIL import Image
    except ImportError:
        return
    # Also in the log, for who can't get at the files.
    small = Image.open(f.name).convert("RGB")
    small.thumbnail((400, 900))
    out = io.BytesIO()
    small.save(out, "JPEG", quality=60)
    print("SHOT", name, base64.b64encode(out.getvalue()).decode(), flush=True)


def notice():
    """The title and text of the app's notification."""
    out = shell("dumpsys notification --noredact")
    out = out[:out.find("mArchive")] if "mArchive" in out else out
    for part in out.split("NotificationRecord(")[1:]:
        if "pkg=" + APP in part.split("\n")[0]:
            found = [re.search(r"android\.%s=\w+ \((.*?)\)\n" % k, part, re.S) for k in ("title", "text")]
            if all(found):
                return tuple(f[1] for f in found)
    return None


def running():
    return shell("pidof " + APP, check=False)


def jobs():
    """Android's numbers of the checks that are due some time."""
    return re.findall(r"JOB (?:@\S+@)?\S*?/(\d+): [^\n]*%s/androidx\.work\.\S*SystemJobService" % re.escape(APP), shell("dumpsys jobscheduler " + APP))


def check_now():
    """Has Android do the next check now, as if its time had come."""
    shell("date @%d" % (int(shell("date +%s")) + 20 * 60))
    job = until("the next check is planned", jobs)[0]
    out = shell("cmd jobscheduler run -f -n androidx.work.systemjobscheduler %s %s" % (APP, job), check=False)
    print("     " + out, flush=True)


def main():
    home = os.path.join(tempfile.mkdtemp(), "home")
    os.makedirs(home + "/bridge")
    file = home + "/bridge/QUESTION_TO_AUTHOR.md"

    def ask(*questions):
        with open(file, "w") as f:
            f.write("---\nformat: 1\nproject: Bridge monitoring\nnow: Importing\n---\n" + "".join(QUESTION % q for q in questions))

    first = ("Q1", "Which rate do we keep?", "whenever")
    second = ("Q2", "May I start the long run?", "blocking")
    ask(first)
    subprocess.run([sys.executable, ROOT + "/helper/pocket_decisions.py", "add", home + "/bridge"], env=dict(os.environ, HOME=home), check=True)
    server = subprocess.Popen([os.environ.get("POCKET_TEST_PYTHON", "python3"), ROOT + "/test/fixtures/server.py", home], stdout=subprocess.PIPE)
    try:
        port = server.stdout.readline().split()[1].decode()
        adb("root")
        time.sleep(3)
        adb("wait-for-device")
        adb("reverse", "tcp:2222", "tcp:" + port)
        shell("settings put global auto_time 0")
        shell("settings put system screen_off_timeout 1800000")
        adb("install", "-r", APK)
        shell("pm grant %s android.permission.POST_NOTIFICATIONS" % APP)
        adb("logcat", "-c")
        start = "am start -W -n %s/.MainActivity" % APP
        shell(start)
        key = until("the app starts", lambda: re.search(r"PHONE KEY (.*)", adb("logcat", "-d", "-s", "flutter")))[1]
        with open(home + "/keys", "w") as f:
            f.write(key.strip() + "\n")
        until("it may notify", lambda: "PHONE ALLOWED true" in adb("logcat", "-d", "-s", "flutter"))
        until("the checks are planned", jobs)
        time.sleep(15)  # Android does the first one at once
        shot("1-app")
        if notice():
            sys.exit("FAILED it notifies of what the app shows: %s" % (notice(),))
        print("ok   no notification of what the app shows")

        shell("input keyevent HOME")
        time.sleep(3)
        shell("kill -9 " + running())  # as when Android needs the memory
        until("the app is closed", lambda: not running())
        # Until Android has tidied up after it: a check asked for in the same
        # moment was accepted once, but never started.
        time.sleep(5)
        ask(first, second)
        check_now()
        said = until("it notifies of the new question", notice, 90)
        if said != ("1 question waits for you, 1 blocking", "Bridge monitoring: 1, 1 blocking"):
            sys.exit("FAILED it says: %s" % (said,))
        print("ok   and says:", " | ".join(said))
        shell("cmd statusbar expand-notifications")
        time.sleep(10)
        shot("2-notification")
        shell("cmd statusbar collapse")

        shell(start)
        until("the notification goes when the app shows it", lambda: not notice(), 90)
        time.sleep(3)
        shot("3-app-again")

        ask(first, second, ("Q3", "What is it called?", "whenever"))
        shell("input keyevent HOME")
        time.sleep(3)
        if not running():
            sys.exit("FAILED the app did not stay")
        check_now()
        said = until("it also notifies while the app is out of sight", notice, 90)
        if said != ("1 question waits for you", "Bridge monitoring: 1"):
            sys.exit("FAILED it says: %s" % (said,))
        print("ok   and says:", " | ".join(said))
        crash = adb("logcat", "-d", "-b", "crash")
        if APP in crash:
            sys.exit("FAILED it crashed:\n" + crash)
    finally:
        server.kill()
    print("All is well.")


if __name__ == "__main__":
    APK, SHOTS = sys.argv[1:]
    os.makedirs(SHOTS, exist_ok=True)
    main()
