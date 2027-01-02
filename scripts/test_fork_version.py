import unittest
from fork_version import allowed

class ForkVersionTests(unittest.TestCase):
    def test_beta_revisions(self):
        self.assertTrue(allowed("1.3.6-beta.4", "1.3.6-beta.4.himpq.1"))
        self.assertTrue(allowed("1.3.6-beta.4", "1.3.6-beta.4.himpq.100"))
        self.assertFalse(allowed("1.3.6-beta.4", "1.3.6-beta.5"))
        self.assertFalse(allowed("1.3.6-beta.4", "1.3.6-beta.4.himpq.01"))
        self.assertFalse(allowed("1.3.6-beta.4", "1.3.6-beta.4+fork"))
    def test_stable_immutable(self):
        self.assertTrue(allowed("1.3.6", "1.3.6"))
        self.assertFalse(allowed("1.3.6", "1.3.6.himpq.1"))
        self.assertFalse(allowed("1.3.6", "1.3.6+himpq.1"))

if __name__ == "__main__": unittest.main()
