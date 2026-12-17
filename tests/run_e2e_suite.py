#!/usr/bin/env python3
"""
SkyDriver v3.3.4 Comprehensive 32-Case End-to-End Automated Test Suite
- Tests BOTH Mode 1 (event-layer rewrite) and Mode 2 (kernel virtual HID) against a test target app
- Covers all 4 CGEvent injection paths (HID, Session, AnnotatedSession, PostToPid),
  all 4 EventSourceStateIDs (NULL, HID, Combined, Private), locked/unlocked f42 tags,
  pre-spoofed f41=0 w/ missing f87, double/right/middle clicks, drag, line/pixel/zero-delta scroll,
  ASCII, Shift-upper, nav keys, Esc, modifiers, Cmd+A, Chinese (kc=0 & kc!=0), Emoji surrogate pair.
- Clears the target event log before each mode pass, harvests & strictly validates every line.
- Environment overrides: SKYDRIVER_E2E_TARGET_APP (process name, default SkyDriverTestDemo),
  SKYDRIVER_E2E_TARGET_LOG (target event log path, default /tmp/skydriver_testdemo_events.log).
"""
import json
import os
import re
import socket
import subprocess
import sys
import time

SOCK_PATH = "/tmp/skydriver.sock"
TARGET_LOG = os.environ.get("SKYDRIVER_E2E_TARGET_LOG", "/tmp/skydriver_testdemo_events.log")
TARGET_APP = os.environ.get("SKYDRIVER_E2E_TARGET_APP", "SkyDriverTestDemo")
SD_BIN    = "/Applications/SkyDriver.app/Contents/MacOS/SkyDriver"


def rpc(obj):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(5.0)
    s.connect(SOCK_PATH)
    s.sendall((json.dumps(obj) + "\n").encode())
    chunks = []
    while True:
        b = s.recv(16384)
        if not b:
            break
        chunks.append(b)
        if b.endswith(b"\n"):
            break
    s.close()
    return json.loads(b"".join(chunks).decode())


def find_target_pid():
    out = subprocess.check_output(["pgrep", "-x", TARGET_APP]).decode().strip().splitlines()
    if not out:
        raise RuntimeError(f"{TARGET_APP} is not running")
    return int(out[0])


def analyze_log(path):
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        lines = [ln.rstrip("\n") for ln in f if ln.strip()]

    stats = {
        "total_lines": len(lines),
        "pass_hw": 0,
        "alert_synth": 0,
        "warn_f42": 0,
        "warn_nof87": 0,
        "ax_noevent": 0,
        "mock_buttons": 0,
        "sent_msgs": [],
        "bad_lines": [],
        "esc_pass": 0,
        "scroll_pass": 0,
        "right_click_pass": 0,
        "other_click_pass": 0,
        "drag_pass": 0,
        "dbl_click_pass": 0,
        "unicode_pass": 0,
        "sysdef_pass": 0,
        "vhid_dev_ids": set(),
    }

    for ln in lines:
        if "[✅硬件/放行]" in ln:
            stats["pass_hw"] += 1
            m_f41 = re.search(r"f41=(\d+)", ln)
            m_f42 = re.search(r"f42=(\S+)", ln)
            m_f87 = re.search(r"f87=(0x[0-9a-fA-F]+)", ln)
            if m_f87:
                stats["vhid_dev_ids"].add(m_f87.group(1))
            if (m_f41 and m_f41.group(1) != "0") or (m_f42 and m_f42.group(1) != "0"):
                stats["bad_lines"].append("PASS_WITH_BAD_FIELD: " + ln)
            if "key=Esc(kc=53)" in ln:
                stats["esc_pass"] += 1
            if "Scroll(" in ln:
                stats["scroll_pass"] += 1
            if "RightDown" in ln:
                stats["right_click_pass"] += 1
            if "OtherDown" in ln:
                stats["other_click_pass"] += 1
            if "LeftDrag" in ln:
                stats["drag_pass"] += 1
            if "(2x)" in ln:
                stats["dbl_click_pass"] += 1
            if "SystemDefined" in ln:
                stats["sysdef_pass"] += 1
            if any(f'key="{ch}"' in ln for ch in ("测", "试", "通", "过", "汉", "🚀", "OK")):
                stats["unicode_pass"] += 1
        elif "[🚨合成/告警]" in ln:
            stats["alert_synth"] += 1
            stats["bad_lines"].append(ln)
        elif "[⚠️带f42标记]" in ln:
            stats["warn_f42"] += 1
            stats["bad_lines"].append(ln)
        elif "[⚠️无f87" in ln or "无硬件设备ID" in ln:
            stats["warn_nof87"] += 1
            stats["bad_lines"].append(ln)
        elif "AX/无事件" in ln:
            stats["ax_noevent"] += 1
        if "[🎯控件触发]" in ln:
            stats["mock_buttons"] += 1
        if "[💬模拟发送]" in ln:
            stats["sent_msgs"].append(ln)

    stats["vhid_dev_ids"] = sorted(stats["vhid_dev_ids"])
    return stats, lines


def run_pass(mode_key, target_pid):
    print(f"\n==================== PASS: {mode_key} ====================")
    st_before = rpc({"cmd": "status"})
    rpc({"cmd": "mode", "mode": mode_key})
    time.sleep(0.25)

    out_file = f"/tmp/sd_e2e_{mode_key}.txt"
    try:
        os.remove(out_file)
    except FileNotFoundError:
        pass
    t0 = time.time()
    proc = subprocess.run(
        ["open", "-n", "-W", "/Applications/SkyDriver.app", "--args", "--e2e-test", str(target_pid), out_file],
        capture_output=True, text=True, timeout=45
    )
    elapsed = time.time() - t0
    runner_out = ""
    if os.path.exists(out_file):
        with open(out_file, "r", encoding="utf-8", errors="replace") as f:
            runner_out = f.read().strip()
            print(runner_out)
    if proc.stderr.strip():
        print("STDERR:", proc.stderr.strip())
    if proc.returncode != 0:
        raise RuntimeError(f"e2e runner failed rc={proc.returncode}")

    time.sleep(0.35)
    st_after = rpc({"cmd": "status"})
    stats, lines = analyze_log(TARGET_LOG)
    stats["split_stuck"] = ("splitMouseStuck=1" in runner_out)
    stats["orphan_stuck"] = ("orphanWatchdogStuck=1" in runner_out)
    m_tun = re.search(r"E2E_SESSION_TUNNEL tagged=(\d+) untagged=(\d+)", runner_out)
    stats["session_tagged"] = int(m_tun.group(1)) if m_tun else 0
    stats["session_untagged"] = int(m_tun.group(2)) if m_tun else -1

    delta_m1 = st_after["counts"]["mode1Rewrite"] - st_before["counts"]["mode1Rewrite"]
    delta_m2 = st_after["counts"]["mode2aVhid"] - st_before["counts"]["mode2aVhid"]
    delta_uni = st_after["counts"]["unicodePassthrough"] - st_before["counts"]["unicodePassthrough"]

    print(f"[{mode_key}] Elapsed={elapsed:.2f}s | SkyDriver delta: mode1Rewrite=+{delta_m1} mode2aVhid=+{delta_m2} unicodePassthrough=+{delta_uni}")
    print(f"[{mode_key}] target log: total={stats['total_lines']} pass_hw={stats['pass_hw']} "
          f"alert_synth={stats['alert_synth']} warn_f42={stats['warn_f42']} warn_nof87={stats['warn_nof87']} "
          f"buttons={stats['mock_buttons']} esc={stats['esc_pass']} scroll={stats['scroll_pass']} "
          f"right={stats['right_click_pass']} other={stats['other_click_pass']} drag={stats['drag_pass']} "
          f"dbl={stats['dbl_click_pass']} unicode={stats['unicode_pass']} sysdef={stats['sysdef_pass']}")
    print(f"[{mode_key}] Observed HID dev IDs: {stats['vhid_dev_ids']}")
    for sm in stats["sent_msgs"]:
        print(f"[{mode_key}] Sent: {sm}")
    if stats["bad_lines"]:
        print(f"[{mode_key}] BAD LINES ({len(stats['bad_lines'])}):")
        for bl in stats["bad_lines"][:20]:
            print("  !!", bl)
    return stats


def main():
    target_pid = find_target_pid()
    st0 = rpc({"cmd": "status"})
    orig_mode = st0["mode"]
    print("SkyDriver initial status:", json.dumps({
        k: st0[k] for k in ("pid", "mode", "tapLevel", "tapReady", "mirror", "mode2a")
    }, ensure_ascii=False))

    ok = True
    try:
        s1 = run_pass("mode1", target_pid)
        s2 = run_pass("mode2a", target_pid)
        for name, st in (("mode1", s1), ("mode2a", s2)):
            if st["alert_synth"] != 0 or st["warn_f42"] != 0 or st["warn_nof87"] != 0 or st["bad_lines"]:
                ok = False
                print(f"FAIL [{name}]: found alerts/warnings!")
            if (st["pass_hw"] < 60 or st["mock_buttons"] < 3 or st["esc_pass"] < 4 or
                st["right_click_pass"] < 1 or st["other_click_pass"] < 1 or
                st["dbl_click_pass"] < 1 or st["scroll_pass"] < 3 or
                st["unicode_pass"] < 6 or st["sysdef_pass"] < 4 or not st["sent_msgs"]):
                ok = False
                print(f"FAIL [{name}]: missing expected functional coverage!")
            if name == "mode2a" and (st["split_stuck"] or st["orphan_stuck"]):
                ok = False
                print(f"FAIL [mode2a]: stuck-button safety regression! split={st['split_stuck']} orphan={st['orphan_stuck']}")
            if st["session_tagged"] < 4 or st["session_untagged"] != 0:
                ok = False
                print(f"FAIL [{name}]: Session f42 tunnel leak! tagged={st['session_tagged']} untagged={st['session_untagged']}")
    finally:
        rpc({"cmd": "mode", "mode": orig_mode})
        print(f"\nRestored SkyDriver mode -> {orig_mode}")

    print("\nFINAL_E2E_VERDICT=" + ("ALL_PASS" if ok else "FAILED"))
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
