import argparse
import json
import os
from pathlib import Path
import shlex
import signal
import subprocess
import time

ROOT = Path(__file__).resolve().parent.parent
LOGS = ROOT / ".build/ci"


def run(command, log, timeout=1800):
    pipeline = shlex.join(map(str, command)) + " 2>&1 | tee " + shlex.quote(str(LOGS / log))
    if command[0] == "xcodebuild":
        pipeline += " | xcbeautify"
    # pipefail propagates compiler, log writer and formatter failures.
    process = subprocess.Popen(["/bin/bash", "-o", "pipefail", "-c", pipeline], cwd=ROOT, start_new_session=True)
    try:
        code = process.wait(timeout=timeout)
    except (subprocess.TimeoutExpired, KeyboardInterrupt):
        os.killpg(process.pid, signal.SIGTERM)
        try:
            process.wait(timeout=10)
        except subprocess.TimeoutExpired:
            os.killpg(process.pid, signal.SIGKILL)
            process.wait()
        raise
    if code:
        raise subprocess.CalledProcessError(code, command)


def macros():
    run(["swift", "test", "--filter", "LaunchTaskKitMacrosTests"], "macro-tests.log")


def ios():
    run(["xcodebuild", "-version"], "xcode.log")
    run(["swift", "--version"], "swift.log")
    simctl = ["xcrun", "simctl"]
    devices = json.loads(subprocess.check_output(
        [*simctl, "list", "devices", "available", "--json"]
    ))["devices"]
    candidates = [device for runtime, items in devices.items() if "iOS" in runtime for device in items]
    if not candidates:
        raise RuntimeError("No available iOS Simulator")
    device = next((item for item in candidates if item["state"] == "Booted"), candidates[0])
    udid = device["udid"]
    run([*simctl, "bootstatus", udid, "-b"], "simulator.log", timeout=240)
    run([
        "xcodebuild", "test", "-scheme", "LaunchTaskKit",
        "-destination", f"platform=iOS Simulator,id={udid}",
        "-derivedDataPath", LOGS / "DerivedData",
        "-only-testing:LaunchTaskKitTests", "-skipMacroValidation",
        "-parallel-testing-enabled", "NO",
        "-resultBundlePath", LOGS / f"Tests-{time.time_ns()}.xcresult",
        "CODE_SIGNING_ALLOWED=NO",
    ], "ios-tests.log")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Run LaunchTaskKit tests.")
    parser.add_argument("suite", choices=["macros", "ios"])
    args = parser.parse_args()
    LOGS.mkdir(parents=True, exist_ok=True)
    {"macros": macros, "ios": ios}[args.suite]()
