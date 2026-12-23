"""The disk image under its fixed name, the summary that lists it, and what is put on a release.

The download had the former name DUX.dmg from 0.1.14 to 0.3.0 and is dux.dmg now. A release
carries dux.dmg alone: on GitHub two names that differ only in capitals are one name, so the
second of them is refused, and the links to the former name are served by dux.dmg, because an
address is matched without regard to capitals too. What is to be uploaded therefore never has
two names that are equal when capitals are ignored, and never DUX.dmg.

Nothing here talks to GitHub: `gh` is a stand-in that keeps a release in a file, and takes
names that differ only in capitals for one name, as GitHub does.
"""
import hashlib, json, os, re, shutil, stat, subprocess, tempfile, unittest

RELEASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FORMER = "DUX.dmg"   # the former name: never made, never listed, never uploaded

GH = r'''#!/usr/bin/python3
import hashlib, json, os, sys
state_path = os.environ["FAKE_GH_STATE"]
state = json.load(open(state_path)) if os.path.exists(state_path) else {"release": None, "assets": [], "calls": []}
args = sys.argv[1:]
state["calls"].append(args[:2])
code = 0
if args[:1] == ["api"]:
    if state["release"] is None:
        code = 1
    else:
        print("release false")
        for name, digest in state["assets"]:
            print("uploaded %s sha256:%s" % (name, digest))
elif args[:2] == ["release", "create"]:
    state["release"] = {"tag": args[2], "latest": "--latest=false" not in args, "title": args[args.index("--title") + 1]}
elif args[:2] == ["release", "upload"]:
    name = os.path.basename(args[3])
    if name.lower() in [n.lower() for n, _ in state["assets"]]:
        print("HTTP 422: ReleaseAsset.name already exists", file=sys.stderr)
        code = 1
    else:
        state["assets"].append([name, hashlib.sha256(open(args[3], "rb").read()).hexdigest()])
elif args[:2] == ["release", "edit"]:
    state["release"]["latest"] = "--latest" in args
else:
    code = 2
json.dump(state, open(state_path, "w"))
sys.exit(code)
'''


def sha256(path):
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


class ReleaseFiles(unittest.TestCase):
    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="dux-release-files-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.dist = os.path.join(self.tmp, "dist")
        os.makedirs(self.dist)
        self.image = os.path.join(self.dist, "dux-9.8.7.dmg")
        with open(self.image, "wb") as f:
            f.write(b"the disk image of 9.8.7\n" * 100)
        self.zip = os.path.join(self.dist, "dux-9.8.7-macos.zip")
        with open(self.zip, "wb") as f:
            f.write(b"the update archive")
        self.feed = os.path.join(self.dist, "appcast-macos.xml")
        with open(self.feed, "wb") as f:
            f.write(b"<rss/>")
        self.manifest = os.path.join(self.dist, "manifest-macos.json")
        with open(self.manifest, "w", encoding="utf-8") as f:
            json.dump({"duckdb": {"duckdbVersion": "2.0.1"}}, f)
        self.notary = os.path.join(self.dist, ".notary.log")
        with open(self.notary, "w", encoding="utf-8") as f:
            f.write("app 1111 Accepted\ndmg 2222 Accepted\n")
        self.summary = os.path.join(self.dist, "release-macos.json")

    def run_tool(self, *command, **env):
        environment = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.tmp}
        environment.update(env)
        return subprocess.run(list(command), cwd=self.tmp, env=environment, capture_output=True, text=True, timeout=120)

    def fixed_names(self):
        result = self.run_tool("/bin/bash", os.path.join(RELEASE, "fixed-names.sh"), self.image, self.dist)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.split("\n")[0]

    def summarize(self, files, dry_run="0", snapshot="0", check=True):
        result = self.run_tool("/usr/bin/python3", "-I", os.path.join(RELEASE, "make-summary.py"), self.summary, "v9.8.7", "9.8.7", "77",
                               "https://example.org/releases/latest/download/appcast-macos.xml", "abc123", "0", dry_run, self.notary, self.manifest,
                               *files, RELEASE_SNAPSHOT=snapshot)
        if check:
            self.assertEqual(result.returncode, 0, result.stderr)
            with open(self.summary, encoding="utf-8") as f:
                return json.load(f)
        return result

    def wanted(self, version="9.8.7", feed="appcast-macos.xml"):
        """The list of names publish-github.sh uploads, as the script itself builds it: its line
        `wanted = [...]`, evaluated here."""
        with open(os.path.join(RELEASE, "publish-github.sh"), encoding="utf-8") as f:
            lines = [line for line in f.read().split("\n") if line.startswith("wanted = [")]
        self.assertEqual(len(lines), 1, "publish-github.sh builds its list in one line")
        scope = {"version": version, "feed": feed}
        exec(lines[0], scope)
        return scope["wanted"]

    def publish(self, **more):
        bin_folder = os.path.join(self.tmp, "bin")
        os.makedirs(bin_folder, exist_ok=True)
        gh = os.path.join(bin_folder, "gh")
        with open(gh, "w", encoding="utf-8") as f:
            f.write(GH)
        os.chmod(gh, os.stat(gh).st_mode | stat.S_IXUSR)
        self.state = os.path.join(self.tmp, "release-on-github.json")
        environment = {"PATH": bin_folder + ":/usr/bin:/bin:/usr/sbin:/sbin", "RELEASE_TAG": "v9.8.7", "GH_REPO": "example/dux", "FAKE_GH_STATE": self.state}
        environment.update(more)
        # (The notes of 9.8.7 are looked for beside the script: a copy of the script with notes of its own.)
        scripts = os.path.join(self.tmp, "release")
        os.makedirs(os.path.join(scripts, "notes"), exist_ok=True)
        shutil.copy(os.path.join(RELEASE, "publish-github.sh"), scripts)
        with open(os.path.join(scripts, "notes", "9.8.7.md"), "w", encoding="utf-8") as f:
            f.write("dux 9.8.7\n")
        return self.run_tool("/bin/bash", os.path.join(scripts, "publish-github.sh"), self.dist, **environment)

    def released(self):
        with open(self.state, encoding="utf-8") as f:
            return json.load(f)

    def test_the_image_is_there_under_one_fixed_name(self):
        fixed = self.fixed_names()
        self.assertEqual(fixed, os.path.join(self.dist, "dux.dmg"))
        # As the folder has the name written, and nothing under the former name, beside it or in a folder of its own.
        self.assertEqual(sorted(os.listdir(self.dist)),
                         sorted(["dux-9.8.7.dmg", "dux.dmg", "dux-9.8.7-macos.zip", "appcast-macos.xml", "manifest-macos.json", ".notary.log"]))
        self.assertEqual(sha256(fixed), sha256(self.image))
        # Again, over what an earlier run left: the same.
        with open(self.image, "ab") as f:
            f.write(b"changed")
        fixed = self.fixed_names()
        self.assertEqual(sha256(fixed), sha256(self.image))
        self.assertNotIn(FORMER, os.listdir(self.dist))

    def test_the_summary_lists_one_fixed_name(self):
        fixed = self.fixed_names()
        summary = self.summarize([self.image, fixed, self.zip, self.feed])
        files = {f["name"]: f for f in summary["files"]}
        self.assertEqual(sorted(files), sorted(["dux-9.8.7.dmg", "dux.dmg", "dux-9.8.7-macos.zip", "appcast-macos.xml"]))
        for described in summary["files"]:
            self.assertEqual(sorted(described), ["bytes", "name", "sha256"])
        self.assertEqual(files["dux.dmg"]["sha256"], files["dux-9.8.7.dmg"]["sha256"])
        self.assertEqual((summary["tag"], summary["distributable"], summary["snapshot"]), ("v9.8.7", True, False))
        self.assertEqual(summary["notarization"]["dmg"], {"submissionId": "2222", "status": "Accepted"})

    def test_the_summary_refuses_two_names_that_differ_only_in_capitals(self):
        fixed = self.fixed_names()
        other = os.path.join(self.tmp, "elsewhere", FORMER)
        os.makedirs(os.path.dirname(other))
        shutil.copy(fixed, other)
        result = self.summarize([self.image, fixed, other, self.zip, self.feed], check=False)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("two files of one name", result.stderr)
        self.assertFalse(os.path.exists(self.summary))

    def test_no_two_names_to_upload_are_equal_when_capitals_are_ignored(self):
        # Whatever the version and the feed are called: GitHub takes such two for one name and refuses the second.
        for version, feed in (("9.8.7", "appcast-macos.xml"), ("0.4.0", "appcast-macos.xml"), ("10.0.0", "feed.xml")):
            wanted = self.wanted(version, feed)
            self.assertEqual(len(set(name.lower() for name in wanted)), len(wanted), wanted)
            self.assertIn("dux.dmg", wanted)
            self.assertNotIn(FORMER, wanted)
            self.assertEqual([name for name in wanted if re.fullmatch(r"dux\.dmg", name, re.IGNORECASE)], ["dux.dmg"])
            self.assertEqual(wanted[-1], feed, "the feed goes last")
        # And the script stops, before anything is done, should its list ever have such two (a feed called as a file is).
        fixed = self.fixed_names()
        summary = self.summarize([self.image, fixed, self.zip, self.feed])
        summary["feedUrl"] = "https://example.org/releases/latest/download/DUX.dmg"
        with open(self.summary, "w", encoding="utf-8") as f:
            json.dump(summary, f)
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("one name when capitals are ignored", result.stderr)
        self.assertFalse(os.path.exists(self.state), "something was done on the release")

    def test_a_release_gets_the_image_under_one_fixed_name_and_the_feed_last(self):
        fixed = self.fixed_names()
        self.summarize([self.image, fixed, self.zip, self.feed])
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        state = self.released()
        names = [name for name, _ in state["assets"]]
        self.assertEqual(names, ["dux-9.8.7-macos.zip", "dux-9.8.7.dmg", "dux.dmg", "appcast-macos.xml"])
        self.assertEqual(len(set(name.lower() for name in names)), len(names))
        self.assertNotIn(FORMER, names)
        self.assertEqual(dict(state["assets"])["dux.dmg"], sha256(self.image))
        self.assertEqual((state["release"]["title"], state["release"]["latest"]), ("dux 9.8.7", True))
        # A second run finds everything there and uploads nothing.
        again = self.publish()
        self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
        self.assertIn("dux.dmg is there already, the same file", again.stdout)
        self.assertEqual(len(self.released()["assets"]), 4)

    def test_a_copy_under_the_former_name_left_from_before_is_not_uploaded(self):
        # A folder as release-local.sh left it up to 0.4.0, with a summary that lists the former name.
        fixed = self.fixed_names()
        former = os.path.join(self.dist, "former-name", FORMER)
        os.makedirs(os.path.dirname(former))
        shutil.copy(fixed, former)
        summary = self.summarize([self.image, fixed, self.zip, self.feed])
        summary["files"].append({"name": FORMER, "bytes": os.path.getsize(former), "sha256": sha256(former), "path": "former-name/" + FORMER})
        with open(self.summary, "w", encoding="utf-8") as f:
            json.dump(summary, f)
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual([name for name, _ in self.released()["assets"]], ["dux-9.8.7-macos.zip", "dux-9.8.7.dmg", "dux.dmg", "appcast-macos.xml"])
        self.assertNotIn(FORMER, result.stdout)

    def test_asked_to_wait_for_windows_it_is_the_latest_only_with_the_windows_feed(self):
        fixed = self.fixed_names()
        self.summarize([self.image, fixed, self.zip, self.feed])
        result = self.publish(PUBLISH_MARK_LATEST="with-windows")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("NOT marked as the latest", result.stdout)
        state = self.released()
        self.assertEqual(len(state["assets"]), 4)
        self.assertFalse(state["release"]["latest"])
        # The Windows files arrive; the same run again finds its own files there and marks the release.
        state["assets"].append(["dux-update-windows.json", "0" * 64])
        with open(self.state, "w", encoding="utf-8") as f:
            json.dump(state, f)
        again = self.publish(PUBLISH_MARK_LATEST="with-windows")
        self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
        self.assertTrue(self.released()["release"]["latest"])
        # Another word than the three is refused before anything is done.
        self.assertIn("PUBLISH_MARK_LATEST is", self.publish(PUBLISH_MARK_LATEST="maybe").stderr)

    def test_a_release_without_the_fixed_name_is_refused(self):
        self.fixed_names()
        self.summarize([self.image, self.zip, self.feed])
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not list dux.dmg", result.stderr)
        self.assertFalse(os.path.exists(self.state), "something was done on the release")

    def test_a_file_that_is_not_there_or_not_the_one_described_is_refused(self):
        fixed = self.fixed_names()
        self.summarize([self.image, fixed, self.zip, self.feed])
        os.remove(fixed)
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("is not there", result.stderr)
        with open(fixed, "wb") as f:
            f.write(b"another image")
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("dux.dmg is not the file release-macos.json describes", result.stderr)
        self.assertFalse(os.path.exists(self.state), "something was done on the release")

    def test_a_dry_run_and_a_snapshot_are_not_published(self):
        fixed = self.fixed_names()
        self.summarize([self.image, fixed, self.zip, self.feed], dry_run="1")
        self.assertIn("dry run", self.publish().stderr)
        self.summarize([self.image, fixed, self.zip, self.feed], snapshot="1")
        self.assertIn("snapshot", self.publish().stderr)


if __name__ == "__main__":
    unittest.main()
