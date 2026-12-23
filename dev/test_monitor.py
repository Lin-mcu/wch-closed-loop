"""Local loopback only; no board, driver, installed skill or external service."""
import json
import runpy
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import time
import unittest

CLI = Path(__file__).resolve().parents[1] / "scripts/wch-loop.ps1"


class IspWaitTest(unittest.TestCase):
    def test_resync_and_fragmented_reply(self):
        wait = runpy.run_path(str(CLI.with_name("isp_wait.py")))["wait_isp"]
        frames = iter([b"", bytes.fromhex("55 aa a1 00 02 00 82 16 00"),
                       b"noise\x55", bytes.fromhex("aa a1 00 02 00 82 16 3b")])
        sent = []
        uart = type("Fake", (), {"write": staticmethod(sent.append),
                                 "read": lambda self, n: next(frames)})()
        ready = []
        self.assertEqual(wait(uart, 1, ready=lambda: ready.append(len(sent))), "8216")
        self.assertEqual(ready, [1])
        self.assertEqual(len(sent), 4)
        for frame in sent:
            self.assertEqual(frame[:5], b"\x57\xab\xa1\x12\x00")
            self.assertEqual(sum(frame[2:-1]) & 255, frame[-1])

    def test_application_output(self):
        wait = runpy.run_path(str(CLI.with_name("isp_wait.py")))["wait_isp"]
        chunks = iter([b"[DA", b"TA] 123"])
        uart = type("Text", (), {"write": lambda self, data: None,
                                 "read": lambda self, n: next(chunks)})()
        with self.assertRaisesRegex(TimeoutError, "Possible APP output"):
            wait(uart, 3, iter(range(4)).__next__)

    def test_ready_prompt_from_child(self):
        # Real PowerShell process runner, simulated UART, no serial driver.
        with tempfile.TemporaryDirectory(prefix="isp wait ") as folder:
            root = Path(folder)
            (root / "isp_wait.py").write_bytes(CLI.with_name("isp_wait.py").read_bytes())
            (root / "serial.py").write_text("""
import time
class Serial:
    def __init__(self, *args, **kwargs): pass
    def __enter__(self): return self
    def __exit__(self, *args): pass
    def reset_input_buffer(self): pass
    def write(self, data): pass
    def read(self, size):
        if not __import__('pathlib').Path('fast').exists():
            time.sleep(.6)
        return bytes.fromhex('55 aa a1 00 02 00 82 16 3b')
""")
            command = """
. '.\\scripts\\lib\\common.ps1'
function Log($msg) { Write-Host $msg }
$ispPromptFile = 'FOLDER\\prompt.json'
$runDir = 'FOLDER\\20261223_000000_abcdef'
$ispPort = 'FAKE'
$Action = 'probe'
$r = Invoke-Exe (Get-Command python.exe).Source @('isp_wait.py','FAKE','2','ready') 5 'FOLDER' 'FOLDER\\ready' 'PORT READY' -PromptMeta @{timeout_s=2;attempt=1;mode='power_on'}
Write-Host $r.text
exit $r.code
""".replace("FOLDER", str(root).replace("'", "''"))
            proc = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
                                   "-Command", command], cwd=CLI.parents[1], capture_output=True, timeout=12)
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            self.assertEqual(proc.stdout.split(), [b"PORT", b"READY", b"8216"])

            prompt = root / "prompt.json"
            data = json.loads(prompt.read_text())
            self.assertEqual(data["run_id"], "20261223_000000_abcdef")
            self.assertEqual(data["status"], "waiting")
            self.assertEqual(data["port"], "FAKE")
            (root / "fast").touch()
            (root / "ready").unlink()
            prompt.unlink()
            proc = subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass",
                                   "-Command", command], cwd=CLI.parents[1], capture_output=True, timeout=12)
            self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
            self.assertEqual(proc.stdout.split(), [b"8216"])
            self.assertFalse(prompt.exists())

    def test_timeout(self):
        wait = runpy.run_path(str(CLI.with_name("isp_wait.py")))["wait_isp"]
        uart = type("Silent", (), {"write": lambda self, data: None,
                                   "read": lambda self, n: b""})()
        with self.assertRaisesRegex(TimeoutError, "jumper"):
            wait(uart, 2, iter(range(4)).__next__)


class MonitorTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="wch monitor ")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.profile = self.root / ".wch-loop/profile.json"
        self.profile.parent.mkdir()

    def invoke(self, *args):
        return subprocess.run(["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File",
                               CLI, *args, "-ProjectDir", self.root], stdout=subprocess.PIPE,
                              stderr=subprocess.STDOUT, timeout=25)

    def test_init(self):
        (self.root / "Makefile").touch()
        result = self.invoke("init")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertFalse(self.profile.exists())
        self.assertEqual(self.invoke("init", "-Save").returncode, 0)
        self.assertEqual(json.loads(self.profile.read_text())["build"]["cmd"], "make")
        self.assertEqual(self.invoke("init", "-Save").returncode, 2)

    def test_output_paths(self):
        self.assertEqual(self.invoke("doctor", "-Task", "base").returncode, 0)
        self.assertTrue((self.root / ".wch-loop/reports/env_report.json").exists())
        self.profile.write_text(json.dumps({"monitor": {"cmd": "echo READY"}}))
        self.assertEqual(self.invoke("monitor", "-ReportsDir", "custom logs").returncode, 0)
        self.assertTrue((self.root / "custom logs/latest.json").exists())
        blocked = self.invoke("monitor", "-ReportsDir", CLI.parent)
        self.assertNotEqual(blocked.returncode, 0)
        self.assertIn(b"Output inside Skill", blocked.stdout)

    def test_serial_handoff(self):
        root = self.root
        (root / "serial_capture.py").write_bytes(CLI.with_name("serial_capture.py").read_bytes())
        (root / "serial.py").write_text("""
class SerialException(Exception): pass
class Serial:
    attempts = 0
    def __init__(self, *args, **kwargs):
        Serial.attempts += 1
        if Serial.attempts == 1: raise SerialException("port busy")
        self.payload = b'READY'
    def __enter__(self): return self
    def __exit__(self, *args): pass
    @property
    def in_waiting(self): return len(self.payload)
    def read(self, n):
        out, self.payload = self.payload, b''
        return out
""")
        (root / "settings.json").write_text(json.dumps({
            "isp_handoff": True, "seconds": .05, "expect": {"contains": "READY"}}))
        proc = subprocess.run(["python", "serial_capture.py", ".", "FAKE"], cwd=root,
                              capture_output=True, timeout=5)
        self.assertEqual(proc.returncode, 0, proc.stdout + proc.stderr)
        self.assertEqual(json.loads((root / "acceptance.json").read_text())["verdict"], "PASS")

    def test_legacy_outputs(self):
        (self.root / "reports/runs").mkdir(parents=True)
        (self.root / "wch-loop.profile.json").write_text(json.dumps({"monitor": {"cmd": "echo READY"}}))
        self.assertEqual(self.invoke("monitor").returncode, 0)
        self.assertTrue((self.root / "reports/latest.json").exists())

    def network(self, tcp):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM if tcp else socket.SOCK_DGRAM) as sock:
            sock.bind(("127.0.0.1", 0))
            address = sock.getsockname()
            sock.settimeout(12)
            if tcp:
                sock.listen()
            else:
                sock.close()
            self.profile.write_text(json.dumps({"serial": {"port":"INVALID"}, "monitor": dict(
                name="wifi", type="tcp" if tcp else "udp", host=address[0], port=1,
                bind=address[0], seconds=4, stop_on_success=True, expect_regex="READY")}))
            (self.root / "wch-loop.local.json").write_text(json.dumps({"monitor":{"port":address[1]}}))
            stop = threading.Event()

            def feed():
                if tcp:
                    with sock.accept()[0] as conn:
                        conn.sendall(b"RE")
                        time.sleep(.05)
                        conn.sendall(b"ADY")
                else:
                    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as tx:
                        while not stop.wait(.05):
                            tx.sendto(b"READY", address)

            worker = threading.Thread(target=feed, daemon=True)
            worker.start()
            try:
                result = self.invoke("monitor")
                self.assertEqual(result.returncode, 0, result.stdout)
                latest = json.loads((self.root / ".wch-loop/reports/latest.json").read_text())
                data = json.loads(Path(latest["run_json"]).read_text())
                self.assertTrue(data["steps"]["monitor"]["data"]["asserted"])
                self.assertFalse(data["full_loop"])
                self.assertEqual(data["steps"]["serial"]["status"], "SKIPPED")
                run_dir = Path(data["run_dir"])
                self.assertIn(b"READY", (run_dir / "monitor.bin").read_bytes())
                self.assertIn("READY", (run_dir / "monitor.log").read_text(encoding="utf-8"))
            finally:
                stop.set()
                worker.join(1)

    def test_init_multiple_bins_and_validation(self):
        (self.root / "Makefile").touch()
        (self.root / "a.bin").write_bytes(b"a")
        (self.root / "b.bin").write_bytes(b"b")
        result = self.invoke("init", "-Save")
        self.assertEqual(result.returncode, 0, result.stdout)
        saved = json.loads(self.profile.read_text())
        self.assertIsNone(saved["build"]["bin"])
        self.assertEqual(self.invoke("monitor", "-SkipMonitor").returncode, 2)
        self.profile.write_text(json.dumps({"monitor": {"type": "tcp", "seconds": 1}}))
        missing = self.invoke("monitor")
        self.assertEqual(missing.returncode, 2)
        self.assertIn(b"monitor tcp needs host and port", missing.stdout)
        self.profile.write_text(json.dumps({"monitor": {
            "type": "serial", "port": "COM1", "expect": {"regex": "A"}, "expect_regex": "B"}}))
        conflict = self.invoke("monitor")
        self.assertEqual(conflict.returncode, 2)
        self.assertIn(b"Conflicting", conflict.stdout)

    def test_tcp(self):
        self.network(True)

    def test_udp(self):
        self.network(False)

    def test_empty_command(self):
        self.profile.write_text(json.dumps({"monitor":{"cmd":"exit /b 0"}}))
        result = self.invoke("monitor")
        self.assertEqual(result.returncode, 1)
        self.assertIn(b"no output", result.stdout)

    def test_resource_lock(self):
        self.profile.write_text(json.dumps({"monitor":{"type":"ble","cmd":"powershell -NoProfile -Command Start-Sleep 4 & echo READY"}}))
        child = subprocess.Popen(["powershell","-NoProfile","-ExecutionPolicy","Bypass","-File",CLI,
                                  "monitor","-ProjectDir",self.root], stdout=subprocess.DEVNULL)
        for _ in range(100):
            if list(self.root.glob(".wch-loop/reports/runs/*/env_report.json")):
                break
            time.sleep(.05)
        second = self.invoke("monitor")
        self.assertEqual(child.wait(20), 0)
        self.assertIn(b"Resource busy", second.stdout)
        self.assertNotEqual(second.returncode, 0)


if __name__ == "__main__":
    unittest.main()
