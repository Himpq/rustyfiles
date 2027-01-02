import unittest
from plan import plan, key


def release(tag, *, draft=False, prerelease=False):
    return {"tag_name": tag, "draft": draft, "prerelease": prerelease, "published_at": "2027-01-01"}


class PlanTests(unittest.TestCase):
    def test_latest_release_per_lane(self):
        items = [release("v1.3.4"), release("v1.3.5"), release("v1.3.6-beta.4", prerelease=True), release("v1.3.6-beta.10", prerelease=True), release("v2.0.0", draft=True), release("v9.0.0-nightly.20270101", prerelease=True), release("v9.0.0-beta.1")]
        self.assertEqual([r["tag"] for r in plan(items, [])], ["v1.3.5", "v1.3.6-beta.10"])

    def test_draft_and_older_versions_skipped(self):
        items = [release("v1.3.4"), release("v1.3.5"), release("v1.3.6-beta.4", prerelease=True)]
        existing = [release("candidate-v1.3.6-beta.4", draft=True), release("candidate-v1.4.0", draft=True)]
        self.assertEqual([r["version"] for r in plan(items, existing)], ["1.3.5", "1.3.6-beta.4.himpq.1"])
        published = [release("v1.3.5"), release("v1.3.6-beta.4.himpq.1", prerelease=True)]
        self.assertEqual(plan(items, published), [])
        self.assertEqual(plan(items + [release("v1.3.6-beta.5", prerelease=True)], published)[0]["version"], "1.3.6-beta.5.himpq.1")
        self.assertLess(key("v1.3.6-beta.4"), key("v1.3.6-beta.4.himpq.1"))
        self.assertLess(key("v1.3.6-beta.4.himpq.99"), key("v1.3.6-beta.5"))
        self.assertIsNone(key("v1.3.6-beta.4.himpq.1", upstream=True))
        self.assertEqual([r["version"] for r in plan(items, [], minimum="v1.3.6-beta.4")], ["1.3.6-beta.4.himpq.1"])

    def test_no_bad_tags(self):
        for tag in ("v01.2.3", "v1.2.3-beta.01", "v1.2.3/../x", "v1.2.3+metadata", "v1.2.3\n"):
            self.assertIsNone(key(tag))


if __name__ == "__main__":
    unittest.main()
