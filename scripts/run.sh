#!/usr/bin/env bash
# =============================================================================
# 用指定的 workload 跑各方案（Fig 4 / Fig 5 / Fig 6 共用）
#
# 用法：
#   WORKLOAD=fio  bash scripts/run.sh                         # FIO（Fig 4：4KB 隨機、70% 讀、QD16、600 秒）
#   WORKLOAD=tpcc bash scripts/run.sh                         # TPC-C trace（Fig 6）
#   WORKLOAD=starve VARIANT=_MP SCHEMES="BASE ES ESP IES" bash scripts/run.sh   # Fig 3 write starvation（作者的 WL_FIO_Starvation.xml，需要 MP 版 binary）
#   WORKLOAD=fio VARIANT=_FIXALL_DBG SCHEMES="BASE TES" bash scripts/run.sh
#   WORKLOAD=act VARIANT=_ACT SCHEMES="BASE DES TES IDEAL ES IES" bash scripts/run.sh   # Fig 5（ACT 30×，需要 ACT 版 binary）
#   WORKLOAD=tpcc TRACE=tpcc_1251_align.trace OCC=70 bash scripts/run.sh
#
#   nohup caffeinate -i env WORKLOAD=fio bash scripts/run.sh > runs/fio.log 2>&1 &   # macOS（caffeinate 防止睡眠）
#   nohup env WORKLOAD=fio bash scripts/run.sh > runs/fio.log 2>&1 &                  # Linux / WSL（電源設定要關掉睡眠）
#
# 選項（環境變數）：
#   WORKLOAD  fio | tpcc | starve | act                                  必填
#             starve = Fig 3：atc19/WL_FIO_Starvation.xml（QD2、128KB）。要用 MP 版 binary（MULTI_PROCESS_IO_GEN）
#             才會是一個 read thread + 一個 write thread；複本裡會修正原檔壞掉的 </<Generated_Aligned_Addresses> 標籤
#             act = Fig 5：沿用 Fig 4 的 FIO XML，只把 QD 改成 3。要用 ACT 版 binary（VARIANT 含 _ACT，ACT=1 編譯）。
#             三個 thread 和大小寫死在程式裡：128KB read、128KB write 各 24×MAG 個/秒，1.5KB read 2000×MAG 個/秒；
#             XML 的 Read_Percentage、Request_Size 不會用到
#   SCHEMES   要跑的方案，預設 "BASE DES TES TESE IDEAL ES IES"（ES / IES 可能中途結束，放最後）
#   VARIANT   binary 後綴，例如 _FIXALL_DBG -> bin/MQSim_<方案>_FIXALL_DBG（用 scripts/build.sh 編）
#   N         T-ES timeout（ms），預設 64；不是 64 時目錄名加 _<N>
#   QFETCH    config 的 Queue_Fetch_Size，預設 512
#   ERS_READ_THRESHOLD_NS  覆寫 erase 剩餘時間的搶占門檻（ns），例如 100000 或 700000
#             預設沿用 config。指定時，預設結果目錄尾端加上 _susth<門檻>
#   JOBS      同時最多跑幾個，預設 2
#   OUT       結果目錄，預設依設定自動命名（見下）
#   MAX_LOST  完成的請求比產生的少幾筆以內還算跑完，預設 0
#   DRY=1     只建立執行目錄（複製並修改 XML、連結 trace），不跑模擬
#   只有 act：
#   MAG       ACT 倍率，預設 30（論文 Fig 5）
#   只有 tpcc：
#   TRACE     trace 檔名，預設 tpcc_16disk_small.trace（作者 WL_tpcc.xml 寫死的檔名）
#   TRACE_DIR trace 所在目錄，預設 runs/fig6
#   OCC       Initial_Occupancy_Percentage，預設 70
#   RELAY     Relay_Count（trace 重播幾輪），預設 1
#             注意：重播時 log 第 2 欄（延遲）從第 2 輪起是錯的（MQSim bug），分析請加 --lat-from-enqueue
#
# 預設結果目錄（和舊腳本的命名相同）：
#   fio：  runs/fio/fio<VARIANT 小寫>[_qfetch<Q>]                    例如 runs/fio/fio_fixall_dbg
#          （原始 Fig 4 結果在 runs/fig4/，要寫到那裡請指定 OUT=runs/fig4）
#   tpcc： runs/fig6[_<trace 名>][<VARIANT 小寫>][_qfetch<Q>][_relay<R>_occ<O> | _occ<O>]
#          例如 runs/fig6_tpcc_1251_align、runs/fig6_qfetch65535
#   starve：runs/starve<VARIANT 小寫>[_qfetch<Q>]                     例如 runs/starve_mp
#   act：  runs/act<VARIANT 小寫>[_mag<MAG>][_qfetch<Q>]（MAG 不是 30 時才加）例如 runs/act_act
#
# 方案：
#   BASE / ES / IES / IDEAL / ESP   bin/MQSim_<方案><VARIANT>
#   DES                             bin/MQSim_DES<VARIANT>  0
#   TES  （作者程式碼的定義）        bin/MQSim_DES<VARIANT>  N   -> 目錄 TES  (N=64) 或 TES_<N>
#   TESE （論文文字的定義）          bin/MQSim_TESE<VARIANT> N   -> 目錄 TESE (N=64) 或 TESE_<N>
#
# 已經跑完（產生的請求全部完成）或上次中途結束（stdout.txt 有 "ERROR:"）的方案會跳過；
# 要重跑請刪掉該目錄的 stdout.txt
# =============================================================================
set -euo pipefail

SELF="$(cd "$(dirname "$0")" && pwd)/$(basename "$0")"
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
ROOT=$(pwd)

WORKLOAD=${WORKLOAD:-}
SCHEMES=${SCHEMES:-"BASE DES TES TESE IDEAL ES IES"}
VARIANT=${VARIANT:-}
N=${N:-64}
QFETCH=${QFETCH:-512}
ERS_READ_THRESHOLD_NS=${ERS_READ_THRESHOLD_NS:-}
case "$ERS_READ_THRESHOLD_NS" in *[!0-9]*) echo "!! ERS_READ_THRESHOLD_NS 必須是非負整數" >&2; exit 1;; esac
JOBS=${JOBS:-2}
MAX_LOST=${MAX_LOST:-0}
TRACE_DIR=${TRACE_DIR:-$ROOT/runs/fig6}
LINK=tpcc_16disk_small.trace                     # WL_tpcc.xml 的 File_Path
TRACE=${TRACE:-$LINK}
OCC=${OCC:-70}
RELAY=${RELAY:-1}
MAG=${MAG:-30}
CFG=LowLatency-SSD_240GB-Config.xml
variant_lc=$(echo "$VARIANT" | tr '[:upper:]' '[:lower:]')

WL_SRC=$ROOT/atc19                               # workload XML 的來源目錄
case "$WORKLOAD" in
  fio)
    WL=WL_FIO_RND_4KB_Mixed_QD16.xml
    default_out="$ROOT/runs/fio/fio${variant_lc}"
    if [ "$QFETCH" != "512" ]; then default_out="${default_out}_qfetch${QFETCH}"; fi
    ;;
  tpcc)
    WL=WL_tpcc.xml
    default_out="$ROOT/runs/fig6"
    if [ "$TRACE" != "$LINK" ]; then default_out="${default_out}_${TRACE%.trace}"; fi
    default_out="${default_out}${variant_lc}"
    if [ "$QFETCH" != "512" ]; then default_out="${default_out}_qfetch${QFETCH}"; fi
    if [ "$RELAY" != "1" ]; then default_out="${default_out}_relay${RELAY}_occ${OCC}"
    elif [ "$OCC" != "70" ]; then default_out="${default_out}_occ${OCC}"; fi
    ;;
  starve)
    WL=WL_FIO_Starvation.xml
    default_out="$ROOT/runs/starve${variant_lc}"
    if [ "$QFETCH" != "512" ]; then default_out="${default_out}_qfetch${QFETCH}"; fi
    ;;
  act)
    WL=WL_FIO_RND_4KB_Mixed_QD16.xml               # 複本裡 QD 改成 3（作者的 ACT 產生器 assert QD == 3）
    case "$MAG" in *[!0-9]*|""|0) echo "!! MAG 必須是正整數" >&2; exit 1;; esac
    case "$VARIANT" in *_ACT*) ;; *) echo "!! WORKLOAD=act 要用 ACT 版 binary：VARIANT 要含 _ACT（先用 ACT=1 bash scripts/build.sh 編）" >&2; exit 1;; esac
    default_out="$ROOT/runs/act${variant_lc}"
    if [ "$MAG" != "30" ]; then default_out="${default_out}_mag${MAG}"; fi
    if [ "$QFETCH" != "512" ]; then default_out="${default_out}_qfetch${QFETCH}"; fi
    ;;
  *)
    echo "!! 請指定 WORKLOAD=fio | tpcc | starve | act" >&2; exit 1 ;;
esac
if [ -n "$ERS_READ_THRESHOLD_NS" ]; then default_out="${default_out}_susth${ERS_READ_THRESHOLD_NS}"; fi
OUT=${OUT:-$default_out}
case "$OUT" in /*) ;; *) OUT="$ROOT/$OUT" ;; esac
export WORKLOAD SCHEMES VARIANT N QFETCH JOBS MAX_LOST TRACE_DIR TRACE OCC RELAY MAG OUT

binary_for() {
  case $1 in
    TES) echo "$ROOT/bin/MQSim_DES$VARIANT" ;;     # 作者程式碼的 T-ES 和 D-ES 共用同一個 binary
    *)   echo "$ROOT/bin/MQSim_$1$VARIANT" ;;
  esac
}
arg_for() {
  local a
  case $1 in
    DES)      a=0 ;;                               # 0 = 永遠 D-ES
    TES|TESE) a=$N ;;
    *)        a= ;;
  esac
  # ACT 版的倍率是第 6 個參數，所以第 5 個參數一定要有；沒開 ERS_CANCEL_TO_ENABLE 的 binary 不會讀它，填 0
  if [ "$WORKLOAD" = "act" ]; then a="${a:-0} $MAG"; fi
  echo "$a"
}
dir_for() {
  case $1 in
    TES|TESE) if [ "$N" = "64" ]; then echo "$OUT/$1"; else echo "$OUT/${1}_${N}"; fi ;;
    *)        echo "$OUT/$1" ;;
  esac
}

# 印出 "generated serviced"（MQSim 卡死、事件用完時也會印結束訊息，所以要比對筆數）；多個 flow 時加總
req_counts() {
  awk '/total requests generated:/ { g += $(NF-3); s = $0; sub(/.*serviced:/, "", s); v += s + 0; n++ }
       END { if (n) print g, v }' "$1"
}
finished() {
  local gen svc
  [ -f "$1" ] || return 1
  read -r gen svc <<< "$(req_counts "$1")" || return 1
  [ -n "${svc:-}" ] && [ "$gen" -gt 0 ] && [ $((gen - svc)) -le "$MAX_LOST" ]
}
run_result() {
  local gen svc
  if grep -q "Assertion failed" "$1"; then
    echo "沒跑完（assert 中止）：$(grep -m1 'Assertion failed' "$1" | cut -c1-120)"
  elif finished "$1"; then
    read -r gen svc <<< "$(req_counts "$1")"
    echo "跑完（產生 ${gen} 筆，少 $((gen - svc)) 筆）"
  elif grep -q "ERROR:" "$1"; then
    echo "中途結束（Did not finish）：$(grep -m1 'ERROR:' "$1" | cut -c1-120)"
  elif [ -n "$(req_counts "$1")" ]; then
    read -r gen svc <<< "$(req_counts "$1")"
    echo "沒跑完（卡死）：產生 ${gen} 筆，只完成 ${svc} 筆"
  else
    echo "沒有正常結束，請看 stdout.txt"
  fi
}

# ---------------------------------------------------------------- 執行單一方案
if [ "${1:-}" = "__one" ]; then
  s=$2; dir=$(dir_for "$s"); bin=$(binary_for "$s"); arg=$(arg_for "$s")
  if finished "$dir/stdout.txt"; then
    echo "[$(date '+%m-%d %H:%M')] 跳過 $(basename "$dir")（$(run_result "$dir/stdout.txt")；要重跑請刪掉 stdout.txt）"; exit 0
  fi
  if [ -f "$dir/stdout.txt" ] && grep -q "ERROR:" "$dir/stdout.txt"; then
    echo "[$(date '+%m-%d %H:%M')] 跳過 $(basename "$dir")（上次中途結束；要重跑請刪掉 stdout.txt）"; exit 0
  fi
  cd "$dir"
  echo "[$(date '+%m-%d %H:%M')] 開始 $(basename "$dir")：$(basename "$bin") ${arg}"
  start=$(date +%s)
  set +e
  "$bin" -i "$CFG" -w "$WL" $arg < /dev/null > stdout.txt 2>&1
  rc=$?
  set -e
  echo "[$(date '+%m-%d %H:%M')] 結束 $(basename "$dir") exit=${rc}，$(( ($(date +%s) - start) / 60 )) 分鐘，$(run_result stdout.txt)"
  exit 0
fi

# ---------------------------------------------------------------- 準備執行目錄
# 把 XML 裡 <tag>數字</tag> 全部改成指定值，並確認改成功
set_xml() {
  local file=$1 tag=$2 val=$3
  sed -i.sedtmp -E "s#<${tag}>[0-9]+</${tag}>#<${tag}>${val}</${tag}>#g" "$file" && rm -f "$file.sedtmp"   # -i.sedtmp：macOS 和 Linux/WSL 都能用
  grep -q "<${tag}>${val}</${tag}>" "$file" || { echo "!! $file 的 ${tag} 設定失敗" >&2; exit 1; }
}

if [ "$WORKLOAD" = "tpcc" ]; then
  [ -f "$TRACE_DIR/$TRACE" ] || { echo "!! 找不到 $TRACE_DIR/${TRACE}，請先用 scripts/trace/trace_handler.py 轉換" >&2; exit 1; }
fi
for s in $SCHEMES; do
  bin=$(binary_for "$s")
  [ -x "$bin" ] || { echo "!! 找不到 ${bin}，請先用 scripts/build.sh 編譯" >&2; exit 1; }
  dir=$(dir_for "$s")
  mkdir -p "$dir"
  cp "$ROOT/atc19/$CFG" "$WL_SRC/$WL" "$dir/"
  set_xml "$dir/$CFG" Queue_Fetch_Size "$QFETCH"
  if [ -n "$ERS_READ_THRESHOLD_NS" ]; then
    set_xml "$dir/$CFG" Preferred_suspend_erase_time_for_read "$ERS_READ_THRESHOLD_NS"
  fi
  if [ "$WORKLOAD" = "starve" ]; then
    # 作者原檔的結束標籤寫錯了（</<Generated_Aligned_Addresses>），只修複本
    sed -i.sedtmp 's#</<Generated_Aligned_Addresses>#</Generated_Aligned_Addresses>#' "$dir/$WL" && rm -f "$dir/$WL.sedtmp"
    if grep -q "</<" "$dir/$WL"; then echo "!! $dir/$WL 的標籤修正失敗" >&2; exit 1; fi
  fi
  if [ "$WORKLOAD" = "act" ]; then
    set_xml "$dir/$WL" Average_No_of_Reqs_in_Queue 3
  fi
  if [ "$WORKLOAD" = "tpcc" ]; then
    # 檔案裡註解掉的 synthetic 區塊也會被改到，沒有影響
    set_xml "$dir/$WL" Initial_Occupancy_Percentage "$OCC"
    set_xml "$dir/$WL" Relay_Count "$RELAY"
    ln -sf "$TRACE_DIR/$TRACE" "$dir/$LINK"        # 用連結，不必複製大 trace
    [ -f "$dir/$LINK" ] || { echo "!! $(basename "$dir") 的 trace 連結失敗" >&2; exit 1; }
  fi
done
echo ">> workload：${WORKLOAD}，結果目錄：$OUT"
if [ "$WORKLOAD" = "tpcc" ]; then echo ">> trace：$TRACE_DIR/${TRACE}（重播 ${RELAY} 輪），佔用率 ${OCC}%"; fi
if [ "$WORKLOAD" = "act" ]; then echo ">> ACT ${MAG}×：128KB read / 128KB write 各 $((24 * MAG)) 個/秒，1.5KB read $((2000 * MAG)) 個/秒"; fi
if [ -n "$ERS_READ_THRESHOLD_NS" ]; then echo ">> XML erase read suspend 門檻：${ERS_READ_THRESHOLD_NS} ns"; fi
echo ">> 方案：${SCHEMES}（binary 後綴 '${VARIANT}'，Queue_Fetch_Size ${QFETCH}，T-ES N=${N}ms，同時最多 ${JOBS} 個）"

if [ "${DRY:-0}" = "1" ]; then echo ">> DRY=1：只建立目錄，不執行"; exit 0; fi
printf '%s\n' $SCHEMES | xargs -P "$JOBS" -I{} bash "$SELF" __one {}

echo ">> 全部完成，結果在 $OUT/"
