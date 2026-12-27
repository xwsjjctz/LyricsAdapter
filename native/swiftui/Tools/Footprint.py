#!/usr/bin/env python3
"""只读采样一个 macOS 测试进程；窗口、播放状态及预热由验收人控制。"""

import argparse
from contextlib import closing
import json
from pathlib import Path
import select
from statistics import median
import subprocess
import sys
import tempfile


def extract_bytes(report, pid):
    if not isinstance(report, dict) or report.get("errors"):
        raise SystemExit("footprint 报告无效或采集出错，请检查读取权限。")
    processes = report.get("processes")
    if not isinstance(processes, list) or len(processes) != 1:
        raise SystemExit("footprint 未返回进程或返回了多个进程。")
    process = processes[0]
    if not isinstance(process, dict) or type(process.get("pid")) is not int or process["pid"] != pid:
        raise SystemExit("footprint 返回的 PID 与目标不符。")
    if report.get("unit") not in ("byte", "bytes") or report.get("bytes per unit") != 1:
        raise SystemExit("footprint 报告的单位不是字节。")
    auxiliary = process.get("auxiliary")
    value = auxiliary.get("phys_footprint") if isinstance(auxiliary, dict) else None
    if type(value) is not int or value <= 0:
        raise SystemExit("目标进程缺少有效的 auxiliary.phys_footprint。")
    return value


def check_alive(events, wait):
    if events.control(None, 1, wait):
        raise SystemExit("目标进程已退出；本阶段采样已丢弃。")


def sample(pid, events):
    # 每次用独立私有目录，避免误读上一轮报告；系统命令的输出可能包含敏感信息。
    with tempfile.TemporaryDirectory() as directory:
        path = Path(directory) / "sample.json"
        result = subprocess.run(
            ["/usr/bin/footprint", "--noCategories", "-j", str(path), "-f", "bytes", "--pid", str(pid)],
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=15,
        )
        check_alive(events, 0)
        if result.returncode:
            raise SystemExit(f"footprint 失败（退出码 {result.returncode}），请检查目标进程和读取权限。")
        if not path.is_file():
            raise SystemExit("footprint 未生成报告。")
        try:
            return extract_bytes(json.loads(path.read_bytes()), pid)
        except (ValueError, RecursionError):
            raise SystemExit("footprint 报告为空或 JSON 无效。") from None


def main():
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument("--pid", type=int, action="append", required=True, help="唯一的测试进程 PID")
    parser.add_argument("--label", required=True, help="阶段名，原样输出，请勿包含个人信息")
    parser.add_argument("--samples", type=int, default=3, help="采样次数（默认 3）")
    parser.add_argument("--interval", type=float, default=0.38, help="两次采样间等待秒数（默认 0.38）")
    args = parser.parse_args()
    if sys.platform != "darwin":
        parser.error("仅支持 macOS。")
    if len(args.pid) != 1 or not 0 < args.pid[0] < 2**31:
        parser.error("请指定一个有效的正整数 PID。")
    if not args.label.strip() or args.samples < 1 or not 0 <= args.interval <= 3600:
        parser.error("阶段名不能为空，采样次数须为正，间隔须在 0 到 3600 秒之间。")

    pid = args.pid[0]
    values = []
    # 监听原进程退出，不发送信号，也不混入复用同一 PID 的新进程。
    with closing(select.kqueue()) as events:
        event = select.kevent(pid, filter=select.KQ_FILTER_PROC, fflags=select.KQ_NOTE_EXIT,
                              flags=select.KQ_EV_ADD | select.KQ_EV_ONESHOT)
        events.control([event], 0, 0)
        for index in range(args.samples):
            if index:
                check_alive(events, args.interval)
            values.append(sample(pid, events))

    print(json.dumps({
        "label": args.label, "pid": pid, "metric": "auxiliary.phys_footprint",
        "interval_seconds": args.interval, "samples_bytes": values,
        "median_mib": median(values) / (1024 * 1024),
    }, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except ProcessLookupError:
        sys.exit("目标进程不存在或已退出。")
    except PermissionError:
        sys.exit("没有采样权限。")
    except subprocess.TimeoutExpired:
        sys.exit("footprint 采样超时。")
    except OSError:
        sys.exit("无法运行 footprint 或读取采样报告。")
    except KeyboardInterrupt:
        sys.exit("采样已取消。")
