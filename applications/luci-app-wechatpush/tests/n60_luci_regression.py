import fcntl
import os
import shutil
import pathlib
import select
import json
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[3]
HELPER = ROOT / "applications/luci-app-wechatpush/root/usr/libexec/wechatpush-call"
DAEMON = ROOT / "applications/luci-app-wechatpush/root/usr/share/wechatpush/wechatpush"
DIAG = ROOT / "applications/luci-app-mwan3/luasrc/controller/mwan3.lua"


class WeChatPushTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        root = pathlib.Path(work.name)
        self.data = root / "data"
        self.data.mkdir()
        self.locks = root / "locks"
        self.locks.mkdir()
        self.api = root / "api"
        self.api.mkdir()
        self.logs = root / "logs"
        self.writes = root / "writes"
        self.started = root / "started"
        self.gate = root / "gate"
        self.mode = root / "oui-mode"
        self.mode.write_text("2\n")
        self.sed = shutil.which("gsed") or shutil.which("sed")
        self.script = HELPER.read_text().replace("/tmp/wechatpush", str(self.data))
        self.script = self.script.replace("/usr/share/wechatpush/api", str(self.api))
        self.script = self.script.replace("/var/lock", str(self.locks))
        self.env = dict(os.environ, TEST_LOGS=str(self.logs), TEST_WRITES=str(self.writes),
                        TEST_GATE=str(self.gate), TEST_STARTED=str(self.started),
                        TEST_OUI_MODE=str(self.mode), TEST_SED=self.sed)
        # Bash POSIX mode accepts the shipped BusyBox shell syntax.
        self.shell = r"""
uci() { cat "$TEST_OUI_MODE"; }
sed() { "$TEST_SED" "$@"; }
logger() {
    printf '%s\n' "$*" >> "$TEST_LOGS"
    if [ -n "$TEST_DONE" ]; then
        case "$*" in *' op=down_oui result='*) printf '%s\n' "$*" > "$TEST_DONE" ;; esac
    fi
}
fetch() {
    local out="$1"
    printf '%s\n' "$out" >> "$TEST_WRITES"
    if [ "$FETCH_MODE" = hold ] || [ "$FETCH_MODE" = oui_hold ]; then
        printf 'started\n' > "$TEST_STARTED"
        read -r permission < "$TEST_GATE"
    fi
    case "$FETCH_MODE" in
        failure) printf partial > "$out"; return 7 ;;
        empty) : > "$out"; return ;;
        html) printf '%s\n' '<html>service unavailable</html>' > "$out" ;;
        plain_error) printf '%s\n' '404 Not Found' > "$out" ;;
        partial_page) printf '%s\n' 'https://example.test/api' '<html>service unavailable</html>' > "$out" ;;
        shipped) cat "$TEST_SHIPPED" > "$out" ;;
        oui|oui_hold)
            printf '%s\n' '011111     (base 16)        Apple Inc' \
                '022222     (base 16)        Example Company' > "$out" ;;
        *) printf '%s\n' 'https://example.test/api' > "$out" ;;
    esac
}
curl() {
    while [ "$#" -gt 0 ]; do
        if [ "$1" = --output ] || [ "$1" = -o ]; then fetch "$2"; return $?; fi
        shift
    done
    return 22
}
wget() {
    while [ "$#" -gt 0 ]; do
        if [ "$1" = -O ]; then fetch "$2"; return $?; fi
        shift
    done
    return 22
}
mv() {
    [ "$FETCH_MODE" != publish ] || return 1
    command mv "$@"
}
flock() {
    # Mutate the lock state of the passed inherited descriptor.
    python3 -c 'import fcntl, sys; fcntl.flock(int(sys.argv[1]), fcntl.LOCK_EX | fcntl.LOCK_NB)' "$2" 2>/dev/null
}
""" + self.script

    def invoke(self, action, family="", mode="ok", **env):
        return subprocess.run(["bash", "--posix", "-c", self.shell, "helper", action, family],
                              env=dict(self.env, FETCH_MODE=mode, **env), capture_output=True,
                              timeout=10)

    def test_manual_and_automatic_paths_publish(self):
        for action, family in (("update_ip_list", "ipv4"), ("auto_update_ip_list", "ipv6")):
            with self.subTest(action=action):
                result = self.invoke(action, family)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue((self.api / (family + ".list")).exists())
                self.assertEqual((self.api / (family + ".list")).read_text(),
                                 "https://example.test/api\n")

    def test_failure_and_retry_preserve_existing_list(self):
        dest = self.api / "ipv4.list"
        dest.write_text("original\n")
        for mode in ("failure", "empty", "publish"):
            with self.subTest(mode=mode):
                result = self.invoke("update_ip_list", "ipv4", mode)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertEqual(dest.read_text(), "original\n")
                self.assertEqual(list(self.api.iterdir()), [dest])
        self.assertEqual(self.invoke("update_ip_list", "ipv4").returncode, 0)
        self.assertEqual(dest.read_text(), "https://example.test/api\n")

    def test_successful_http_error_response_keeps_original_list(self):
        dest = self.api / "ipv4.list"
        for mode in ("html", "plain_error", "partial_page"):
            with self.subTest(mode=mode):
                dest.write_text("previous.example.test\n")
                self.assertEqual(self.invoke("update_ip_list", "ipv4", mode).returncode, 1)
                self.assertEqual(dest.read_text(), "previous.example.test\n")
        self.assertEqual(self.logs.read_text().count("result=invalid_list"), 3)
        for family in ("ipv4", "ipv6"):
            with self.subTest(family=family):
                shipped = HELPER.parents[1] / "share/wechatpush/api" / (family + ".list")
                self.assertEqual(self.invoke("update_ip_list", family, "shipped",
                                             TEST_SHIPPED=str(shipped)).returncode, 0)
                self.assertEqual((self.api / (family + ".list")).read_bytes(), shipped.read_bytes())

    def test_parallel_refreshes_never_share_candidate(self):
        for path in (self.started, self.gate):
            os.mkfifo(path)
        dest = self.api / "ipv4.list"
        dest.write_text("previous\n")
        with open(self.started, "rb", buffering=0, opener=lambda p, f: os.open(p, os.O_RDWR | os.O_NONBLOCK)) as started:
            with subprocess.Popen(
                ["bash", "--posix", "-c", self.shell, "helper", "auto_update_ip_list", "ipv4"],
                env=dict(self.env, FETCH_MODE="hold"), stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            ) as pending:
                try:
                    self.assertTrue(select.select([started], [], [], 5)[0])
                    self.assertEqual(started.read(8), b"started\n")
                    self.assertEqual(dest.read_text(), "previous\n")
                    self.assertEqual(self.invoke("update_ip_list", "ipv4").returncode, 1)
                    self.assertEqual(self.invoke("update_ip_list", "ipv6").returncode, 0)
                    self.assertEqual(dest.read_text(), "previous\n")
                finally:
                    with open(self.gate, "wb", opener=lambda p, f: os.open(p, os.O_RDWR)) as gate:
                        gate.write(b"publish\n")
                    try:
                        pending.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        pending.kill()
                        raise
                self.assertEqual(pending.returncode, 0)
        self.assertEqual(dest.read_text(), "https://example.test/api\n")
        self.assertIn("result=busy", self.logs.read_text())
        self.assertEqual(len(self.writes.read_text().splitlines()), 2)
        self.assertEqual(sorted(p.name for p in self.api.iterdir()), ["ipv4.list", "ipv6.list"])

    def test_background_url_lookup_retries_the_correct_family_on_success(self):
        getip = DAEMON.read_text()
        getip = getip[getip.index("function get_refreshed_host_ip()"):getip.index("# 获取接口信息")]
        getip = getip.replace("/usr/libexec/wechatpush-call", "update_api")
        getip = getip.replace("/usr/share/wechatpush/api", str(self.api))
        for family, address in (("ipv4", "198.51.100.2"), ("ipv6", "2001:db8::42")):
            with self.subTest(family=family):
                for available in (address, ""):
                    for other in ("ipv4", "ipv6"):
                        (self.api / (other + ".list")).write_text("old.example.test\n")
                    shell = r"""
rand() { echo 1; }
curl() {
    printf '%s\n' "${*: -1}" >> "$TRACE"
    case "$*" in
        *old.example.test|*bad.example.test|*third.example.test) return 1 ;;
        *new.example.test) [ -z "$ADDRESS" ] || printf '%s\n' "$ADDRESS" ;;
        *fourth.example.test) printf '%s\n' '192.0.2.100' ;;
    esac
}
update_api() {
    [ "$1" = "auto_update_ip_list" ] && [ "$2" = "$FAMILY" ] || exit 91
    printf '%s\n' bad.example.test new.example.test third.example.test fourth.example.test > "$API_DIR/$2.list"
}
""" + getip + '\ngetip "host$FAMILY"'
                    result = subprocess.run(["bash", "-c", shell], env=dict(
                        self.env, API_DIR=str(self.api), FAMILY=family, ADDRESS=available,
                        TRACE=str(self.writes),
                        auto_update_ip_list="1", logfile=str(self.logs)),
                        capture_output=True, text=True, timeout=10)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(json.loads(result.stdout)["IP"], available)
                    attempts = self.writes.read_text().splitlines()
                    self.assertEqual(attempts[:3], ["old.example.test"] * 3)
                    expected = ["bad.example.test", "new.example.test"]
                    if not available:
                        expected.append("third.example.test")
                    self.assertEqual(attempts[3:], expected)
                    self.writes.unlink()
                    other = "ipv4" if family == "ipv6" else "ipv6"
                    self.assertEqual((self.api / (other + ".list")).read_text(), "old.example.test\n")

    def test_oui_background_failures_keep_previous_database(self):
        dest = self.data / "oui_base.txt"
        dest.write_text("original\n")
        os.utime(dest, (100, 100))
        done = self.data / "done"
        os.mkfifo(done)
        for mode, expected in (("failure", b"download_failed"), ("empty", b"publish_failed")):
            with self.subTest(mode=mode):
                with open(done, "rb", buffering=0,
                          opener=lambda p, f: os.open(p, os.O_RDWR | os.O_NONBLOCK)) as waiter:
                    # An accepted background request reports failures via the service log.
                    self.assertEqual(self.invoke("down_oui", mode=mode,
                                                 TEST_DONE=str(done)).returncode, 0)
                    self.assertTrue(select.select([waiter], [], [], 5)[0])
                    self.assertIn(expected, waiter.read(4096))
                # Wait for the worker to close its descriptor after emitting
                # the result, so the second attempt starts after teardown.
                with (self.locks / "wechatpush-oui.lock").open("rb") as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX)
                self.assertEqual(dest.read_text(), "original\n")

    def test_oui_mode_change_rejects_stale_result_and_builds_new_mode(self):
        dest = self.data / "oui_base.txt"
        dest.write_text("previous\n")
        os.utime(dest, (100, 100))
        self.mode.write_text("1\n")
        done = self.data / "done"
        for path in (self.started, self.gate, done):
            os.mkfifo(path)

        def open_fifo(path):
            return open(path, "rb", buffering=0,
                        opener=lambda name, flags: os.open(name, os.O_RDWR | os.O_NONBLOCK))

        with open_fifo(self.started) as started, open_fifo(done) as waiter:
            self.assertEqual(self.invoke("down_oui", mode="oui_hold",
                                         TEST_DONE=str(done)).returncode, 0)
            try:
                self.assertTrue(select.select([started], [], [], 5)[0])
                self.assertEqual(started.read(8), b"started\n")
                self.mode.write_text("2\n")
            finally:
                with open(self.gate, "wb", opener=lambda name, flags: os.open(name, os.O_RDWR)) as gate:
                    gate.write(b"publish\n")

            self.assertTrue(select.select([waiter], [], [], 5)[0])
            first_result = waiter.read(4096)
            with (self.locks / "wechatpush-oui.lock").open("rb") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertIn(b"mode_changed", first_result)
            self.assertEqual(dest.read_text(), "previous\n")

            self.assertEqual(self.invoke("down_oui", mode="oui",
                                         TEST_DONE=str(done)).returncode, 0)
            self.assertTrue(select.select([waiter], [], [], 5)[0])
            self.assertIn(b"result=updated", waiter.read(4096))
            with (self.locks / "wechatpush-oui.lock").open("rb") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertIn("Example Company", dest.read_text())
            self.assertEqual(self.invoke("down_oui").returncode, 2)

            self.mode.write_text("1\n")
            self.assertEqual(self.invoke("down_oui", mode="oui",
                                         TEST_DONE=str(done)).returncode, 0)
            self.assertTrue(select.select([waiter], [], [], 5)[0])
            self.assertIn(b"result=updated", waiter.read(4096))
            with (self.locks / "wechatpush-oui.lock").open("rb") as lock:
                fcntl.flock(lock, fcntl.LOCK_EX)
            self.assertNotIn("Example Company", dest.read_text())

    def test_fresh_oui_preserves_rpc_code(self):
        (self.data / "oui_base.txt").write_text("#mode=2\nfresh\n")
        result = self.invoke("down_oui")
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertFalse(self.writes.exists())


class MwanDiagnosticsTests(unittest.TestCase):
    def test_missing_network_device_and_optional_config(self):
        lua = r"""
module = function() end
package.preload["luci.sys"] = function() return {exec = function() error("Unexpected command") end} end
package.preload["luci.util"] = function() return {shellquote = function(value) return value end} end
getmetatable("").__mod = function(fmt, args) return string.format(fmt, table.unpack(args)) end
local invoked = {}
io.popen = function(value)
    table.insert(invoked, value)
    return { read = function() end, close = function() end }
end
local track_ips
package.preload["luci.model.uci"] = function() return {cursor = function()
    return {foreach = function() end, get = function() return track_ips end}
end} end
package.preload["luci.model.network"] = function() return {init = function()
    return {get_network = function(_, key)
        if key == "no_device" then return {get_interface = function() return nil end} end
        if key == "normal" then return {get_interface = function() return
            {name = function() return "eth0" end} end} end
    end}
end} end
package.preload["luci.i18n"] = function() return {translatef = string.format} end
local messages = {}
luci = {http = {
    prepare_content = function(value) assert(value == "text/plain") end,
    write = function(value) table.insert(messages, value) end
}}
nixio = {syslog = function(level, value) assert(level == "debug"); assert(value:find("mwan3")) end}
package.preload["nixio"] = function() return nixio end
dofile(arg[1])
for _, name in ipairs({"no_network", "no_device", "normal"}) do
    messages = {}
    diagnosticsData(name, "unknown")
    local value = table.concat(messages)
    if name == "normal" then
        assert(value == "Unknown task", value)
    else
        assert(value:find("There is no physical or virtual device", 1, true), value)
    end
end
for _, task in ipairs({"check_rules", "check_routes"}) do
    messages = {}
    diagnosticsData("normal", task)
    assert(table.concat(messages):find("No mwan3 configuration", 1, true))
end
messages = {}
diagnosticsData("normal", "ping_trackips")
assert(table.concat(messages):find("No tracking Hosts", 1, true))
assert(#invoked == 0)
track_ips = "198.51.100.2"
diagnosticsData("normal", "ping_trackips")
assert(#invoked == 1 and invoked[1]:find("198.51.100.2", 1, true))
"""
        result = subprocess.run(["lua", "-", str(DIAG)], input=lua, text=True,
                                capture_output=True, timeout=5)
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
