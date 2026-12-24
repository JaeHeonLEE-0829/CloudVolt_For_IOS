import unittest

from trial_builds import old_trials, plan, should_retry


def jobs(build="cancelled", publish="skipped", end="15:06:15", runner="", steps=()):
    return [
        {"name": "Reuse the .ipa built by the PR", "conclusion": "success"},
        {
            "name": "Build versioned unsigned .ipa",
            "conclusion": build,
            "runner_name": runner,
            "steps": list(steps),
            "created_at": "2026-12-24T14:51:14Z",
            "completed_at": f"2026-12-24T{end}Z",
        },
        {"name": "Publish GitHub Release", "conclusion": publish},
    ]


class TrialBuildTests(unittest.TestCase):
    def test_plan(self):
        tags = ["v1.0.9", "v1.0.31", "v1.0.4", "test-1.0.31-b128", "v2.0-rc1"]
        self.assertEqual(plan([], tags, 130), ("1.0.31", "test-1.0.31-b130"))
        self.assertEqual(plan(["test-1.0.31-b128"], tags, 130), ("1.0.31", "test-1.0.31-b130"))
        self.assertIsNone(plan(["v1.0.31"], tags, 130))

    def test_old_trials_never_picks_an_official_release(self):
        trials = [{"tagName": f"test-1.0.31-b{n}", "isPrerelease": True} for n in range(95, 112)]
        others = [
            {"tagName": "v1.0.1", "isPrerelease": False},
            {"tagName": "v1.0.2", "isPrerelease": True},
            {"tagName": "test-1.0.31-b1", "isPrerelease": False},
            {"tagName": "test-notes", "isPrerelease": True},
        ]
        self.assertEqual(old_trials(others + trials), ["test-1.0.31-b96", "test-1.0.31-b95"])
        self.assertEqual(old_trials(others + trials[:15]), [])
        self.assertEqual(old_trials(others, keep=0), [])

    def test_retry_only_when_no_mac_was_given(self):
        self.assertTrue(should_retry(jobs(), 1))
        self.assertTrue(should_retry(jobs(build="failure"), 12))
        self.assertFalse(should_retry(jobs(), 13))
        self.assertFalse(should_retry(jobs(publish="cancelled"), 1))
        self.assertFalse(should_retry(jobs(end="14:54:14"), 1))
        self.assertFalse(should_retry(jobs(build="failure", runner="GitHub Actions 1"), 1))
        self.assertFalse(should_retry(jobs(build="failure", steps=[{"name": "Set up job"}]), 1))
        self.assertFalse(should_retry(jobs(build="success", publish="success"), 1))
        self.assertFalse(should_retry(jobs(build="skipped"), 1))


if __name__ == "__main__":
    unittest.main()
