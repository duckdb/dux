"""What is put on a release for Windows, and that every place names the files the same way.

The installers and the update feed are made on Windows (scripts/build-windows.ps1) and put on
the release by release/publish-github-windows.sh. The app asks for the feed under one name and
takes an installer only under the name of its version; the README links to the installers
under the names that are the same in every release. These tests hold the names together, and
the version of the window to the version of release/release.env.

Nothing here talks to GitHub: `gh` is a stand-in that keeps a release in a file.
"""
import hashlib, json, os, re, shutil, stat, subprocess, tempfile, unittest

from tests.test_release_files import GH, sha256

RELEASE = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ROOT = os.path.dirname(RELEASE)
FEED = "dux-update-windows.json"


def text(*parts):
    with open(os.path.join(ROOT, *parts), encoding="utf-8") as f:
        return f.read()


def settings():
    found = {}
    for line in text("release", "release.env").splitlines():
        if line and not line.startswith("#"):
            key, _, value = line.partition("=")
            found[key] = value
    return found


class WindowsReleaseFiles(unittest.TestCase):
    def setUp(self):
        self.tmp = os.path.realpath(tempfile.mkdtemp(prefix="dux-windows-release-files-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)
        self.dist = os.path.join(self.tmp, "dist")
        os.makedirs(self.dist)
        self.state = os.path.join(self.tmp, "release-on-github.json")

    def make(self, signer="CN=Somebody", fixed=True, version="9.8.7"):
        installers = {}
        for arch in ("x64", "arm64"):
            name = "dux-%s-windows-%s.msi" % (version, arch)
            with open(os.path.join(self.dist, name), "wb") as f:
                f.write(("the installer for %s\n" % arch).encode() * 50)
            if fixed:
                shutil.copy(os.path.join(self.dist, name), os.path.join(self.dist, "dux-windows-%s.msi" % arch))
            installers[arch] = {"file": name, "sha256": sha256(os.path.join(self.dist, name)),
                                "size": os.path.getsize(os.path.join(self.dist, name)), "signer": signer}
        # (With a byte order mark, as Windows PowerShell writes a file.)
        with open(os.path.join(self.dist, FEED), "w", encoding="utf-8-sig") as f:
            json.dump({"schema": 1, "app": "DUX", "version": version + ".77", "app_version": version, "build": 77,
                       "tag": "v" + version, "installers": installers}, f)

    def publish(self, **more):
        bin_folder = os.path.join(self.tmp, "bin")
        os.makedirs(bin_folder, exist_ok=True)
        gh = os.path.join(bin_folder, "gh")
        with open(gh, "w", encoding="utf-8") as f:
            f.write(GH)
        os.chmod(gh, os.stat(gh).st_mode | stat.S_IXUSR)
        environment = {"PATH": bin_folder + ":/usr/bin:/bin:/usr/sbin:/sbin", "HOME": self.tmp,
                       "RELEASE_TAG": "v9.8.7", "GH_REPO": "example/dux", "FAKE_GH_STATE": self.state}
        environment.update(more)
        scripts = os.path.join(self.tmp, "release")
        os.makedirs(os.path.join(scripts, "notes"), exist_ok=True)
        shutil.copy(os.path.join(RELEASE, "publish-github-windows.sh"), scripts)
        with open(os.path.join(scripts, "notes", "9.8.7.md"), "w", encoding="utf-8") as f:
            f.write("dux 9.8.7\n")
        return subprocess.run(["/bin/bash", os.path.join(scripts, "publish-github-windows.sh"), self.dist],
                              cwd=self.tmp, env=environment, capture_output=True, text=True, timeout=120)

    def released(self):
        with open(self.state, encoding="utf-8") as f:
            return json.load(f)

    def test_a_release_gets_both_installers_under_both_names_and_the_feed_last(self):
        self.make()
        result = self.publish()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        state = self.released()
        self.assertEqual([name for name, _ in state["assets"]],
                         ["dux-9.8.7-windows-x64.msi", "dux-windows-x64.msi", "dux-9.8.7-windows-arm64.msi", "dux-windows-arm64.msi", FEED])
        digests = dict(state["assets"])
        for arch in ("x64", "arm64"):
            self.assertEqual(digests["dux-windows-%s.msi" % arch], digests["dux-9.8.7-windows-%s.msi" % arch])
        # Made, but not the latest: the Mac's feed is not on it.
        self.assertEqual((state["release"]["title"], state["release"]["latest"]), ("dux 9.8.7", False))
        self.assertIn("NOT marked as the latest", result.stdout)
        # The Mac's files arrive; the same run again uploads nothing and marks the release.
        state["assets"].append(["appcast-macos.xml", "0" * 64])
        with open(self.state, "w", encoding="utf-8") as f:
            json.dump(state, f)
        again = self.publish()
        self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
        self.assertIn(FEED + " is there already, the same file", again.stdout)
        state = self.released()
        self.assertEqual(len(state["assets"]), 6)
        self.assertTrue(state["release"]["latest"])

    def test_told_not_to_it_never_marks_the_release(self):
        self.make()
        with open(self.state, "w", encoding="utf-8") as f:
            json.dump({"release": {"tag": "v9.8.7", "latest": False, "title": "dux 9.8.7"}, "assets": [["appcast-macos.xml", "0" * 64]], "calls": []}, f)
        result = self.publish(PUBLISH_MARK_LATEST="no")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.released()["release"]["latest"])

    def test_an_installer_that_is_not_signed_is_refused(self):
        self.make(signer="")
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("is not signed", result.stderr)
        self.assertFalse(os.path.exists(self.state), "something was done on the release")

    def test_files_of_another_version_or_without_their_fixed_names_are_refused(self):
        self.make(version="9.8.6")
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("the tag is v9.8.7", result.stderr)
        shutil.rmtree(self.dist)
        os.makedirs(self.dist)
        self.make(fixed=False)
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("dux-windows-x64.msi is not there", result.stderr)
        self.assertFalse(os.path.exists(self.state), "something was done on the release")

    def test_a_changed_installer_is_refused(self):
        self.make()
        with open(os.path.join(self.dist, "dux-9.8.7-windows-arm64.msi"), "ab") as f:
            f.write(b"one more byte")
        result = self.publish()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("is not the file the feed describes", result.stderr)


class TheNamesAgree(unittest.TestCase):
    """One name for each file, in the app, in the build, in what publishes and in the README."""

    def test_the_window_has_the_version_of_the_release_settings(self):
        version = settings()["APP_VERSION"]
        project = re.search(r"<Version>([0-9.]+)</Version>", text("Windows", "DUX", "DUX.csproj"))
        self.assertIsNotNone(project, "Windows/DUX/DUX.csproj names no version")
        self.assertEqual(project.group(1), version, "Windows/DUX/DUX.csproj and APP_VERSION of release/release.env differ: a tag is refused")
        manifest = re.search(r'<assemblyIdentity version="([0-9.]+)"', text("Windows", "DUX", "app.manifest"))
        self.assertEqual(manifest.group(1), version + ".0", "Windows/DUX/app.manifest has another version")

    def test_dux_in_a_terminal_has_the_version_of_the_release_settings(self):
        program = re.search(r'static let version = "([0-9.]+)"', text("Sources", "DuxTerminal", "App", "AppEnvironment.swift"))
        self.assertIsNotNone(program, "AppEnvironment.swift names no version")
        self.assertEqual(program.group(1), settings()["APP_VERSION"],
                         "AppEnvironment.swift and APP_VERSION of release/release.env differ: a tag is refused, for the Mac and for Linux")

    def test_the_notes_of_the_version_are_written(self):
        s = settings()
        first = text("release", "notes", s["APP_VERSION"] + ".md").splitlines()[0]
        self.assertIn("%s (build %s)" % (s["APP_VERSION"], s["APP_BUILD"]), first)

    def test_the_windows_feed_has_one_name(self):
        asked = settings()["WINDOWS_UPDATE_FEED_URL"]
        self.assertTrue(asked.startswith("https://") and asked.endswith("/releases/latest/download/" + FEED), asked)
        # What the app takes for the feed's name, what the build writes, what is put on the release,
        # and what the Mac's files wait for.
        self.assertIn('public const string FileName = "%s";' % FEED, text("Windows", "DUX", "Updates", "UpdateFeed.cs"))
        self.assertIn("Join-Path $Dist '%s'" % FEED, text("scripts", "build-windows.ps1"))
        self.assertIn("FEED_NAME=%s\n" % FEED, text("release", "publish-github-windows.sh"))
        self.assertIn("WINDOWS_FEED_NAME=%s\n" % FEED, text("release", "publish-github.sh"))
        self.assertIn("build/windows/dist/%s" % FEED, text(".github", "workflows", "windows.yml"))

    def test_the_mac_feed_has_one_name(self):
        name = settings()["PUBLIC_FEED_URL"].rsplit("/", 1)[-1]
        self.assertEqual(name, "appcast-macos.xml")
        self.assertIn("MAC_FEED_NAME=%s\n" % name, text("release", "publish-github-windows.sh"))
        self.assertIn("dist/%s" % name, text(".github", "workflows", "macos.yml"))

    def test_an_installer_has_one_name(self):
        # The app refuses an installer under another name than this; the build makes it; the release carries it.
        self.assertIn('$"dux-{appVersion}-windows-{architecture}.msi"', text("Windows", "DUX", "Updates", "UpdateFeed.cs"))
        build = text("scripts", "build-windows.ps1")
        self.assertIn('"dux-$version-windows-$arch.msi"', build)
        self.assertIn('"dux-windows-$arch.msi"', build)
        publish = text("release", "publish-github-windows.sh")
        self.assertIn('"dux-%s-windows-%s.msi" % (version, arch)', publish)
        self.assertIn('"dux-windows-%s.msi" % arch', publish)
        # Where the feed says an installer is: the release of the version's tag, as the Mac's archive.
        s = settings()
        self.assertEqual(s["PUBLIC_DOWNLOAD_URL_TEMPLATE"], "https://github.com/duckdb/dux/releases/download/{tag}/{file}")
        self.assertEqual(s["RELEASE_TAG_TEMPLATE"], "v{version}")

    def test_the_readme_links_to_files_a_release_has(self):
        links = set(re.findall(r"https://github\.com/duckdb/dux/releases/latest/download/([A-Za-z0-9._-]+)", text("README.md")))
        self.assertEqual(links, {"dux.dmg", "dux-windows-x64.msi", "dux-windows-arm64.msi"})
        self.assertIn('"dux.dmg"', text("release", "publish-github.sh"))


class TheInstallerIsForOnePerson(unittest.TestCase):
    """dux installs and updates without an administrator: nothing in the installer is for the whole computer."""

    def test_the_installer_writes_nothing_outside_the_account(self):
        wxs = text("Windows", "Installer", "DUX.wxs")
        self.assertIn('Scope="perUser"', wxs)
        self.assertNotIn("perMachine", wxs)
        roots = set(re.findall(r'<RegistryValue\s+Root="([A-Za-z]+)"', wxs)) | set(re.findall(r'<RegistryKey\s+Root="([A-Za-z]+)"', wxs))
        self.assertEqual(roots, {"HKCU"}, "the installer writes the registry outside the account's own part")
        folders = set(re.findall(r'<StandardDirectory\s+Id="([A-Za-z0-9]+)"', wxs))
        self.assertEqual(folders, {"LocalAppDataFolder", "ProgramMenuFolder"})
        for element in ("ServiceInstall", "ServiceControl", "Driver", "Environment ", "Impersonate=\"no\"", "Execute=\"deferred\"", "ALLUSERS"):
            self.assertNotIn(element, wxs, "the installer has %s: that asks for an administrator" % element.strip())
        # The program asks Windows for nothing either, and an update is run as the person.
        self.assertNotIn("requestedExecutionLevel", text("Windows", "DUX", "app.manifest"))
        updater = text("Windows", "DUX", "Updates", "Updater.cs")
        self.assertIn("/passive /norestart", updater)
        for word in ("runas", "RunAs", "-Verb"):
            self.assertNotIn(word, updater)


if __name__ == "__main__":
    unittest.main()
