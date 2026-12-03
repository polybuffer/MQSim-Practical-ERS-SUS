#!/usr/bin/env bash
# =============================================================================
# 用指定的 workload 跑各方案（Fig 4 / Fig 5 / Fig 6 共用）
#
# 用法：
#   WORKLOAD=fio  bash scripts/run.sh                         # FIO（Fig 4：4KB 隨機、70% 讀、QD16、600 秒）
#   WORKLOAD=tpcc bash scripts/run.sh                         # TPC-C trace（Fig 6）
#   WORKLOAD=starve VARIANT=_MP SCHEMES="BASE ES ESP IES" bash scripts/run.sh   # Fig 3 write starvation（作者的 WL_FIO_Starvation.xml，需要 MP 版 binary）
#   WORKLOAD=tpcc VARIANT=_FIXALL_OPTS SCHEMES="IES TES" bash scripts/run.sh
#   WORKLOAD=act VARIANT=_ACT SCHEMES="BASE DES TES IDEAL ES IES" bash scripts/run.sh   # Fig 5（ACT 30×，需要 ACT 版 binary）
#   WORKLOAD=tpcc TRACE=tpcc_1251_align.trace OCC=70 bash scripts/run.sh
#   WORKLOAD=table2 T2=rndwr32 VARIANT=_FIXALL bash scripts/run.sh             # Table 2 的一項（只跑 BASE）
#
#   nohup caffeinate -i env WORKLOAD=fio bash scripts/run.sh > runs/fio.log 2>&1 &   # macOS（caffeinate 防止睡眠）
#   nohup env WORKLOAD=fio bash scripts/run.sh > runs/fio.log 2>&1 &                  # Linux / WSL（電源設定要關掉睡眠）
#
# 選項（環境變數）：
#   WORKLOAD  fio | tpcc | starve | act | table2                         必填
#             starve = Fig 3：atc19/WL_FIO_Starvation.xml（QD2、128KB）。要用 MP 版 binary（MULTI_PROCESS_IO_GEN）
#             才會是一個 read thread + 一個 write thread；複本裡會修正原檔壞掉的 </<Generated_Aligned_Addresses> 標籤
#             act = Fig 5：沿用 Fig 4 的 FIO XML，只把 QD 改成 3。要用 ACT 版 binary（VARIANT 含 _ACT，ACT=1 編譯）。
#             三個 thread 和大小寫死在程式裡：128KB read、128KB write 各 24×MAG 個/秒，1.5KB read 2000×MAG 個/秒；
#             XML 的 Read_Percentage、Request_Size 不會用到
#             table2 = Table 2（模擬器驗證）：沿用 Fig 4 的 FIO XML，依 T2 改讀寫比例、大小、QD、循序/隨機；預設只跑 BASE
#   SCHEMES   要跑的方案，預設 "BASE DES TES TESE IDEAL ES IES"（ES / IES 可能中途結束，放最後）；table2 預設 "BASE"
#   VARIANT   binary 後綴，例如 _FIXALL_OPTS -> bin/MQSim_<方案>_FIXALL_OPTS（用 scripts/build.sh 編）
#   N         T-ES timeout（ms），預設 64；不是 64 時目錄名加 _<N>
#   QFETCH    config 的 Queue_Fetch_Size，預設 512
#   ERS_READ_THRESHOLD_NS  覆寫 erase 剩餘時間的搶占門檻（ns），例如 100000 或 700000
#             預設沿用 config。指定時，預設結果目錄尾端加上 _susth<門檻>
#   JOBS      同時最多跑幾個，預設 2
#   OUT       結果目錄，預設依設定自動命名（見下）
#   MAX_LOST  完成的請求比產生的少幾筆以內還算跑完，預設 0
#   OP        config 的 Overprovisioning_Ratio，預設不改（作者 config 是 0.127；論文 Table 1 寫 7%，即 OP=0.07）
#             有指定時目錄名加 _op<值去掉 0.>，例如 OP=0.07 -> _op07
#   DRY=1     只建立執行目錄（複製並修改 XML、連結 trace），不跑模擬
#   只有 act：
#   MAG       ACT 倍率，預設 30（論文 Fig 5）
#
#   只有 table2：
#   T2        seqrd | seqwr（256KB 循序讀/寫）| rndrd1 | rndwr1（4KB 隨機 QD1）| rndrd32 | rndwr32（4KB 隨機 QD32）  必填
#   T2_QD     循序的 QD，預設 32（論文沒寫；隨機的 QD 由 T2 決定）
#   T2_SEC    模擬幾秒，預設：讀 60、寫 600（隨機寫要等 GC 進入穩態）；不是預設時目錄名加 _<秒>s
#   OCC       Initial_Occupancy_Percentage，預設 99（和 Fig 4 一樣；synthetic 超過 90% 會被 MQSim 降成 90%）
#   只有 tpcc：
#   TRACE     trace 檔名，預設 tpcc_0401_0403.trace（目前 Fig 6 用的）；不是預設時目錄名加 _<trace 名>
#             （作者原始的 tpcc_16disk_small.trace 已搬到 HDD 的 traces/）
#   TRACE_DIR trace 所在目錄，預設 runs/fig6
#   OCC       Initial_Occupancy_Percentage，預設 70
#   RELAY     Relay_Count（trace 重播幾輪），預設 1
#             注意：重播時 log 第 2 欄（延遲）從第 2 輪起是錯的（MQSim bug），分析請加 --lat-from-enqueue
#
# 預設結果目錄（和舊腳本的命名相同）：
#   fio：  runs/fig4<VARIANT 小寫>[_qfetch<Q>][_op<OP>]              例如 runs/fig4_fixall_qfetch65535
#   tpcc： runs/fig6[_<trace 名>][<VARIANT 小寫>][_qfetch<Q>][_op<OP>][_relay<R>_occ<O> | _occ<O>]
#          例如 runs/fig6_fixall_qfetch65535、runs/fig6_tpcc_1251_align_fixall_qfetch65535
#          預設名稱與 trace 目錄相同時，結果目錄加上 _results。
#   table2：runs/table2_<T2><VARIANT 小寫>[_qfetch<Q>][_op<OP>][_occ<O>][_<秒>s]   例如 runs/table2_rndwr32_fixall_qfetch65535
#   starve：runs/starve<VARIANT 小寫>[_qfetch<Q>][_op<OP>]            例如 runs/starve_mp
#   act：  runs/act<VARIANT 小寫>[_mag<MAG>][_qfetch<Q>][_op<OP>]（MAG 不是 30 時才加）例如 runs/act_act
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
if [ "$WORKLOAD" = "table2" ]; then SCHEMES=${SCHEMES:-"BASE"}; else SCHEMES=${SCHEMES:-"BASE DES TES TESE IDEAL ES IES"}; fi
VARIANT=${VARIANT:-}
N=${N:-64}
QFETCH=${QFETCH:-512}
ERS_READ_THRESHOLD_NS=${ERS_READ_THRESHOLD_NS:-}
case "$ERS_READ_THRESHOLD_NS" in *[!0-9]*) echo "!! ERS_READ_THRESHOLD_NS 必須是非負整數" >&2; exit 1;; esac
JOBS=${JOBS:-2}
MAX_LOST=${MAX_LOST:-0}
TRACE_DIR=${TRACE_DIR:-$ROOT/runs/fig6}
LINK=tpcc_16disk_small.trace                     # WL_tpcc.xml 的 File_Path（執行目錄裡用這個名字連結到 trace）
DEFAULT_TRACE=tpcc_0401_0403.trace
TRACE=${TRACE:-$DEFAULT_TRACE}
if [ "$WORKLOAD" = "table2" ]; then OCC=${OCC:-99}; else OCC=${OCC:-70}; fi
OP=${OP:-}
T2=${T2:-}
T2_QD=${T2_QD:-32}
T2_SEC=${T2_SEC:-}
RELAY=${RELAY:-1}
MAG=${MAG:-30}
CFG=LowLatency-SSD_240GB-Config.xml
variant_lc=$(echo "$VARIANT" | tr '[:upper:]' '[:lower:]')
if [ -n "$OP" ]; then
  case "$OP" in 0.[0-9]*) ;; *) echo "!! OP 要是 0.xx 這種小數，例如 0.07" >&2; exit 1;; esac
  op_sfx="_op${OP#0.}"
else op_sfx=; fi
WL_IN=                                          # 來源 XML 檔名（空 = 和 WL 相同）

WL_SRC=$ROOT/atc19                               # workload XML 的來源目錄
case "$WORKLOAD" in
  fio)
    WL=WL_FIO_RND_4KB_Mixed_QD16.xml
    default_out="$ROOT/runs/fig4${variant_lc}"
    if [ "$QFETCH" != "512" ]; then default_out="${default_out}_qfetch${QFETCH}"; fi
    default_out="${default_out}${op_sfx}"
    ;;
  tpcc)
    WL=WL_tpcc.xml
    default_out="$ROOT/runs/fig6"
    if [ "$TRACE" != "$DEFAULT_TRACE" ]; then default_out="${default_out}_${TRACE%.trace}"; fi
    default_out="${default_out}${variant_lc}"
    if [ "$QFETCH" != "512" ]; then default_out="${default_out}_qfetch${QFETCH}"; fi
    default_out="${default_out}${op_sfx}"
    if [ "$RELAY" != "1" ]; then default_out="${default_out}_relay${RELAY}_occ${OCC}"
    elif [ "$OCC" != "70" ]; then default_out="${default_out}_occ${OCC}"; fi
    ;;
  starve)
    WL=WL_FIO_Starvation.xml
    default_out="$ROOT/runs/starve${variant_lc}"
    if [ "$QFETCH" != "512" ]; then default_out="${default_out}_qfetch${QFETCH}"; fi
    default_out="${default_out}${op_sfx}"
    ;;
  act)
    WL=WL_FIO_RND_4KB_Mixed_QD16.xml               # 複本裡 QD 改成 3（作者的 ACT 產生器 assert QD == 3）
    case "$MAG" in *[!0-9]*|""|0) echo "!! MAG 必須是正整數" >&2; exit 1;; esac
    case "$VARIANT" in *_ACT*) ;; *) echo "!! WORKLOAD=act 要用 ACT 版 binary：VARIANT 要含 _ACT（先用 ACT=1 bash scripts/build.sh 編）" >&2; exit 1;; esac
    default_out="$ROOT/runs/act${variant_lc}"
    if [ "$MAG" != "30" ]; then default_out="${default_out}_mag${MAG}"; fi
    if [ "$QFETCH" != "512" ]; then default_out="${default_out}_qfetch${QFETCH}"; fi
    default_out="${default_out}${op_sfx}"
    ;;
  table2)
    # 每一項：讀的比例 位址分布 大小(sector) QD 預設秒數
    case "$T2" in
      seqrd)   t2=(100 STREAMING      512 "$T2_QD" 60)  ;;
      seqwr)   t2=(0   STREAMING      512 "$T2_QD" 600) ;;
      rndrd1)  t2=(100 RANDOM_UNIFORM 8   1        60)  ;;
      rndwr1)  t2=(0   RANDOM_UNIFORM 8   1        600) ;;
      rndrd32) t2=(100 RANDOM_UNIFORM 8   32       60)  ;;
      rndwr32) t2=(0   RANDOM_UNIFORM 8   32       600) ;;
      *) echo "!! WORKLOAD=table2 要指定 T2=seqrd | seqwr | rndrd1 | rndwr1 | rndrd32 | rndwr32" >&2; exit 1 ;;
    esac
    case "$T2_QD" in *[!0-9]*|""|0) echo "!! T2_QD 必須是正整數" >&2; exit 1;; esac
    case "$OCC" in *[!0-9]*|"") echo "!! OCC 必須是整數" >&2; exit 1;; esac
    T2_SEC=${T2_SEC:-${t2[4]}}
    case "$T2_SEC" in *[!0-9]*|""|0) echo "!! T2_SEC 必須是正整數（秒）" >&2; exit 1;; esac
    WL_IN=WL_FIO_RND_4KB_Mixed_QD16.xml
    WL=WL_table2_${T2}.xml                          # log 檔名會是 WL_table2_<T2>.IO_Flow.No_0.log*
    default_out="$ROOT/runs/table2_${T2}${variant_lc}"
    if [ "$QFETCH" != "512" ]; then default_out="${default_out}_qfetch${QFETCH}"; fi
    default_out="${default_out}${op_sfx}"
    if [ "$OCC" != "99" ]; then default_out="${default_out}_occ${OCC}"; fi
    if [ "$T2_SEC" != "${t2[4]}" ]; then default_out="${default_out}_${T2_SEC}s"; fi
    if [ "${t2[1]}" = "STREAMING" ] && [ "$T2_QD" != "32" ]; then default_out="${default_out}_qd${T2_QD}"; fi
    ;;
  *)
    echo "!! 請指定 WORKLOAD=fio | tpcc | starve | act | table2" >&2; exit 1 ;;
esac
if [ -n "$ERS_READ_THRESHOLD_NS" ]; then default_out="${default_out}_susth${ERS_READ_THRESHOLD_NS}"; fi
if [ "$default_out" = "${TRACE_DIR%/}" ]; then default_out="${default_out}_results"; fi
OUT=${OUT:-$default_out}
case "$OUT" in /*) ;; *) OUT="$ROOT/$OUT" ;; esac
WL_IN=${WL_IN:-$WL}
# 明確指定 OUT 時，避免把結果寫到 trace 目錄。
if [ "${OUT%/}" = "${TRACE_DIR%/}" ]; then echo "!! 結果目錄和 trace 目錄相同（${OUT}），請用 OUT= 指定別的目錄" >&2; exit 1; fi
export WORKLOAD SCHEMES VARIANT N QFETCH JOBS MAX_LOST TRACE_DIR TRACE OCC RELAY MAG OUT WL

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
# 把 XML 裡 <tag>值</tag> 全部改成指定值，並確認改成功
set_xml() {
  local file=$1 tag=$2 val=$3
  sed -i.sedtmp -E "s#<${tag}>[^<]+</${tag}>#<${tag}>${val}</${tag}>#g" "$file" && rm -f "$file.sedtmp"   # -i.sedtmp：macOS 和 Linux/WSL 都能用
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
  cp "$ROOT/atc19/$CFG" "$dir/"
  cp "$WL_SRC/$WL_IN" "$dir/$WL"
  set_xml "$dir/$CFG" Queue_Fetch_Size "$QFETCH"
  if [ -n "$OP" ]; then set_xml "$dir/$CFG" Overprovisioning_Ratio "$OP"; fi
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
  if [ "$WORKLOAD" = "table2" ]; then
    set_xml "$dir/$WL" Read_Percentage "${t2[0]}"
    set_xml "$dir/$WL" Address_Distribution "${t2[1]}"
    set_xml "$dir/$WL" Average_Request_Size "${t2[2]}"
    set_xml "$dir/$WL" Average_No_of_Reqs_in_Queue "${t2[3]}"
    set_xml "$dir/$WL" Stop_Time "${T2_SEC}000000000"
    set_xml "$dir/$WL" Initial_Occupancy_Percentage "$OCC"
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
if [ "$WORKLOAD" = "table2" ]; then echo ">> Table 2 ${T2}：讀 ${t2[0]}%、${t2[1]}、$((t2[2] / 2))KB、QD ${t2[3]}、${T2_SEC} 秒、佔用率 ${OCC}%"; fi
if [ -n "$OP" ]; then echo ">> Overprovisioning_Ratio 改成 ${OP}（作者 config 是 0.127）"; fi
if [ "$WORKLOAD" = "act" ]; then echo ">> ACT ${MAG}×：128KB read / 128KB write 各 $((24 * MAG)) 個/秒，1.5KB read $((2000 * MAG)) 個/秒"; fi
if [ -n "$ERS_READ_THRESHOLD_NS" ]; then echo ">> XML erase read suspend 門檻：${ERS_READ_THRESHOLD_NS} ns"; fi
echo ">> 方案：${SCHEMES}（binary 後綴 '${VARIANT}'，Queue_Fetch_Size ${QFETCH}，T-ES N=${N}ms，同時最多 ${JOBS} 個）"

if [ "${DRY:-0}" = "1" ]; then echo ">> DRY=1：只建立目錄，不執行"; exit 0; fi
printf '%s\n' $SCHEMES | xargs -P "$JOBS" -I{} bash "$SELF" __one {}

echo ">> 全部完成，結果在 $OUT/"
