"""TwinDesk single-Mac checks. Standard library only, including on macOS system Python 3.9."""
import argparse
from collections import Counter
import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

from pair import SIGNAL_CASES
from report import render

ROOT = Path(__file__).resolve().parents[2]
CASES = {
    "stall": "B 暂停 300 ms，恢复后按序完成六轮按下和释放",
    "kill-a": "按键和鼠标按下时强停 A，B 断开并清理内存事件",
    "kill-b": "按键和鼠标按下时强停 B，A 检测到连接断开",
    "silent-a": "暂停 A 的心跳，B 超时后清理内存事件",
    "expired": "B 主队列阻塞超过心跳期限，恢复后丢弃积压输入",
    "backlog": "A 同步发送突发移动，验证队列上限和 B 端清理",
    "soak": "双进程持续交接，检查顺序、按键与按钮释放",
}
MANUAL = {
    "usb": "两台 Mac 的 USB 识别、断线重插、睡眠唤醒和端到端延迟",
    "fleet": "三台 Mac 双线直连，左右切换并分别拔插一条线，确认另一条接口及会话不受影响",
    "login": "登录启动默认不注册，用户从菜单主动启用后验证重新登录及关闭选项",
    "input": "真实系统授权、后台键鼠拦截、F3、快捷键归属及输入释放",
    "displays": "真实外接屏热插拔、缩放、跨屏手感和光标可见性",
    "keychain": "签名更新后的辅助功能权限和真实钥匙串保存、重启与遗忘",
}
SUITE_TITLES = {
    "Fleet": "三端控制、左右切换与单侧断线",
    "Stress": "随机多屏往返与输入压力",
    "Network": "设备记录与多链路发现",
}


def parse():
    p = argparse.ArgumentParser(description="TwinDesk 单机测试。默认运行标准组。")
    p.add_argument("profile", nargs="?", choices=("quick", "standard", "endurance"), default="standard")
    p.add_argument("--source", type=Path, default=ROOT, help="被测项目或基线快照的根目录")
    p.add_argument("--output", type=Path, help="报告目录，默认 build/test-lab/运行时间")
    p.add_argument("--window", choices=("auto", "on", "off"), default="auto")
    p.add_argument("--minutes", type=int, default=30, help="endurance 的连续回环分钟数（1–1440）")
    p.add_argument("--seed", type=int, default=34042026, help="压力测试的正整数种子")
    p.add_argument("--timeout", type=int, default=300, help="单组超时秒数，持续回环另加耐久时长")
    p.add_argument("--no-force", action="store_true", default=os.environ.get("LAB_NO_FORCE") == "1",
                   help="跳过需要暂停或强退进程的测试。超时后记录失败并等待进程自然退出")
    args = p.parse_args()
    if not (1 <= args.minutes <= 1440 and 0 < args.seed < 2**63 and 1 <= args.timeout <= 7200):
        p.error("分钟数、种子或超时设置超出范围")
    return args


def snapshot(src, dst):
    # Keep the snapshot's own unit tests intact. New suites live in dedicated subdirectories.
    for name in ("Sources", "Tests", "Resources"):
        shutil.copytree(src / name, dst / name)
    shutil.copy2(src / "test.sh", dst / "test.sh")
    suites = sorted((ROOT / "Tests").glob("*/run.sh"))
    for folder in [ROOT / "Tests/Lab"] + [s.parent for s in suites]:
        shutil.copytree(folder, dst / "Tests" / folder.name, dirs_exist_ok=True)
    digest = hashlib.sha256()
    for path in sorted((dst / "Sources").glob("*.swift")):
        digest.update(path.name.encode() + b"\0" + path.read_bytes() + b"\0")
    info = plistlib.loads((dst / "Resources/Info.plist").read_bytes())
    return info["CFBundleShortVersionString"], digest.hexdigest(), [s.parent.name for s in suites]


def aqua(no_force=False):
    if sys.platform != "darwin":
        return False
    try:
        # subprocess.run(timeout=...) would kill its child on timeout.
        if no_force:
            with subprocess.Popen(["/bin/launchctl", "managername"], stdout=subprocess.PIPE,
                                  stderr=subprocess.DEVNULL) as proc:
                manager = proc.communicate(timeout=5)[0]
        else:
            manager = subprocess.run(["/bin/launchctl", "managername"], capture_output=True, timeout=5).stdout
        return manager.strip() == b"Aqua" and os.stat("/dev/console").st_uid == os.getuid()
    except (OSError, subprocess.TimeoutExpired):
        return False


def clean(text):
    # Only test labels, metrics and source locations enter reports. Never persist raw stdout.
    text = re.sub(r"(?:/Users|/private|/var|/tmp)/[^\s]+", "[path]", text)
    text = re.sub(r"(?<!\d)\d{6}(?!\d)|[a-fA-F0-9]{20,}", "[redacted]", text)
    return text.strip()[:200]


def summarize(text):
    passed, skipped, errors, metrics = [], [], [], []
    for line in text.splitlines():
        if line.startswith("PASS: "):
            passed.append(clean(line[6:]))
        elif line.startswith("SKIP: "):
            skipped.append(clean(line[6:]))
        elif line.startswith("FAIL: "):
            errors.append(clean(line[6:]))
        elif match := re.fullmatch(r"METRIC ([\w.-]{1,64}) (-?\d+(?:\.\d+)?) ([\w./%-]{1,24})", line):
            name, value, unit = match.groups()
            metrics.append(dict(name=name, value=float(value) if "." in value else int(value), unit=unit))
        elif match := re.search(r"Loopback send to decode p50 (\d+\.\d+) ms, p95 (\d+\.\d+) ms", line):
            for name, value in zip(("loopback_p50", "loopback_p95"), match.groups()):
                metrics.append(dict(name=name, value=float(value), unit="ms"))
        elif match := re.search(r"([\w-]+\.swift:\d+(?::\d+)?): .*(?:error:|failed|Fatal error)", line):
            errors.append("Swift " + match.group(1))
    return passed, skipped, errors, metrics


def wait_for_result(proc, timeout, endurance):
    if not endurance:
        return proc.communicate(timeout=timeout)[0]
    deadline = time.monotonic() + timeout
    seen = 0
    while True:
        try:
            return proc.communicate(timeout=max(0, min(65, deadline - time.monotonic())))[0]
        except subprocess.TimeoutExpired as timeout_error:
            if time.monotonic() >= deadline:
                raise
            for sec, count in re.findall(rb"^PROGRESS (\d+) (\d+)$", timeout_error.output or b"", re.M):
                if int(sec) > seen:
                    seen = int(sec)
                    print(f"RUN        持续连接 {seen} 秒，完整交接 {int(count)} 轮", flush=True)


class Run:
    def __init__(self, args, work, out):
        self.args = args
        self.work = work
        self.out = out
        self.results = []
        self.started = time.monotonic()
        self.info = dict(schema=1, profile=args.profile, seed=args.seed, minutes=args.minutes if args.profile == "endurance" else 0,
                         platform=platform.system(), os_version=platform.mac_ver()[0],
                         machine=platform.machine(), started=datetime.datetime.now().astimezone().isoformat(timespec="seconds"),
                         results=self.results)
        self.env = os.environ.copy()
        self.env.pop("LAB_SOURCE_ROOT", None)
        if args.no_force:
            self.info["no_force"] = True
            self.env["LAB_NO_FORCE"] = "1"
        (work / "tmp").mkdir()
        self.env.update(LAB_MODULE_CACHE=str(work / "cache"), LAB_TMPDIR=str(work / "tmp"),
                        TMPDIR=str(work / "tmp") + "/",
                        LAB_SEED=str(args.seed), LAB_MINUTES=str(args.minutes), CODE_SIGN_IDENTITY="-")

    def add(self, name, title, status, reason="", **extra):
        self.results.append(dict(id=name, title=title, status=status, reason=reason, **extra))
        print(f"{status:10} {title} {reason}", flush=True)

    def check(self, name, title, cmd, duration=0):
        print(f"RUN        {title}", flush=True)
        start = time.monotonic()
        status, reason, log, code = "PASS", "", "", None
        try:
            with subprocess.Popen(cmd, cwd=self.work, env=self.env, stdin=subprocess.DEVNULL,
                                  stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                  start_new_session=True) as proc:
                try:
                    data = wait_for_result(proc, self.args.timeout + duration, duration > 0)
                except (subprocess.TimeoutExpired, KeyboardInterrupt) as err:
                    if self.args.no_force:
                        # Keep the snapshot and output pipe alive through cooperative cleanup.
                        print("WAIT       等待本组进程自然退出", flush=True)
                    else:
                        # Includes the TLS peers and any stopped children. Never signal other apps.
                        try:
                            os.killpg(proc.pid, signal.SIGKILL)
                        except ProcessLookupError:
                            pass
                    data, _ = proc.communicate()
                    if isinstance(err, KeyboardInterrupt):
                        raise
                    status, reason = "TIMEOUT", f"超过 {self.args.timeout + duration} 秒"
                log, code = data.decode(errors="replace"), proc.returncode
        except OSError as err:
            status, reason = "FAIL", f"无法启动测试 ({err.errno})"
        passed, skipped, errors, metrics = summarize(log)
        if status == "PASS":
            if code == 77 and not errors:
                status, reason = "SKIP", "运行环境不支持" if not skipped else skipped.pop(0)
            elif code or errors:
                status, reason = "FAIL", " / ".join(errors[:3]) or f"进程退出码 {code}"
        self.add(name, title, status, reason, seconds=round(time.monotonic() - start, 3),
                 exit_code=code, checks=passed[:100], checks_total=len(passed), metrics=metrics)
        for i, label in enumerate(skipped):
            self.add(f"{name}.skip.{i + 1}", label, "SKIP", "未满足测试前提")
        return status == "PASS"

    def execute(self):
        args = self.args
        full = args.profile != "quick"
        version, digest, suites = snapshot(args.source, self.work)
        self.info.update(version=version, sources_sha256=digest)
        print(f"TwinDesk {version}  {args.profile}  Swift {digest[:12]}", flush=True)
        if sys.platform != "darwin":
            self.add("platform", "macOS 测试环境", "SKIP", "需要 macOS 和 Xcode 命令行工具")
            return
        script = (self.work / "test.sh").read_text()
        if args.no_force and "M240WorkerTests" in script and "LAB_NO_FORCE" not in script:
            self.add("existing", "基础与本机回环", "FAIL", "该快照的工作进程测试不支持 --no-force")
            return
        self.check("existing", "基础与本机回环" if full else "快速基础组",
                   ["/bin/bash", "test.sh"] + (["--loopback"] if full else []))
        if not full:
            self.add("loopback", "发现、配对、重连与双端视图", "SKIP", "快速模式")
        window = args.window == "on" or (args.window == "auto" and full and aqua(args.no_force))
        if window:
            command = ["/bin/bash", "test.sh", "--window-hit-test"]
            if args.window == "auto" and "--allow-locked-skip" in (self.work / "Tests" / "ControlWindowTests.swift").read_text():
                command.append("--allow-locked-skip")
            self.check("window", "原生按钮和菜单，解锁时验证透明窗口命中", command)
        else:
            why = "已指定关闭" if args.window == "off" else ("快速模式" if not full else "未检测到本机图形会话")
            self.add("window", "WindowServer 窗口命中及按钮", "SKIP", why)
        for suite in suites:
            self.check("suite." + suite, SUITE_TITLES.get(suite, "附加测试 · " + suite),
                       ["/bin/bash", "Tests/" + suite + "/run.sh", args.profile])
        if not full:
            self.add("peers", "双进程链路故障", "SKIP", "快速模式")
            return
        peer = self.work / "peer"
        files = ["Sources/" + name + ".swift" for name in
                 ("USBLink", "Model", "RememberedPeer", "Session", "Discovery", "DesktopOutput")]
        compiler = ["/usr/bin/xcrun", "swiftc", "-swift-version", "5", "-warnings-as-errors",
                    "-target", platform.machine() + "-apple-macos13.0",
                    "-module-cache-path", self.env["LAB_MODULE_CACHE"], "-D", "LAB_TESTING"]
        built = self.check("fixture", "构建独立 A / B 测试端", compiler + files +
                           ["Tests/Lab/ProcessPeer.swift", "-o", str(peer)])
        for scenario, title in CASES.items():
            duration = args.minutes * 60 if scenario == "soak" else 0
            if args.no_force and scenario in SIGNAL_CASES:
                self.add(scenario, title, "SKIP", "--no-force 禁止暂停或强退测试进程")
            elif duration and args.profile != "endurance":
                self.add(scenario, title, "SKIP", "仅耐久模式运行")
            elif not built:
                self.add(scenario, title, "SKIP", "测试端未构建")
            else:
                self.check(scenario, title, [sys.executable, "-B", str(ROOT / "Tools/TestLab/pair.py"),
                                             str(peer), scenario, str(duration)], duration)

    def finish(self):
        for name, title in MANUAL.items():
            self.add("manual." + name, title, "UNVERIFIED", "需专用真机环境")
        summary = Counter(item["status"] for item in self.results)
        status = "FAIL" if summary["FAIL"] or summary["TIMEOUT"] else ("PASS" if summary["PASS"] else "SKIP")
        self.info.update(status=status, seconds=round(time.monotonic() - self.started, 3),
                         summary={k: summary[k] for k in ("PASS", "FAIL", "TIMEOUT", "SKIP", "UNVERIFIED")})
        for name, payload in [("report.json", json.dumps(self.info, indent=2, ensure_ascii=False) + "\n"),
                              ("report.html", render(self.info))]:
            temp = self.out / (name + ".tmp")
            temp.write_text(payload, encoding="utf-8")
            temp.replace(self.out / name)
        print(f"{status}  {self.out / 'report.html'}", flush=True)
        return {"PASS": 0, "FAIL": 1, "SKIP": 77}[status]


def main():
    args = parse()
    args.source = args.source.resolve()
    out = (args.output or (ROOT / "build/test-lab" / datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f"))).resolve()
    out.mkdir(parents=True, exist_ok=True)
    signal.signal(signal.SIGTERM, interrupt)
    with tempfile.TemporaryDirectory(prefix="TwinDeskLab.") as tmp:
        job = Run(args, Path(tmp), out)
        try:
            job.execute()
        except KeyboardInterrupt:
            job.add("abort", "中断", "FAIL", "收到停止请求")
        except (OSError, ValueError, KeyError, shutil.Error) as error:
            job.add("setup", "准备测试", "FAIL", type(error).__name__)
        return job.finish()


def interrupt(*_):
    raise KeyboardInterrupt


if __name__ == "__main__":
    sys.exit(main())
