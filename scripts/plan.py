"""Plan only official stable/beta release tags; never run upstream workflows."""
import json
import re
import subprocess
import os

VERSION = re.compile(r"v(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-beta\.(0|[1-9]\d*))?\Z")


def key(tag):
    m = VERSION.fullmatch(tag)
    if not m:
        return None
    return (*map(int, m.groups()[:3]), m[4] is None, int(m[4] or 0))


def plan(upstream, candidates):
    accepted = {"stable": [], "canary": []}
    for release in upstream:
        tag = release["tag_name"]
        version = key(tag)
        if not version or release["draft"] or not release.get("published_at"):
            continue
        lane = "stable" if version[3] else "canary"
        if release["prerelease"] != (lane == "canary"):
            continue
        accepted[lane].append(tag)
    # An existing draft is immutable to this automation; never overwrite or downgrade a lane.
    result = []
    for lane, tags in accepted.items():
        if not tags:
            continue
        latest = max(tags, key=key)
        seen = [key(r["tag_name"].removeprefix("candidate-")) for r in candidates if r["tag_name"].startswith("candidate-")]
        if any(v is not None and v[3] == key(latest)[3] and v >= key(latest) for v in seen):
            continue
        result.append({"lane": lane, "tag": latest, "version": latest[1:]})
    return result


def releases(repo):
    pages = json.loads(subprocess.check_output(["gh", "api", "--paginate", "--slurp", f"repos/{repo}/releases?per_page=100"], encoding="utf-8"))
    return [item for page in pages for item in page]


if __name__ == "__main__":
    matrix = plan(releases("gelenmedya/rustyfiles"), releases("Himpq/rustyfiles"))
    print(json.dumps(matrix))
    with open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8") as out:
        print("matrix=" + json.dumps({"include": matrix}, separators=(",", ":")), file=out)
        print("has_work=" + str(bool(matrix)).lower(), file=out)
