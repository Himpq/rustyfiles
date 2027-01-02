"""Plan only official stable/beta release tags; never run upstream workflows."""
import json
import re
import subprocess
import os

VERSION = re.compile(r"v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-beta\.(0|[1-9]\d*)(?:\.himpq\.([1-9]\d*))?)?\Z")


def key(tag, *, upstream=False):
    m = VERSION.fullmatch(tag)
    if not m or (upstream and m[5] is not None):
        return None
    return (*map(int, m.groups()[:3]), m[4] is None, int(m[4] or 0), int(m[5] or 0))


def plan(upstream, candidates, minimum=None):
    accepted = {"stable": [], "canary": []}
    for release in upstream:
        tag = release["tag_name"]
        version = key(tag, upstream=True)
        if not version or release["draft"] or not release.get("published_at"):
            continue
        lane = "stable" if version[3] else "canary"
        if release["prerelease"] != (lane == "canary"):
            continue
        accepted[lane].append(tag)
    # A candidate-* draft is not a published release. Only production v* tags affect the updater.
    # Stable release versions are immutable. A same-beta fork revision sorts between the original beta and the next upstream beta.
    result = []
    for lane, tags in accepted.items():
        if not tags:
            continue
        latest = max(tags, key=key)
        if minimum is not None and key(latest) < key(minimum):
            continue
        target = latest if lane == "stable" else latest + ".himpq.1"
        seen = [key(r["tag_name"]) for r in candidates if not r["draft"] and r.get("published_at")]
        if any(v is not None and v[3] == key(target)[3] and v >= key(target) for v in seen):
            continue
        baseline = latest if lane == "canary" else max((t for t in tags if key(t) < key(latest)), key=key, default=None)
        if baseline is None:
            continue  # No verified older production base for the rollback test.
        result.append({"lane": lane, "tag": latest, "version": target[1:], "baseline": baseline})
    return result


def releases(repo):
    pages = json.loads(subprocess.check_output(["gh", "api", "--paginate", "--slurp", f"repos/{repo}/releases?per_page=100"], encoding="utf-8"))
    return [item for page in pages for item in page]


if __name__ == "__main__":
    matrix = plan(releases("gelenmedya/rustyfiles"), releases("Himpq/rustyfiles"), minimum="v1.3.6-beta.4")
    print(json.dumps(matrix))
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        print("matrix=" + json.dumps({"include": matrix}, separators=(",", ":")), file=out)
        print("has_work=" + str(bool(matrix)).lower(), file=out)
