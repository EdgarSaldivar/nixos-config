"""Offline tests for the aggregate-only acquisition report."""

from contextlib import redirect_stderr, redirect_stdout
import io
import json
import subprocess
import unittest
from unittest.mock import patch

import acquisition_readiness as report


def count_output(value):
    return "".join(f"{table}\t{value}\n" for table in report.TABLES)


class AcquisitionReadinessTest(unittest.TestCase):
    def test_fixed_read_only_snapshot_query_and_no_connection_argument(self):
        with patch.object(report.subprocess, "run", return_value=subprocess.CompletedProcess(
                args=[], returncode=0, stdout=count_output(2), stderr="")) as run:
            self.assertEqual(report.collect_counts(), {table: 2 for table in report.TABLES})
        args, kwargs = run.call_args
        self.assertEqual(args[0][0], "psql")
        self.assertIn("-X", args[0])
        self.assertIn("-w", args[0])
        self.assertNotIn("-c", args[0])
        self.assertNotIn("-d", args[0])
        self.assertEqual(kwargs["input"], report.QUERY)
        self.assertIn("REPEATABLE READ, READ ONLY", report.QUERY)
        self.assertEqual(report.QUERY.count("count(*)"), len(report.TABLES))
        self.assertTrue(kwargs["capture_output"])

    def test_positive_counts_never_grant_readiness(self):
        output = io.StringIO()
        with patch.object(report, "collect_counts", return_value={table: 7 for table in report.TABLES}), \
                redirect_stdout(output):
            self.assertEqual(report.main(), 0)
        result = json.loads(output.getvalue())
        self.assertEqual(result["readiness"], "blocked")
        self.assertEqual(result["counts"], {table: 7 for table in report.TABLES})
        self.assertEqual({blocker["code"] for blocker in result["blockers"]}, {
            "acquisition_egress_not_declared", "integrations_unverified",
            "request_flow_unverified", "library_destination_unverified",
        })

    def test_zero_counts_are_inventory_not_a_readiness_signal(self):
        self.assertEqual(report.parse_counts(count_output(0)),
                         {table: 0 for table in report.TABLES})

    def test_rejects_missing_duplicate_and_nonaggregate_output(self):
        valid = count_output(1)
        for output in (
            valid.splitlines(keepends=True)[1:],
            [valid, "download_clients\t3\n"],
            [valid, "book_requests\tprivate row\n"],
            [valid.replace("library_folders\t1", "library_folders\t-1")],
        ):
            with self.subTest(output=output):
                with self.assertRaises(ValueError):
                    report.parse_counts("".join(output))

    def test_psql_error_details_are_not_exposed(self):
        secret = "sensitive connection detail"
        with patch.object(report.subprocess, "run", return_value=subprocess.CompletedProcess(
                args=[], returncode=1, stdout="", stderr=secret)), \
                redirect_stdout(io.StringIO()) as output, \
                redirect_stderr(io.StringIO()) as errors:
            self.assertEqual(report.main(), 1)
        self.assertEqual(output.getvalue(), "")
        self.assertNotIn(secret, errors.getvalue())


if __name__ == "__main__":
    unittest.main()
