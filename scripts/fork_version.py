"""Only retag an official beta as a strictly newer fork revision. Do not change stable version precedence."""
import pathlib
import re
import sys
import tomllib

OFFICIAL = re.compile(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-beta\.(0|[1-9]\d*))?\Z")


def allowed(official, target):
    m = OFFICIAL.fullmatch(official)
    if m is None:
        return False
    if m[4] is None:
        return target == official
    return target == official or re.fullmatch(re.escape(official) + r"\.himpq\.[1-9]\d*", target) is not None


def bump(root, official, target):
    if not allowed(official, target):
        raise ValueError("invalid official/fork version pair")
    mf = root / "Cargo.toml"
    raw = mf.read_text(encoding="utf-8")
    ws = tomllib.loads(raw)["workspace"]
    if ws["package"]["version"] != official:
        raise ValueError("official source version mismatch")
    if official == target:
        return
    members = set()
    for member in ws["members"]:
        pkg = tomllib.loads((root / member / "Cargo.toml").read_text(encoding="utf-8"))["package"]
        if pkg.get("version") == {"workspace": True}:
            members.add(pkg["name"])
        else:
            raise ValueError(f"workspace member has independent version: {member}")
    lock = root / "Cargo.lock"
    old = lock.read_text(encoding="utf-8")
    packages = tomllib.loads(old)["package"]
    internal = {pkg["name"] for pkg in packages if pkg["name"] in members and pkg["version"] == official and "source" not in pkg}
    if internal != members:
        raise ValueError(f"missing workspace lock entries: {members - internal}")
    # Match only local package sections, never external deps or their resolutions.
    blocks = old.split("[[package]]")
    replaced = set()
    for i in range(1, len(blocks)):
        data = tomllib.loads("[[package]]" + blocks[i])["package"][0]
        if data["name"] in internal and data["version"] == official and "source" not in data:
            blocks[i], n = re.subn(r"(?m)^version = " + re.escape('"' + official + '"') + r"$", 'version = "' + target + '"', blocks[i], count=1)
            if n != 1:
                raise ValueError("unexpected lock format")
            replaced.add(data["name"])
    if replaced != internal:
        raise ValueError("workspace lock mismatch")
    new = "[[package]]".join(blocks)
    # Exact-name / version dependency references, if any. Normally workspace names are unambiguous.
    for name in members:
        new = new.replace('"' + name + ' ' + official + '"', '"' + name + ' ' + target + '"')
    # Validate all external package records remain equal.
    after = tomllib.loads(new)["package"]
    if [p for p in packages if "source" in p] != [p for p in after if "source" in p]:
        raise ValueError("external dependency changed")
    raw, n = re.subn(r"(?m)^version = " + re.escape('"' + official + '"') + r"$", 'version = "' + target + '"', raw, count=1)
    if n != 1 or tomllib.loads(raw)["workspace"]["package"]["version"] != target:
        raise ValueError("workspace manifest mismatch")
    mf.write_text(raw, encoding="utf-8", newline="\n")
    lock.write_text(new, encoding="utf-8", newline="\n")


if __name__ == "__main__":
    bump(pathlib.Path(sys.argv[1]), sys.argv[2], sys.argv[3])
