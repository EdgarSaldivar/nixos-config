"""Offline shell tests for the registrar embedded in the manifest (stdlib only)."""

import os
from pathlib import Path
import shlex
import subprocess
import tempfile
import unittest


MANIFEST = (
    Path(__file__).resolve().parents[2]
    / "hosts/nixos/minas-tirith/manifests/vpn-deluge-books.yaml"
)
COOKIE = "COOKIE_SENTINEL_do_not_log"
ECHO = "RESPONSE_SENTINEL_do_not_log"
STDERR = "STDERR_SENTINEL_do_not_log"


def embedded_script(name):
    lines = MANIFEST.read_text().splitlines()
    start = lines.index(f"  {name}: |") + 1
    script = []
    for line in lines[start:]:
        if line and not line.startswith("    "):
            break
        script.append(line[4:])
    return "\n".join(script) + "\n"


MOCKS = r'''
curl() {
  printf 'call\n' >> "$TEST_TMP.calls"
  printf '%s\n' "$@" > "$TEST_TMP.argv"
  cat > "$TEST_TMP.config"
  cat "$TEST_TMP.body"
  printf ' %s' "$MOCK_HTTP"
  printf '%s\n' "$MOCK_STDERR" >&2
  return "$MOCK_RC"
}
date() { printf '600000\n'; }
sleep() {
  printf '%s\n' "$1" >> "$TEST_TMP.sleeps"
  count=$(wc -l < "$TEST_TMP.sleeps")
  [ "$count" -lt "$MOCK_SLEEPS" ] || exit 0
}
'''


class RegistrarTests(unittest.TestCase):
    def setUp(self):
        self.anchor = tempfile.NamedTemporaryFile(prefix="mam-test-")
        self.addCleanup(self.cleanup_files)
        self.ip = "198.51.100.8"
        (self.path("ip")).write_text(self.ip)
        (self.path("cookie")).write_text(COOKIE)
        self.marker = self.path("marker")

    def cleanup_files(self):
        for name in ("ip", "cookie", "marker", "body", "calls", "argv", "config", "sleeps"):
            self.path(name).unlink(missing_ok=True)
        self.anchor.close()

    def path(self, name):
        return Path(f"{self.anchor.name}.{name}")

    def script(self, name):
        script = embedded_script(name)
        for source, target in (
            ("/shared/ip", "ip"),
            ("/shared/.mam-registered-ip", "marker"),
            ("/run/secrets/session-cookie", "cookie"),
        ):
            script = script.replace(source, shlex.quote(str(self.path(target))))
        return script

    def run_registrar(self, body, http="200", rc=0, sleeps=1):
        for name in ("calls", "argv", "config", "sleeps"):
            (self.path(name)).unlink(missing_ok=True)
        (self.path("body")).write_text(body)
        result = subprocess.run(
            ["/bin/sh"],
            input=MOCKS + self.script("register.sh"),
            text=True,
            capture_output=True,
            timeout=5,
            env={
                **os.environ,
                "TEST_TMP": self.anchor.name,
                "MOCK_HTTP": http,
                "MOCK_RC": str(rc),
                "MOCK_STDERR": f"{STDERR} {COOKIE} {ECHO}",
                "MOCK_SLEEPS": str(sleeps),
            },
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stderr, "")
        for secret in (COOKIE, ECHO, STDERR):
            self.assertNotIn(secret, result.stdout + result.stderr)
        if (self.path("argv")).exists():
            # Cookie travels only on stdin; one bounded request per attempt.
            self.assertEqual(
                (self.path("argv")).read_text().splitlines(),
                ["--config", "-", "--write-out", " %{http_code}"],
            )
            self.assertEqual(
                (self.path("config")).read_text(),
                f'cookie = "mam_id={COOKIE}"\n'
                'url = "https://t.myanonamouse.net/json/dynamicSeedbox.php"\n'
                "silent\nshow-error\nconnect-timeout = 15\nmax-time = 45\n",
            )
        return result.stdout

    def assert_failure(self, body, code, http="200", rc=0):
        self.marker.unlink(missing_ok=True)
        output = self.run_registrar(body, http=http, rc=rc)
        self.assertIn(f"code={code}", output)
        self.assertIn("registration failed; retrying in 5s", output)
        self.assertNotIn("registered new exit IP", output)
        self.assertFalse(self.marker.exists())
        self.assertEqual((self.path("calls")).read_text(), "call\n")
        return output

    def test_shell_syntax(self):
        for name in ("register.sh", "registered.sh"):
            result = subprocess.run(
                ["/bin/sh", "-n"], input=embedded_script(name),
                text=True, capture_output=True, timeout=5,
            )
            self.assertEqual(result.returncode, 0, result.stderr)

    def test_exact_existing_success_forms(self):
        for body in ('{"Success":true}', '{"success":true}', "No Change", "no change"):
            with self.subTest(body=body):
                self.marker.unlink(missing_ok=True)
                output = self.run_registrar(f"{body}\n{COOKIE} {ECHO}\n")
                self.assertEqual(output, "[mam-registrar] registered new exit IP\n")
                self.assertEqual(self.marker.read_bytes(), self.ip.encode())
                self.assertEqual((self.path("calls")).read_text(), "call\n")
                self.assertEqual((self.path("sleeps")).read_text(), "30\n")

    def test_unknown_and_nonmatching_success_stay_fail_closed(self):
        for body in ("", "<html>login</html>", '{"Success":false}',
                     '{"Success": true}', '{"SUCCESS":true}', "No change"):
            with self.subTest(body=body):
                self.assert_failure(f"{body}\n{COOKIE} {ECHO}", "unexpected_response")

    def test_redacted_application_hints(self):
        for body, code in (
            ("Session expired", "session_expired"),
            ("Session has expired", "session_expired"),
            ("Session cookie expired", "session_expired"),
            ("Invalid session", "session_invalid"),
            ("Session cookie is invalid", "session_invalid"),
            ("Session cookie is not valid", "session_invalid"),
            ("Network restriction", "network_restricted"),
            ("IP not in allowed range", "network_restricted"),
            ("IP is not in allowed range", "network_restricted"),
            ("Too many requests", "throttled"),
            ("Rate limit exceeded", "throttled"),
        ):
            with self.subTest(body=body):
                output = self.assert_failure(
                    f'{{"Error":"{body}: {COOKIE} {ECHO}"}}', code,
                )
                self.assertEqual(
                    output.splitlines()[0],
                    f"[mam-registrar] registration failed (http=200; code={code})",
                )

    def test_http_errors_and_redirects_never_succeed(self):
        for http in ("100", "301", "401", "403", "429", "500", "503"):
            for body in ('{"Success":true}', '{"success":true}', "No Change", "no change"):
                with self.subTest(http=http, body=body):
                    output = self.assert_failure(
                        f"{body}\n{COOKIE} {ECHO}",
                        "throttled" if http == "429" else "http_error", http=http,
                    )
                    self.assertIn(f"http={http};", output)
        self.assert_failure("Session expired", "session_expired", http="403")
        self.assert_failure("IP not allowed", "network_restricted", http="403")

    def test_transport_failures_override_success_and_hints(self):
        for rc in (6, 7, 22, 28, 35, 60):
            with self.subTest(rc=rc):
                output = self.assert_failure(
                    f'{{"Success":true}} Session expired {COOKIE} {ECHO}',
                    "transport", http="200", rc=rc,
                )
                self.assertIn(f"curl_exit={rc}", output)
        self.assert_failure("", "transport", http="000", rc=28)

    def test_untrusted_status_is_not_logged(self):
        for http in ("", "000", "200x", f"200\n{COOKIE} {ECHO}"):
            with self.subTest(http=http):
                self.assert_failure('{"Success":true}', "invalid_http_status", http=http)

    def test_failure_preserves_stale_marker_and_backoff(self):
        self.marker.write_text("198.51.100.7")
        self.run_registrar(f"{COOKIE} {ECHO}", sleeps=8)
        self.assertEqual(self.marker.read_text(), "198.51.100.7")
        self.assertEqual(
            (self.path("sleeps")).read_text(), "5\n10\n20\n40\n80\n160\n300\n300\n",
        )
        self.assertEqual((self.path("calls")).read_text(), "call\n" * 8)

    def test_refresh_failure_preserves_matching_marker(self):
        self.marker.write_text(self.ip)
        output = self.run_registrar("Session expired")
        self.assertIn("periodic refresh", output)
        self.assertIn("code=session_expired", output)
        self.assertEqual(self.marker.read_text(), self.ip)

    def test_invalid_ip_makes_no_request(self):
        for ip in ("", "212.56.", "999.1.2.3"):
            with self.subTest(ip=ip):
                (self.path("ip")).write_text(ip)
                self.assertEqual(self.run_registrar(""), "")
                self.assertFalse((self.path("calls")).exists())
                self.assertFalse(self.marker.exists())

    def test_health_requires_marker_and_matching_ip(self):
        for marker, ip, expected in (
            (None, self.ip, 1), ("", self.ip, 1),
            ("198.51.100.7", self.ip, 1), (self.ip, self.ip, 0),
            (self.ip, "", 0), (None, "", 1),
        ):
            with self.subTest(marker=marker, ip=ip):
                self.marker.unlink(missing_ok=True)
                if marker is not None:
                    self.marker.write_text(marker)
                (self.path("ip")).write_text(ip)
                result = subprocess.run(
                    ["/bin/sh"], input=self.script("registered.sh"),
                    text=True, capture_output=True, timeout=5,
                )
                self.assertEqual(result.returncode, expected, result.stderr)


if __name__ == "__main__":
    unittest.main()
