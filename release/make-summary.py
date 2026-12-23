#!/usr/bin/python3
"""Writes release-macos.json, the summary of what release/release-local.sh made: the tag, the
files with their checksums, the notarization submissions, which DuckDB is inside.

    make-summary.py <out> <tag> <version> <build> <feed url> <commit> <dirty 0|1> <dry run 0|1>
                    <notary log> <manifest> <file>...

A file is listed by its name, the one it gets on the release. Two names that differ only in
capitals are refused: on GitHub they are one name (release/fixed-names.sh).
RELEASE_SNAPSHOT=1 in the environment marks a snapshot.
"""
import hashlib, json, os, sys, time


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


def entry(path):
    return {"name": os.path.basename(path), "bytes": os.path.getsize(path), "sha256": sha256(path)}


def main():
    out, tag, version, build, feed_url, commit, dirty, dry_run, notary_log, manifest_path = sys.argv[1:11]
    files = sys.argv[11:]
    notarization = {}
    if os.path.isfile(notary_log):
        with open(notary_log, encoding="utf-8") as f:
            for line in f:
                what, submission, status = line.split()
                notarization[what] = {"submissionId": submission, "status": status}
    with open(manifest_path, encoding="utf-8") as f:
        manifest = json.load(f)
    listed = [entry(p) for p in files]
    names = [f["name"] for f in listed]
    if len(set(n.lower() for n in names)) != len(names):
        sys.exit("error: two files of one name: %s" % ", ".join(names))
    summary = {
        "platform": "macos",
        "tag": tag,
        "version": version,
        "build": build,
        "feedUrl": feed_url,
        "distributable": dry_run == "0",
        "snapshot": os.environ.get("RELEASE_SNAPSHOT") == "1",
        "files": listed,
        "notarization": notarization,
        "duckdb": manifest.get("duckdb"),
        "commit": commit + ("+uncommitted" if dirty == "1" else ""),
        "builtAt": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }
    with open(out, "w", encoding="utf-8") as f:
        json.dump(summary, f, indent=2)
        f.write("\n")


if __name__ == "__main__":
    main()
