"""Wave 2D routine failure-taxonomy mock scenarios (`--routine-repair`): delivery_failed with saved
Past run output, last_fire_error (didn't start), clean no_change run without output, wrong-profile
mismatch in default targeting researcher, and control_socket_no_answer trigger refusal.

    python3 -I -m unittest discover -s Tools/mock-hermes/tests -p test_routine_delivery.py
"""

from test_sending import MockCase, Socket, TOKEN


class RoutineRepairScenarios(MockCase):
    flags = ("--routine-repair",)

    def list_bot_routines(self, profile):
        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(40)
        self.next_id = 0
        result = self.rpc(ws, "cron.manage", {
            "action": "list", "profile": profile, "include_disabled": True,
        })["result"]
        return result["scoped"], {job["job_id"]: job for job in result["jobs"]}

    def test_api_server_serves_wave2d_jobs_with_timezones_and_saved_runs(self):
        status, body = self.call("GET", "/api/jobs?include_disabled=true", port=self.gateway)
        self.assertEqual(status, 200)
        jobs = {job["id"]: job for job in body["jobs"]}

        papers = jobs["job_papers"]
        self.assertEqual(papers["timezone"], "Europe/Zagreb")
        self.assertEqual(papers["deliver"], "telegram:481920")
        self.assertEqual(papers["last_status"], "delivery_failed")
        self.assertIsNone(papers["last_error"])
        self.assertIn("403 Forbidden", papers["last_delivery_error"])

        # Execution succeeded and output is saved in Past runs (18s).
        run_status, run_body = self.call("GET", "/api/cron/jobs/job_papers/runs")
        self.assertEqual(run_status, 200)
        self.assertEqual(len(run_body["runs"]), 1)
        run = run_body["runs"][0]
        self.assertIsNone(run["error"])
        self.assertEqual(run["ended_at"] - run["started_at"], 18)
        self.assertIn("3 papers summarized", run["preview"])

        # Didn't start (last_fire_error, no runs).
        index = jobs["job_index"]
        self.assertEqual(index["timezone"], "Europe/Zagreb")
        self.assertIn("Scheduler offline", index["last_fire_error"]["detail"])
        self.assertIsNone(index["last_delivery_error"])

        # Clean run without output (real Hermes writes last_status: ok + end_reason: cron_complete, 4s).
        quiet = jobs["job_nas_quiet"]
        self.assertEqual(quiet["last_status"], "ok")
        self.assertIsNone(quiet["last_error"])
        quiet_status, quiet_runs = self.call("GET", "/api/cron/jobs/job_nas_quiet/runs")
        self.assertEqual(quiet_status, 200)
        self.assertEqual(quiet_runs["runs"][0]["end_reason"], "cron_complete")
        self.assertNotIn("status", quiet_runs["runs"][0])
        self.assertEqual(quiet_runs["runs"][0]["message_count"], 0)
        self.assertIsNone(quiet_runs["runs"][0]["preview"])

        # Wrong profile: runs in default while tagged/targeted for researcher.
        wrong = jobs["job_wrong_profile"]
        self.assertTrue(wrong["name"].startswith("[bot:researcher]"))
        self.assertEqual(wrong["deliver"], "bot-chat:researcher")

    def test_backend_serves_bot_routines_and_control_socket_no_answer(self):
        scoped, researcher = self.list_bot_routines("researcher")
        self.assertEqual(scoped, "researcher")
        self.assertEqual(researcher["job_papers"]["last_status"], "delivery_failed")
        # Real Hermes cron.manage rows do not emit `timezone` (only GET /api/jobs does).
        self.assertNotIn("timezone", researcher["job_papers"])
        self.assertIn("403 Forbidden", researcher["job_papers"]["last_delivery_error"])
        self.assertIn("Scheduler offline", researcher["job_index"]["last_fire_error"]["detail"])
        self.assertEqual(researcher["job_nas_quiet"]["last_status"], "ok")

        # Profile-scoped Past runs for researcher keep inline Bot run (profile == researcher).
        status, body = self.call("GET", "/api/cron/jobs/job_papers/runs?profile=researcher")
        self.assertEqual(status, 200)
        self.assertEqual(body["runs"][0]["profile"], "researcher")
        self.assertIn("3 papers summarized", body["runs"][0]["preview"])

        quiet_status, quiet_body = self.call("GET", "/api/cron/jobs/job_nas_quiet/runs?profile=researcher")
        self.assertEqual(quiet_status, 200)
        self.assertEqual(quiet_body["runs"][0]["end_reason"], "cron_complete")
        self.assertEqual(quiet_body["runs"][0]["message_count"], 0)

        # Wrong-profile routine lives in default while targeting researcher.
        default_scoped, default_jobs = self.list_bot_routines("default")
        self.assertEqual(default_scoped, "default")
        self.assertIn("job_wrong_profile", default_jobs)
        self.assertEqual(default_jobs["job_wrong_profile"]["deliver"], "bot-chat:researcher")
        self.assertTrue(default_jobs["job_wrong_profile"]["name"].startswith("[bot:researcher]"))

        # control_socket_no_answer trigger refusal (503).
        status, refused = self.call("POST", "/api/cron/jobs/job_no_answer/trigger?profile=researcher", {})
        self.assertEqual(status, 503)
        self.assertEqual(refused["detail"], "gateway_unavailable: control_socket_no_answer")


class DefaultRoutines(MockCase):
    def test_default_seed_keeps_timezone_without_repair_only_jobs(self):
        status, body = self.call("GET", "/api/jobs?include_disabled=true", port=self.gateway)
        self.assertEqual(status, 200)
        jobs = {job["id"]: job for job in body["jobs"]}
        self.assertEqual(jobs["job_brief"]["timezone"], "Europe/Zagreb")
        self.assertNotIn("job_papers", jobs)

        ws = Socket(self.port, f"/api/ws?token={TOKEN}")
        self.addCleanup(ws.close)
        ws.sock.settimeout(40)
        self.next_id = 0
        rows = self.rpc(ws, "cron.manage", {
            "action": "list", "profile": "researcher", "include_disabled": True,
        })["result"]["jobs"]
        by_id = {row["job_id"]: row for row in rows}
        self.assertIn("job_digest", by_id)
        self.assertNotIn("timezone", by_id["job_digest"])
        self.assertNotIn("job_papers", by_id)


if __name__ == "__main__":
    import unittest
    unittest.main()
