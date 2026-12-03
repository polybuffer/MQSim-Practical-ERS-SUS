#!/usr/bin/env python3
"""
計算各方案的 read / write 尾延遲，並畫成長條圖。
預設使用 Fig 4 / Fig 6 的百分位，--fig5 使用 ACT 的 95% / 99% / 99.9%。

輸入：<dir>/<方案>/<WL>.IO_Flow.No_0.log_read / _write
      WL 預設自動偵測（方案目錄裡唯一的 *.IO_Flow.No_0.log_read），也可以用 --wl 指定
      每行 6 欄：完成時間(us) 延遲(us) 大小(sector) LBA 到達時間(ns) 入佇列時間(ns)
      （見 src/host/IO_Flow_Base.cpp:323, 355）

做法：
  - 分塊讀 log（不把整個檔案讀進記憶體），延遲是整數 µs，用 np.bincount 累加成直方圖
  - 從直方圖用 nearest-rank 算百分位數：累積比例 >= p 的最小值（和 awk 版本一致）
  - 直方圖存成 cache/hist_<方案>_<read|write>_skip<秒>.npz，之後重畫圖不必重讀 log；
    log 的大小或修改時間變了會自動重算；log 已經搬走（只剩 cache）時直接用 cache
  - --skip N：捨棄完成時間在前 N 秒內的請求（warm-up），預設 0 = 全部納入
  - --lat-from-enqueue：延遲改用「完成時間(第 1 欄) - Enqueue_time(第 6 欄)」計算。
    trace 重播（Relay_Count > 1）時 MQSim 從第 2 輪起把 offset 多加一次到 Arrival_time
    （IO_Flow_Trace_Based.cpp:53），第 2 欄的延遲會溢位，必須用這個選項

輸出（放在 <dir>/，--fig5 加上 _fig5 後綴）：
  tail_latency[_skipN].csv    數值表
  <目錄名>_tail_latency[_skipN].png / .pdf     例如 fig4_tail_latency.png、fig6_occ95_tail_latency.png

用法（DS_class 環境）：
  python scripts/analysis.py --dir runs/fig4
  python scripts/analysis.py --dir runs/fig4 --skip 10          # 排除前 10 秒
  python scripts/analysis.py --dir runs/fig4 --jobs 1           # 一次只讀一個檔案
  python scripts/analysis.py --dir runs/fig4 --recompute        # 忽略 cache 重算
  python scripts/analysis.py --dir runs/fig5_act30 --fig5 --jobs 1
  python scripts/analysis.py --dir runs/fig6 --schemes "BASE ES IES DES TES TESE IDEAL" \
         --title "TPC-C (occupancy 70%)"
"""
import argparse
import os
import re
import sys
import time
from concurrent.futures import ProcessPoolExecutor

import numpy as np
import pandas as pd

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)   # repo 根目錄（這個檔案在 scripts/）
WL = None          # main() 裡設定（--wl 或自動偵測）
SCHEMES = ["BASE", "ES", "IES", "DES", "TES", "IDEAL"]
LABELS = {"BASE": "Baseline", "ES": "ES", "IES": "I-ES", "DES": "D-ES", "TES": "T-ES", "IDEAL": "Ideal-ES", "TESE_64": "T-ES(erase, 64ms)",
          "TESE": "T-ES(erase, 64ms)", "TES16": "T-ES(16ms)", "ESP": "ES(resume penalty)"}
PCTS = [0.999, 0.9999, 0.99999]
FIG5_PCTS = [0.95, 0.99, 0.999]
CHUNK = 10_000_000


def log_path(root, scheme, op):
    return os.path.join(root, scheme, f"{WL}.IO_Flow.No_0.log_{op}")


def detect_wl(root, scheme):
    d = os.path.join(root, scheme)
    names = [f[:-len(".IO_Flow.No_0.log_read")] for f in os.listdir(d) if f.endswith(".IO_Flow.No_0.log_read")]
    if len(names) != 1:
        sys.exit(f"!! 無法自動偵測 {d} 的 workload 名稱（找到 {names}），請用 --wl 指定")
    return names[0]


def build_hist(path, skip_us, from_enqueue=False):
    """回傳 hist，hist[v] = 延遲為 v µs 的請求數"""
    if from_enqueue:
        usecols = [0, 5]
    else:
        usecols = [0, 1] if skip_us > 0 else [1]
    hist = np.zeros(1, dtype=np.int64)
    reader = pd.read_csv(path, sep=r"\s+", header=None, usecols=usecols,
                         dtype=np.int64, chunksize=CHUNK, engine="c")
    for chunk in reader:
        if from_enqueue:
            lat = np.maximum(chunk[0].to_numpy() - chunk[5].to_numpy() // 1000, 0)
        else:
            lat = chunk[1].to_numpy()
        if skip_us > 0:
            lat = lat[chunk[0].to_numpy() >= skip_us]
        if lat.size == 0:
            continue
        h = np.bincount(lat)
        if h.size > hist.size:
            h[:hist.size] += hist
            hist = h
        else:
            hist[:h.size] += h
    return hist


def cache_path(root, scheme, op, skip_s, from_enqueue):
    tag = "_enq" if from_enqueue else ""
    return os.path.join(root, "cache", f"hist_{scheme}_{op}_skip{skip_s:g}{tag}.npz")


def load_hist(job):
    root, scheme, op, skip_s, recompute, wl, from_enqueue = job
    global WL
    WL = wl                                     # 子行程裡也要設定
    path = log_path(root, scheme, op)
    cache = cache_path(root, scheme, op, skip_s, from_enqueue)
    if not os.path.exists(path):
        # log 已搬走（例如移到外接硬碟），只剩 cache：直接用 cache（main() 已確認它存在）
        return scheme, op, np.load(cache)["hist"], "cache，log 不在"
    st = os.stat(path)
    os.makedirs(os.path.dirname(cache), exist_ok=True)

    if not recompute and os.path.exists(cache):
        c = np.load(cache)
        if int(c["size"]) == st.st_size and float(c["mtime"]) == st.st_mtime:
            return scheme, op, c["hist"], "cache"

    t0 = time.time()
    hist = build_hist(path, int(skip_s * 1_000_000), from_enqueue)
    np.savez(cache, hist=hist, size=st.st_size, mtime=st.st_mtime)
    return scheme, op, hist, f"{time.time() - t0:.0f}s"


def tail_stats(hist, percentiles):
    n = int(hist.sum())
    cum = np.cumsum(hist)
    # nearest-rank：第一個 cum >= p*n 的位置
    pct = [int(np.searchsorted(cum, p * n, side="left")) for p in percentiles]
    mx = int(np.flatnonzero(hist)[-1])
    mean = float((np.arange(hist.size) * hist).sum() / n)
    return n, mean, pct, mx


def read_stdout(root, scheme):
    try:
        with open(os.path.join(root, scheme, "stdout.txt"), errors="replace") as log:
            return log.read()
    except OSError:
        return ""


def fig5_status(stdout):
    if re.search(r"ERROR:|Assertion failed|Assertion .* failed\.", stdout):
        return "Did not finish"
    counts = re.findall(r"total requests generated:\s*(\d+)\s+total requests serviced:\s*(\d+)", stdout)
    if not counts:
        return "Pending"
    if all(int(generated) == int(serviced) and int(generated) > 0 for generated, serviced in counts):
        return "Completed"
    return "Did not finish"


def stdout_counters(txt):
    """從 stdout.txt 取出 erase suspension 相關計數器"""
    out = {}
    for key in ("gnERSCancelCount", "gnDefERSCount", "gnTotalERSCount"):
        m = re.search(rf"{key}:\s*(\d+)", txt)
        if m:
            out[key] = int(m.group(1))
    return out


def plot(df, schemes, out_base, title, cols, unfinished):
    import matplotlib
    matplotlib.use("Agg")
    import matplotlib.pyplot as plt

    colors = ["#4c4c4c", "#e07b39", "#3b75af", "#519e3e", "#c03d3e", "#8d69b8", "#d4a017", "#4fb3bf"]
    fig, axes = plt.subplots(1, 2, figsize=(11, 3.8))
    x = np.arange(len(cols))
    w = 0.8 / len(schemes)

    for ax, op, sub in zip(axes, ["read", "write"], ["(a) Read tail latency", "(b) Write tail latency"]):
        d = df[df["op"] == op].set_index("scheme")
        for i, s in enumerate(schemes):
            vals = d.loc[s, cols].to_numpy(dtype=float)
            positions = x - 0.4 + w * (i + 0.5)
            color = colors[i % len(colors)]
            ax.bar(positions, vals, w, label=LABELS.get(s, s),
                   color=color, edgecolor="black", linewidth=0.4)
            if s in unfinished:
                for position in positions:
                    ax.text(position, 0.05, "Did not finish", transform=ax.get_xaxis_transform(),
                            ha="center", va="bottom", rotation=90, color=color, fontsize=8)
        ax.set_yscale("log")
        # y 軸上下界取 10 的次方
        v = d.loc[schemes, cols].to_numpy(dtype=float)
        v = v[v > 0]
        if v.size:
            ax.set_ylim(10 ** np.floor(np.log10(v.min() * 0.9)), 10 ** np.ceil(np.log10(v.max() * 1.05)))
        else:
            ax.set_ylim(1, 1000)
        if unfinished:
            ax.set_xlim(-0.5, len(cols) - 0.5)
        ax.set_xticks(x)
        ax.set_xticklabels(cols)
        ax.set_ylabel("Latency (µs)")
        ax.set_xlabel(sub)
        ax.grid(axis="y", which="major", linestyle=":", linewidth=0.6)
        ax.set_axisbelow(True)

    handles, labels = axes[0].get_legend_handles_labels()
    fig.legend(handles, labels, loc="upper center", ncol=len(schemes), frameon=False)
    fig.suptitle(title, y=0.02, va="bottom", fontsize=9)
    fig.tight_layout(rect=(0, 0.05, 1, 0.92))
    for ext in ("png", "pdf"):
        fig.savefig(f"{out_base}.{ext}", dpi=200)
    print(f"圖已存到 {out_base}.png / .pdf")


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--dir", default=os.path.join(ROOT, "runs", "fig4"), help="各方案結果所在目錄（預設：runs/fig4）")
    ap.add_argument("--wl", default="", help="workload 名稱（log 檔名的前綴），預設自動偵測")
    ap.add_argument("--title", default="", help="圖下方的說明文字；預設 Fig 4 的設定，或 workload 名稱")
    ap.add_argument("--fig5", action="store_true", help="ACT 30×：畫 P95、P99、P99.9，並依 stdout.txt 標示未完成方案")
    ap.add_argument("--schemes", default=" ".join(SCHEMES), help="要分析的方案，空白分隔")
    ap.add_argument("--skip", type=float, default=0.0, help="捨棄完成時間在前 N 秒內的請求，預設 0")
    ap.add_argument("--jobs", type=int, default=2, help="同時讀幾個 log 檔，預設 2")
    ap.add_argument("--no-plot", action="store_true", help="只計算數值表和 cache")
    ap.add_argument("--recompute", action="store_true", help="忽略 cache，重讀 log")
    ap.add_argument("--lat-from-enqueue", action="store_true",
                    help="延遲 = 完成時間 - Enqueue_time（trace 重播時必須用）")
    args = ap.parse_args()

    root = os.path.abspath(args.dir)
    schemes = args.schemes.split()
    percentiles = FIG5_PCTS if args.fig5 else PCTS
    pct_names = [f"{p * 100:g}%" for p in percentiles]
    stat_cols = pct_names + ["Max"]
    stdout = {s: read_stdout(root, s) for s in schemes}
    statuses = {s: fig5_status(log) for s, log in stdout.items()} if args.fig5 else {}
    pending = [s for s in schemes if statuses.get(s) == "Pending"]
    if pending:
        ap.error(f"未確認執行結果：{', '.join(pending)}。等跑完或傳入 stdout.txt，也可用 --schemes 先畫已有結果的方案。")
    unfinished = {s for s, status in statuses.items() if status == "Did not finish"}
    measured = [s for s in schemes if s not in unfinished]
    global WL
    # 自動偵測用第一個還有 log 的方案（log 被搬走的方案只剩 cache）
    if args.wl or args.fig5:
        WL = args.wl or "WL_FIO_RND_4KB_Mixed_QD16"
    else:
        scheme_with_log = next((s for s in schemes if any(
            f.endswith(".IO_Flow.No_0.log_read") for f in os.listdir(os.path.join(root, s)))), schemes[0])
        WL = detect_wl(root, scheme_with_log)
    print(f"workload：{WL}")
    for s in measured:
        for op in ("read", "write"):
            if not os.path.exists(log_path(root, s, op)):
                if args.recompute or not os.path.exists(cache_path(root, s, op, args.skip, args.lat_from_enqueue)):
                    sys.exit(f"!! 找不到 {log_path(root, s, op)}（也沒有可用的 cache）")
                print(f"  注意：{s} {op} 的 log 不在，改用 cache")

    jobs = [(root, s, op, args.skip, args.recompute, WL, args.lat_from_enqueue) for s in measured for op in ("read", "write")]
    print(f"讀取 {len(jobs)} 個 log（同時 {args.jobs} 個，skip = {args.skip:g} 秒）...")
    hists = {}
    with ProcessPoolExecutor(max_workers=args.jobs) as ex:
        for s, op, h, how in ex.map(load_hist, jobs):
            hists[(s, op)] = h
            print(f"  {s:6s} {op:5s} 完成（{how}）")
            sys.stdout.flush()

    rows = []
    for s in schemes:
        cnt = stdout_counters(stdout[s])
        for op in ("read", "write"):
            row = {"scheme": s, "op": op}
            if args.fig5:
                row["status"] = statuses[s]
            if s in unfinished:
                row.update(dict.fromkeys(["count", "mean"] + stat_cols))
            else:
                n, mean, pct, mx = tail_stats(hists[(s, op)], percentiles)
                row.update(count=n, mean=round(mean, 1))
                row.update(zip(pct_names, pct))
                row["Max"] = mx
            row.update(cnt)
            rows.append(row)
    df = pd.DataFrame(rows)

    suffix = "_fig5" if args.fig5 else ""
    if args.skip:
        suffix += f"_skip{args.skip:g}"
    csv = os.path.join(root, f"tail_latency{suffix}.csv")
    df.to_csv(csv, index=False)

    pd.set_option("display.width", 200)
    print("\n尾延遲（µs）：")
    result_cols = ["scheme", "op"] + (["status"] if args.fig5 else []) + ["count", "mean"] + stat_cols
    print(df[result_cols].to_string(index=False))
    print("\nstdout 計數器：")
    print(df[df["op"] == "read"].drop(columns=["op", "count", "mean"] + stat_cols)
          .to_string(index=False))
    print(f"\n數值表已存到 {csv}")

    if args.no_plot:
        return

    if args.title:
        title = args.title
    elif args.fig5:
        title = "ACT workload (30×)"
    elif WL == "WL_FIO_RND_4KB_Mixed_QD16":
        title = "4KB random, 70% read, QD16"
    else:
        title = WL
    if args.skip:
        title += f" (skip first {args.skip:g}s)"
    plot_cols = pct_names if args.fig5 else stat_cols
    plot(df, schemes, os.path.join(root, f"{os.path.basename(root)}_tail_latency{suffix}"),
         title, plot_cols, unfinished)


if __name__ == "__main__":
    main()
