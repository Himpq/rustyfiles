import unittest
from plan import plan, key


def release(tag, *, draft=False, prerelease=False):
    return {"tag_name": tag, "draft": draft, "prerelease": prerelease, "published_at": "2027-01-01"}


class PlanTests(unittest.TestCase):
    def test_latest_release_per_lane(self):
        items = [release("v1.3.5"), release("v1.3.6-beta.4", prerelease=True), release("v1.3.6-beta.10", prerelease=True), release("v2.0.0", draft=True), release("v9.0.0-nightly.20270101", prerelease=True), release("v9.0.0-beta.1")]
        self.assertEqual([r["tag"] for r in plan(items, [])], ["v1.3.5", "v1.3.6-beta.10"])

    def test_draft_and_older_versions_skipped(self):
        items = [release("v1.3.5"), release("v1.3.6-beta.4", prerelease=True)]
        existing = [release("candidate-v1.3.6-beta.4", draft=True), release("candidate-v1.4.0", draft=True)]
        self.assertEqual(plan(items, existing), [])

    def test_no_bad_tags(self):
        for tag in ("v01.2.3", "v1.2.3-beta.01", "v1.2.3/../x", "v1.2.3+metadata", "v1.2.3\n"):
            self.assertIsNone(key(tag))


if __name__ == "__main__":
    unittest.main()
