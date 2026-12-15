"""The disk image under its fixed names, the summary that lists them, and what is put on a release.

The download had the former name DUX.dmg from 0.1.14 to 0.3.0 and is dux.dmg now. A release
carries both, so that links to the former name keep serving the newest image. The two names
differ only in capitals, which a Mac's volume usually takes for one name: these tests run on
the volume of the temporary folder, whichever kind it is, and say what must hold on both.

Nothing here talks to GitHub: `gh` is a stand-in that keeps a release in a file.
"""
import hashlib, json, os, shutil, stat, subprocess, tempfile, unittest

RELEASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FORMER = "DUX.dmg"   # the former name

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
    if name in [n for n, _ in state["assets"]]:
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
        return result.stdout.split("\n")[:2]

    def summarize(self, files, dry_run="0", snapshot="0"):
        result = self.run_tool("/usr/bin/python3", "-I", os.path.join(RELEASE, "make-summary.py"), self.summary, "v9.8.7", "9.8.7", "77",
                               "https://example.org/releases/latest/download/appcast-macos.xml", "abc123", "0", dry_run, self.notary, self.manifest,
                               self.dist, *files, RELEASE_SNAPSHOT=snapshot)
        self.assertEqual(result.returncode, 0, result.stderr)
        with open(self.summary, encoding="utf-8") as f:
            return json.load(f)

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

    def test_the_image_is_there_under_both_fixed_names_each_written_its_way(self):
        fixed, former = self.fixed_names()
        self.assertEqual(fixed, os.path.join(self.dist, "dux.dmg"))
        self.assertEqual(former, os.path.join(self.dist, "former-name", FORMER))
        # As the folders have the names written: this is what a volume that takes capitals for
        # small letters would get wrong if the two were side by side.
        self.assertIn("dux.dmg", os.listdir(self.dist))
        self.assertNotIn(FORMER, os.listdir(self.dist))
        self.assertEqual(os.listdir(os.path.join(self.dist, "former-name")), [FORMER])
        for copy in (fixed, former):
            self.assertEqual(sha256(copy), sha256(self.image))
        # Again, over what an earlier run left: the same.
        with open(self.image, "ab") as f:
            f.write(b"changed")
        fixed, former = self.fixed_names()
        self.assertEqual((sha256(fixed), sha256(former)), (sha256(self.image), sha256(self.image)))
        self.assertEqual(os.listdir(os.path.join(self.dist, "former-name")), [FORMER])

    def test_the_summary_lists_both_names_and_says_where_the_former_one_is(self):
        fixed, former = self.fixed_names()
        summary = self.summarize([self.image, fixed, former, self.zip, self.feed])
        files = {f["name"]: f for f in summary["files"]}
        self.assertEqual(sorted(files), sorted(["dux-9.8.7.dmg", "dux.dmg", FORMER, "dux-9.8.7-macos.zip", "appcast-macos.xml"]))
        self.assertEqual(files[FORMER].get("path"), "former-name/" + FORMER)
        self.assertNotIn("path", files["dux.dmg"])
        self.assertEqual(files[FORMER]["sha256"], files["dux-9.8.7.dmg"]["sha256"])
        self.assertEqual(files["dux.dmg"]["sha256"], files["dux-9.8.7.dmg"]["sha256"])
        self.assertEqual((summary["tag"], summary["distributable"], summary["snapshot"]), ("v9.8.7", True, False))
        self.assertEqual(summary["notarization"]["dmg"], {"submissionId": "2222", "status": "Accepted"})

    def test_a_release_gets_the_image_under_both_names_and_the_feed_last(self):
        fixed, former = self.fixed_names()
        self.summarize([self.image, fixed, former, self.zip, self.feed])
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        state = self.released()
        self.assertEqual([name for name, _ in state["assets"]],
                         ["dux-9.8.7-macos.zip", "dux-9.8.7.dmg", "dux.dmg", FORMER, "appcast-macos.xml"])
        digests = dict(state["assets"])
        self.assertEqual(digests[FORMER], sha256(self.image))
        self.assertEqual(digests["dux.dmg"], sha256(self.image))
        self.assertEqual((state["release"]["title"], state["release"]["latest"]), ("dux 9.8.7", True))
        # A second run finds everything there and uploads nothing.
        again = self.publish()
        self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
        self.assertIn(FORMER + " is there already, the same file", again.stdout)
        self.assertEqual(len(self.released()["assets"]), 5)

    def test_a_release_without_the_former_name_is_refused(self):
        fixed, former = self.fixed_names()
        self.summarize([self.image, fixed, self.zip, self.feed])
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("does not list " + FORMER, result.stderr)
        self.assertFalse(os.path.exists(self.state), "something was done on the release")

    def test_a_file_that_is_not_where_the_summary_says_is_refused(self):
        fixed, former = self.fixed_names()
        self.summarize([self.image, fixed, former, self.zip, self.feed])
        os.remove(former)
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("is not there", result.stderr)
        # A summary that points out of the folder is not followed.
        self.fixed_names()
        with open(self.summary, encoding="utf-8") as f:
            summary = json.load(f)
        for described in summary["files"]:
            if described["name"] == FORMER:
                described["path"] = "../" + FORMER
        with open(self.summary, "w", encoding="utf-8") as f:
            json.dump(summary, f)
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("release-macos.json says " + FORMER + " is at", result.stderr)

    def test_a_dry_run_and_a_snapshot_are_not_published(self):
        fixed, former = self.fixed_names()
        self.summarize([self.image, fixed, former, self.zip, self.feed], dry_run="1")
        self.assertIn("dry run", self.publish().stderr)
        self.summarize([self.image, fixed, former, self.zip, self.feed], snapshot="1")
        self.assertIn("snapshot", self.publish().stderr)


if __name__ == "__main__":
    unittest.main()
