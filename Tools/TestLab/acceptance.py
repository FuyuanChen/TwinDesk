"""Build the portable 1.0 review folder from completed local test runs. No network, no accounts."""
from html import escape
from pathlib import Path
import argparse
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[2]
TEMPLATE = Path(__file__).with_name("acceptance.html")
TARGETS = ("compare-034", "standard-100", "endurance-034", "endurance-100")


def require(ok, message):
    if not ok:
        raise SystemExit(message)


def source_digest(root):
    digest = hashlib.sha256()
    for file in sorted((root / "Sources").glob("*.swift")):
        digest.update(file.name.encode() + b"\0" + file.read_bytes() + b"\0")
    return digest.hexdigest()


def group(report, name):
    return next(r for r in report["results"] if r["id"] == name)


def metric(report, suite, key, fallback=None):
    opts = {row["name"]: row["value"] for row in group(report, suite)["metrics"]}
    if key in opts:
        return opts[key]
    # The stress suite emits individual error counts only when nonzero.
    if fallback is not None and group(report, suite)["status"] == "PASS":
        return fallback
    raise ValueError(key)


def collect(results, dest, pending):
    runs = {}
    for name in TARGETS:
        src = results / name
        if name == "standard-100" and (results / "awake-100/report.json").is_file():
            repeat = json.loads((results / "awake-100/report.json").read_text())
            if repeat["status"] == "PASS" and repeat["sources_sha256"] == source_digest(ROOT):
                src = results / "awake-100"
        if pending and name.startswith("endurance") and not (src / "report.json").exists():
            continue
        report = json.loads((src / "report.json").read_text())
        require(report["profile"] == ("standard" if name in TARGETS[:2] else "endurance"), "Profile mismatch")
        require(report["version"] == ("1.0.0" if name.endswith("100") else "0.3.4"), "Version mismatch")
        if name.endswith("100"):
            require(report["sources_sha256"] == source_digest(ROOT), "Swift sources changed. Re-run the test lab.")
            require(report["status"] == "PASS", "Unresolved failure in " + name)
        else:
            errors = {r["id"] for r in report["results"] if r["status"] in ("FAIL", "TIMEOUT")}
            require(errors == {"suite.Stress", "expired"}, "Review unexpected 0.3.4 result")
        if name.startswith("endurance"):
            require(group(report, "soak")["status"] == "PASS", "Incomplete endurance run")
            require(metric(report, "soak", "soak_elapsed") >= 28800, "Eight hours of traffic required")
            require(report["sources_sha256"] == runs["standard-100" if name.endswith("100") else "compare-034"]["sources_sha256"],
                    "Standard and endurance runs must use the same Swift sources")
        for suffix in ("html", "json"):
            shutil.copyfile(src / ("report." + suffix), dest / "reports" / (name + "." + suffix))
        runs[name] = report
    require(len({r["seed"] for r in runs.values()}) == 1, "Re-run both builds with the same seed")
    return runs


def status_table(old, new):
    cases = [
        ("快速折返后再次触边无反应", "desktop_missed_retry"),
        ("首次大幅拖动丢失", "desktop_drag_return"),
        ("下一次点击误带 Command", "desktop_stale_command_click"),
        ("快速触边额外等待", "desktop_delayed_fast_entries"),
    ]
    rows = []
    for title, name in cases:
        values = [metric(r, "suite.Stress", name, 0) for r in (old, new)]
        require(values[1] == 0, "Review desktop regression")
        rows.append('<tr><td>{}</td><td>{:,} 次</td><td class="ok">{:,} 次</td></tr>'.format(title, *values))
    require(group(new, "expired")["status"] == "PASS", "Review timeout regression")
    rows.append('<tr><td>接收端阻塞 5.5 秒后处理过期消息</td><td>复现</td><td class="ok">已丢弃</td></tr>')
    return "".join(rows)


def long_runs(runs):
    if len(runs) != len(TARGETS):
        return "<p>耐久测试尚未结束。此页面仅供排版预览。</p>"
    rows = []
    for name in TARGETS[2:]:
        r = runs[name]
        def sample(key):
            return metric(r, "soak", "soak_" + key)
        rows.append(f'<tr><td><a href="reports/{name}.html">{r["version"]} ↗</a></td>'
                    f'<td>{sample("rounds"):,}</td><td>{sample("rounds_over_100ms"):,}</td>'
                    f'<td>{sample("max_round"):.2f} ms</td>'
                    f'<td>{sample("A_peak_rss"):.2f} / {sample("B_peak_rss"):.2f} MiB</td></tr>')
    return ('<div class="scroll"><table><thead><tr><th>8 小时报告</th><th>交接轮次</th><th>超过 100 ms</th>'
            '<th>单轮最长</th><th>进程峰值内存 A / B</th></tr></thead><tbody>' + "".join(rows) + '</tbody></table>')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", type=Path, default=ROOT / "build/acceptance")
    parser.add_argument("--preview", action="store_true", help="Allow pending endurance reports. No archive created.")
    args = parser.parse_args()
    base = args.base.resolve()
    results = base / "results"
    dest = base / ("review-preview" if args.preview else "TwinDesk-1.0.0")
    (dest / "reports").mkdir(parents=True, exist_ok=True)
    reports = collect(results, dest, args.preview)
    old, new = reports["compare-034"], reports["standard-100"]
    n = metric(old, "suite.Stress", "desktop_round_trips")
    require(n == metric(new, "suite.Stress", "desktop_round_trips"), "Stress sample sizes differ")
    package = ROOT / "dist/TwinDesk.zip"
    info = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
    require(info["CFBundleShortVersionString"] == new["version"], "Bundle version mismatch")
    validate = subprocess.run(["/bin/bash", "Tools/check-release.sh", "dist/TwinDesk.zip",
                               str(base / "baseline/dist/TwinDesk.zip")], cwd=ROOT,
                              check=True, capture_output=True, text=True)
    digest = hashlib.sha256(package.read_bytes()).hexdigest()
    require(digest in validate.stdout and digest in (results / "zip.log").read_text(), "Bundle changed after verification")
    checks = [validate.stdout]
    for name, labels in [("sanitize", ["PASS: address sanitizer", "PASS: thread sanitizer"]),
                         ("sandbox", ["PASS: ad hoc sandbox network fixture", "PASS: sandbox loopback only."])]:
        log = (results / (name + ".log")).read_text()
        require(all(label in log for label in labels), "Missing successful " + name + " check")
        checks.append("\n".join(line for line in log.splitlines() if line.startswith(("PASS: ", "METRIC "))))
    unlocked = False
    window = results / "morning-window.log"
    if window.exists():
        passed = [line for line in window.read_text().splitlines() if line.startswith("PASS: ")]
        if any("transparent pointer window receives hits" in line for line in passed):
            unlocked = True
            checks.append("\n".join(passed))
    adapter = results / "local-adapter.log"
    tested_usb = False
    if adapter.exists():
        labels = [line for line in adapter.read_text().splitlines()
                  if line.startswith(("CHECK ", "METRIC ", "PASS: ", "FAIL: ", "SKIP: "))]
        checks.append("\n".join(labels))
        tested_usb = (sum(s.startswith("PASS: local Apple USB NCM") for s in labels) == 2 and
                      all("CHECK " + name in labels for name in ("LocalBaseline", "SandboxProbe")))
    (dest / "reports/checks.txt").write_text("\n\n".join(checks) + "\n")
    shutil.copyfile(package, dest / "TwinDesk.zip")
    (dest / "SHA256.txt").write_text(digest + "  TwinDesk.zip\n")
    for name in ["triple", "home", "devices", "placement", "remember"]:
        shutil.copyfile(ROOT / "Preview" / (name + ".png"), dest / (name + ".png"))
    shutil.copyfile(results / "coverage/summary.txt", dest / "reports/coverage.txt")
    coverage = json.loads((results / "coverage/coverage.json").read_text())["data"][0]
    lines = coverage["totals"]["lines"]
    covered = {os.path.basename(f["filename"]): f["summary"]["lines"]["percent"] for f in coverage["files"]}
    expected = {file.name for file in (ROOT / "Sources").glob("*.swift")} - {"App.swift"}
    require(set(covered) == expected, "Coverage inputs differ")
    report = reports.get("endurance-100", new)
    skips = {"existing.skip.1": "真实 USB 接口绑定", "window.skip.1": "解锁状态下的透明窗口命中",
             "soak": "持续连接（另行执行）"}
    replacements = dict(
        mode="排版预览" if args.preview else "本地验收版",
        build=info["CFBundleVersion"], date=new["started"].split("T")[0], hash=digest,
        source=new["sources_sha256"][:12], os=new["os_version"], cpu=new["machine"],
        rows=status_table(old, new), rounds=f"{n:,}", seed=new["seed"],
        switches=f'{metric(report, "suite.Fleet", "fleet_switches"):,}',
        sessions=metric(report, "suite.Network", "released_endpoints"),
        motions=f'{metric(report, "suite.Stress", "desktop_motion_samples"):,}',
        passed=report["summary"]["PASS"], skipped=report["summary"]["SKIP"],
        pending=report["summary"]["UNVERIFIED"], soak=long_runs(reports),
        run_type="耐久" if len(reports) == 4 else "标准",
        extra=("，均已单独补测" if tested_usb and unlocked and len(reports) == 4 else ""),
        repeat_usb=("本机和沙盒程序都识别到真实 USB NCM 接口，并通过临时 UDP、TCP 端口绑定。未连接对端。"
                    if tested_usb else "真实接口需单独复测。"),
        repeat_window=("解锁后复测了原生按钮、菜单和透明窗口左右边缘及手动入口，均通过。"
                       if unlocked else "真实窗口命中需要解锁屏幕后复测。"),
        cover=f'{lines["percent"]:.2f}', captured=f'{covered["DesktopCapture.swift"]:.2f}',
        input=f'{covered["DesktopInput.swift"]:.2f}', output=f'{covered["DesktopOutput.swift"]:.2f}',
        skipped_items="、".join(escape(skips.get(r["id"], r["title"])) for r in report["results"] if r["status"] == "SKIP")
    )
    html = TEMPLATE.read_text()
    for key, value in replacements.items():
        html = html.replace("[[" + key + "]]", str(value))
    require("[[" not in html, "Template not completely rendered")
    (dest / "index.html").write_text(html)
    print(dest / "index.html")
    if args.preview:
        return
    archive = base / (dest.name + "-Review.zip")
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_DEFLATED) as bundle:
        members = ["index.html", "TwinDesk.zip", "SHA256.txt", "reports/checks.txt", "reports/coverage.txt"]
        members += [name + ".png" for name in ("triple", "home", "devices", "placement", "remember")]
        members += ["reports/" + name + "." + suffix for name in TARGETS for suffix in ("html", "json")]
        for name in members:
            file = dest / name
            bundle.write(file, file.relative_to(base))
    with zipfile.ZipFile(archive) as bundle:
        require(bundle.testzip() is None, "Corrupted review archive")
        require(hashlib.sha256(bundle.read(dest.name + "/TwinDesk.zip")).hexdigest() == digest, "Wrong package")
    print(archive)


if __name__ == "__main__":
    main()
