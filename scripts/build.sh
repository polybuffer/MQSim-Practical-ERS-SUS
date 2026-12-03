#!/usr/bin/env bash
# =============================================================================
# 編譯 MQSim 的各方案 binary（Fig 4 / Fig 5 / Fig 6 共用；D-ES 和作者的 T-ES 共用同一個）
#
# 用法：
#   bash scripts/build.sh                              # 全部編
#   ONLY="TESE" bash scripts/build.sh                  # 只編指定的方案（空白分隔）
#   FIXALL=1 ONLY="IES" bash scripts/build.sh          # 全部 bug 修正 -> bin/MQSim_IES_FIXALL
#   FIXALL=1 OPTS=1 ONLY="IES DES" bash scripts/build.sh   # 全部 bug 修正 + 加速 -> bin/MQSim_IES_FIXALL_OPTS
#
# 選項（環境變數），非預設值會加在檔名後面；同名 binary 已存在時跳過，不會覆蓋：
#   FIX=1     FIX_CHIP_BUFFER_MERGE + FIX_PARTIAL_READ_CHECK（未對齊存取）       -> _FIX
#   FIXW=1    FIX_BARRIER_WRITE_REDISPATCH（被 GC barrier 擋下的 write 重新送出）-> _FIXW
#   FIXR=1    FIX_BARRIER_READ_REDISPATCH（被 GC barrier 擋下的 read 重新送出）  -> _FIXR
#   FIXG=1    FIX_GC_RESUME_SUBMIT_ERASE（延後的 GC 重啟時送出 erase）           -> _FIXG
#   FIXO=1    FIX_OVERFULL_RESUME_BARRIER（空間不足而暫停的 write 恢復時檢查 GC 鎖）-> _FIXO
#             必須和 FIXW=1 一起用
#   FIXU=1    FIX_USER_READ_PRIORITY（host read 排在 partial write 的 update read 前面）-> _FIXU
#   FIXL=1    FIX_DESTAGE_LIST_LEAK（write_to_destage_buffer 沒用到的 list 要釋放，不改行為）-> _FIXL
#   FIXALL=1  全部 bug 修正：FIX、FIXW、FIXR、FIXG、FIXO、FIXU、FIXL     -> _FIXALL
#             不含 OPTS、MP、ACT、DBG（這些要另外指定）
#   OPTS=1    OPT_DESTAGE_SKIP_BLOCKED（跳過被 chip buffer 擋住、不可能前進的等待 write，只加速，結果應完全相同）-> _OPTS
#   MP=1      MULTI_PROCESS_IO_GEN（QD 的每個位置固定是 read 或 write，模擬多個 thread；Fig 3 用）-> _MP
#   ACT=1     ACT_SIMULATION（作者的 ACT 產生器：QD3 = 128KB read、128KB write、1.5KB read 三個 thread；Fig 5 用）-> _ACT
#             不能和 MP=1 一起用；執行時要多給第 6 個參數 ACT 倍率（scripts/run.sh 的 MAG）
#   ACT_STRESS=1  大讀或大寫累積落後超過 10 秒時中止（須 ACT=1，預設關閉）       -> _ACT_STRESS
#   RING=<n>  CHIP_BUFFER_SIZE（預設 2048）                                     -> _R<n>
#   BPMAG=<n> BACK_PRESSUER_BUF_MAG（預設 128）                                 -> _M<n>
#   DBG=1     DBG_STALL_COUNTERS + DBG_BUFFER_STATS（只有計數，不改行為）       -> _DBG
#   GCW=1     DBG_GC_TIMELINE（每 60 秒印 GC/WA 時間序列：program 指令組成、occupancy、page/block 狀態、
#             victim 分布、WA；只有計數，不改行為）                              -> _GCW
#   NRL=1     DBG_NO_REQ_LOG（不寫 per-request 的 .log_read/.log_write，保留週期性的 .log；不改行為）-> _NRL
#   TAG=<s>   檔名最後加 _<s>
#
# 產出：
#   bin/MQSim_BASE   Baseline: erase 不可被打斷
#   bin/MQSim_ES     ES (Wu FAST'12)：保留 erase 進度，觸發 suspend 的 read 多付 100us
#   bin/MQSim_IES    I-ES: 立刻中止目前的 erase step，resume 時重做該 step
#   bin/MQSim_DES    D-ES / T-ES: 執行時第 5 個參數 0 = D-ES, 64 = T-ES(N=64ms)
#   bin/MQSim_IDEAL  Ideal-ES: 任意點 suspend/resume, 懲罰為 0
#   bin/MQSim_TESE   T-ES（論文定義）: 任一 erase 開始執行超過 N ms，所有 chip 改用 D-ES
#                    執行時第 5 個參數 = N（0 = D-ES）
#   bin/MQSim_ESP    ES + resume penalty: 每次 resume 多付 100us 才有進展（read 照樣付 100us）
#   bin/build_<方案>.log  各方案的編譯輸出
#   bin/MQSim_<方案>_ACT  Fig 5 用（ACT=1）
#
# 腳本會暫時修改 src/sim/Sim_Defs.h, 結束時不論成功或失敗都會自動還原
# =============================================================================
set -euo pipefail

# 切到 repo 根目錄（不管腳本放在哪一層）
cd "$(git -C "$(dirname "$0")" rev-parse --show-toplevel)"
ONLY=${ONLY:-}
FIXALL=${FIXALL:-0}                              # 1 = 開啟全部 bug 修正（FIX、FIXW、FIXR、FIXG、FIXO、FIXU、FIXL）；不含 OPTS、MP、ACT、DBG
if [ "$FIXALL" = "1" ]; then FIX=1; FIXW=1; FIXR=1; FIXG=1; FIXO=1; FIXU=1; FIXL=1; fi
FIX=${FIX:-0}                                    # 1 = 開啟 FIX_CHIP_BUFFER_MERGE 和 FIX_PARTIAL_READ_CHECK
if [ "$FIX" = "1" ]; then FIX_VAL=true; SUFFIX=_FIX; else FIX_VAL=false; SUFFIX=; fi
FIXW=${FIXW:-0}                                  # 1 = 開啟 FIX_BARRIER_WRITE_REDISPATCH（被 GC barrier 擋下的 write 解鎖後重新送出），檔名加 _FIXW
if [ "$FIXW" = "1" ]; then FIXW_VAL=true; SUFFIX="${SUFFIX}_FIXW"; else FIXW_VAL=false; fi
FIXR=${FIXR:-0}                                  # 1 = 開啟 FIX_BARRIER_READ_REDISPATCH（被 GC barrier 擋下的 read 重新送出），檔名加 _FIXR
if [ "$FIXR" = "1" ]; then FIXR_VAL=true; SUFFIX="${SUFFIX}_FIXR"; else FIXR_VAL=false; fi
FIXG=${FIXG:-0}                                  # 1 = 開啟 FIX_GC_RESUME_SUBMIT_ERASE（延後的 GC 重啟時送出 erase），檔名加 _FIXG
if [ "$FIXG" = "1" ]; then FIXG_VAL=true; SUFFIX="${SUFFIX}_FIXG"; else FIXG_VAL=false; fi
FIXO=${FIXO:-0}                                  # 1 = 開啟 FIX_OVERFULL_RESUME_BARRIER，檔名加 _FIXO（需要 FIXW）
if [ "$FIXO" = "1" ]; then
  if [ "$FIXW" != "1" ]; then echo "!! FIXO=1 必須和 FIXW=1（或 FIXALL=1）一起用" >&2; exit 1; fi
  FIXO_VAL=true; SUFFIX="${SUFFIX}_FIXO"
else FIXO_VAL=false; fi
RING=${RING:-2048}                               # CHIP_BUFFER_SIZE（作者 2048；須為 8 的倍數且 >= 16），非預設時檔名加 _R<值>
case "$RING" in *[!0-9]*|"") echo "!! RING 必須是數字" >&2; exit 1;; esac
if [ "$RING" -lt 16 ] || [ $((RING % 8)) -ne 0 ]; then echo "!! RING 必須是 8 的倍數且 >= 16" >&2; exit 1; fi
if [ "$RING" != "2048" ]; then SUFFIX="${SUFFIX}_R${RING}"; fi
BPMAG=${BPMAG:-128}                              # BACK_PRESSUER_BUF_MAG（作者 128），非預設時檔名加 _M<值>
case "$BPMAG" in *[!0-9]*|"") echo "!! BPMAG 必須是正整數" >&2; exit 1;; esac
if [ "$BPMAG" -lt 1 ]; then echo "!! BPMAG 必須 >= 1" >&2; exit 1; fi
if [ "$BPMAG" != "128" ]; then SUFFIX="${SUFFIX}_M${BPMAG}"; fi
FIXU=${FIXU:-0}                                  # 1 = 開啟 FIX_USER_READ_PRIORITY，檔名加 _FIXU
if [ "$FIXU" = "1" ]; then FIXU_VAL=true; SUFFIX="${SUFFIX}_FIXU"; else FIXU_VAL=false; fi
FIXL=${FIXL:-0}                                  # 1 = 開啟 FIX_DESTAGE_LIST_LEAK，檔名加 _FIXL
if [ "$FIXL" = "1" ]; then FIXL_VAL=true; SUFFIX="${SUFFIX}_FIXL"; else FIXL_VAL=false; fi
# FIXALL=1 時，修正的部分只寫 _FIXALL（中間的 _R<n>、_M<n> 保留），例如 _FIX_FIXW_FIXR_FIXG_FIXO_R16_FIXU_FIXL -> _FIXALL_R16
if [ "$FIXALL" = "1" ]; then
  rest="${SUFFIX#_FIX_FIXW_FIXR_FIXG_FIXO}"
  SUFFIX="_FIXALL${rest%_FIXU_FIXL}"
fi
OPTS=${OPTS:-0}                                  # 1 = 開啟 OPT_DESTAGE_SKIP_BLOCKED，檔名加 _OPTS
if [ "$OPTS" = "1" ]; then OPTS_VAL=true; SUFFIX="${SUFFIX}_OPTS"; else OPTS_VAL=false; fi
MP=${MP:-0}                                      # 1 = 開啟 MULTI_PROCESS_IO_GEN，檔名加 _MP
if [ "$MP" = "1" ]; then MP_VAL=true; SUFFIX="${SUFFIX}_MP"; else MP_VAL=false; fi
ACT=${ACT:-0}                                    # 1 = 開啟 ACT_SIMULATION，檔名加 _ACT（不能和 MP 一起用）
if [ "$ACT" = "1" ]; then
  if [ "$MP" = "1" ]; then echo "!! ACT=1 不能和 MP=1 一起用" >&2; exit 1; fi
  ACT_VAL=true; SUFFIX="${SUFFIX}_ACT"
else ACT_VAL=false; fi
ACT_STRESS=${ACT_STRESS:-0}
case "$ACT_STRESS" in
  0) ACT_STRESS_VAL=false ;;
  1)
    if [ "$ACT" != "1" ]; then echo "!! ACT_STRESS=1 必須和 ACT=1 一起用" >&2; exit 1; fi
    ACT_STRESS_VAL=true
    SUFFIX="${SUFFIX}_STRESS"
    ;;
  *) echo "!! ACT_STRESS 必須是 0 或 1" >&2; exit 1 ;;
esac
TAG=${TAG:-}                                     # 非空時檔名最後加 _<TAG>（用新檔名，避免覆蓋既有 binary）
DBG=${DBG:-0}                                    # 1 = 開啟 DBG_STALL_COUNTERS 和 DBG_BUFFER_STATS（只有計數，不改行為），檔名加 _DBG
if [ "$DBG" = "1" ]; then DBG_VAL=true; SUFFIX="${SUFFIX}_DBG"; else DBG_VAL=false; fi
GCW=${GCW:-0}                                    # 1 = 開啟 DBG_GC_TIMELINE（只有計數，不改行為），檔名加 _GCW
if [ "$GCW" = "1" ]; then GCW_VAL=true; SUFFIX="${SUFFIX}_GCW"; else GCW_VAL=false; fi
NRL=${NRL:-0}                                    # 1 = 開啟 DBG_NO_REQ_LOG（不寫 per-request log），檔名加 _NRL
if [ "$NRL" = "1" ]; then NRL_VAL=true; SUFFIX="${SUFFIX}_NRL"; else NRL_VAL=false; fi
if [ -n "$TAG" ]; then SUFFIX="${SUFFIX}_${TAG}"; fi

DEFS=src/sim/Sim_Defs.h

# 備份 Sim_Defs.h 結束時還原
cp "$DEFS" "$DEFS.bak"
trap 'mv "$DEFS.bak" "$DEFS"; echo ">> Sim_Defs.h 已還原"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

mkdir -p bin

# sed 用 -i.sedtmp（macOS 的 BSD sed 和 Linux/WSL 的 GNU sed 都支援），改完刪掉備份；不用 -i ''（只有 macOS 能用）
# 把 "#define NAME (數字)" 改成指定的數字
set_num() {
  local name=$1 val=$2
  sed -i.sedtmp -E "s/^([[:space:]]*#define[[:space:]]+${name}[[:space:]]+)\([0-9]+\)/\1(${val})/" "$DEFS" && rm -f "$DEFS.sedtmp"
  if ! grep -qE "^[[:space:]]*#define[[:space:]]+${name}[[:space:]]+\(${val}\)" "$DEFS"; then
    echo "!! 設定 ${name}=${val} 失敗" >&2
    exit 1
  fi
}

# 把 "#define NAME (true|false)" 改成指定的值
set_macro() {
  local name=$1 val=$2
  sed -i.sedtmp -E "s/^([[:space:]]*#define[[:space:]]+${name}[[:space:]]+)\((true|false)\)/\1(${val})/" "$DEFS" && rm -f "$DEFS.sedtmp"
  # 確認真的改成功
  if ! grep -qE "^[[:space:]]*#define[[:space:]]+${name}[[:space:]]+\(${val}\)" "$DEFS"; then
    echo "!! 設定 ${name}=${val} 失敗" >&2
    exit 1
  fi
}

# 參數：方案名 CANCEL CANCEL_TO DEFER_SUS IDEAL_SUS SUS_FAST12 TO_BY_ERASE_AGE [FAST12_RESUME_PENALTY，預設 false]
build() {
  local scheme=$1 out="$1$SUFFIX"
  # 有指定 ONLY 時，不在清單裡的方案跳過
  if [ -n "$ONLY" ] && ! [[ " $ONLY " == *" $scheme "* ]]; then
    return 0
  fi
  echo "=================================================="
  # 不覆蓋既有 binary：同名的已經存在就跳過（要重編請先刪掉它，或加 TAG=<s> 用新檔名）
  if [ -e "bin/MQSim_${out}" ]; then
    echo ">> bin/MQSim_${out} 已存在，跳過（要重編請先刪掉它，或加 TAG=<s>）"
    return 0
  fi
  echo ">> 編譯 ${scheme}"

  set_macro ERS_CANCEL_ENABLE    "$2"
  set_macro ERS_CANCEL_TO_ENABLE "$3"
  set_macro ERS_DEFER_SUS_ENABLE "$4"
  set_macro ERS_IDEAL_SUS_ENABLE "$5"
  set_macro ERS_SUS_FAST12       "$6"
  set_macro ERS_TO_BY_ERASE_AGE  "$7"
  set_macro ERS_FAST12_RESUME_PENALTY "${8:-false}"
  set_macro FIX_CHIP_BUFFER_MERGE  "$FIX_VAL"
  set_macro FIX_PARTIAL_READ_CHECK "$FIX_VAL"
  set_macro DBG_STALL_COUNTERS     "$DBG_VAL"
  set_macro DBG_BUFFER_STATS       "$DBG_VAL"
  set_macro FIX_BARRIER_WRITE_REDISPATCH "$FIXW_VAL"
  set_macro FIX_BARRIER_READ_REDISPATCH "$FIXR_VAL"
  set_macro FIX_GC_RESUME_SUBMIT_ERASE "$FIXG_VAL"
  set_macro FIX_OVERFULL_RESUME_BARRIER "$FIXO_VAL"
  set_macro FIX_USER_READ_PRIORITY "$FIXU_VAL"
  set_macro FIX_DESTAGE_LIST_LEAK  "$FIXL_VAL"
  set_macro OPT_DESTAGE_SKIP_BLOCKED "$OPTS_VAL"
  set_macro DBG_GC_TIMELINE        "$GCW_VAL"
  set_macro DBG_NO_REQ_LOG         "$NRL_VAL"
  set_num   CHIP_BUFFER_SIZE       "$RING"
  set_num   BACK_PRESSUER_BUF_MAG  "$BPMAG"
  set_macro ACT_SIMULATION       "$ACT_VAL"
  set_macro ACT_STRESS_CHECK_ENABLE "$ACT_STRESS_VAL"
  set_macro MULTI_PROCESS_IO_GEN "$MP_VAL"
  # trace workload（Fig 6 TPC-C）的 preconditioning 需要；Fig 4 本來就是 RANDOM_UNIFORM，沒有影響
  set_macro SET_PRECONDION_TO_UNIFORM_RND true

  # 印出目前設定，方便確認
  grep -E "#define (ERS_CANCEL_ENABLE|ERS_CANCEL_TO_ENABLE|ERS_DEFER_SUS_ENABLE|ERS_TO_BY_ERASE_AGE|ERS_IDEAL_SUS_ENABLE|ERS_SUS_FAST12|ERS_FAST12_RESUME_PENALTY|FIX_CHIP_BUFFER_MERGE|FIX_PARTIAL_READ_CHECK|DBG_STALL_COUNTERS|DBG_BUFFER_STATS|FIX_BARRIER_WRITE_REDISPATCH|FIX_BARRIER_READ_REDISPATCH|FIX_GC_RESUME_SUBMIT_ERASE|FIX_OVERFULL_RESUME_BARRIER|FIX_USER_READ_PRIORITY|FIX_DESTAGE_LIST_LEAK|OPT_DESTAGE_SKIP_BLOCKED|DBG_GC_TIMELINE|DBG_NO_REQ_LOG|CHIP_BUFFER_SIZE|BACK_PRESSUER_BUF_MAG|ACT_SIMULATION|ACT_STRESS_CHECK_ENABLE|MULTI_PROCESS_IO_GEN|SET_PRECONDION_TO_UNIFORM_RND)[[:space:]]" "$DEFS"

  make clean > /dev/null
  if ! make -j3 > "bin/build_${out}.log" 2>&1; then
    echo "!! ${scheme} 編譯失敗，請看 bin/build_${out}.log" >&2
    exit 1
  fi
  cp MQSim "bin/MQSim_${out}"
  echo ">> 完成 bin/MQSim_${out}"
}

#            CANCEL CANCEL_TO DEFER_SUS IDEAL_SUS SUS_FAST12 TO_BY_ERASE_AGE
build  BASE   false  false     false     false     false      false
build  ES     true   false     false     false     true       false
build  IES    true   false     false     false     false      false
build  DES    true   true      true      false     false      false
build  IDEAL  true   false     false     true      false      false
build  TESE   true   true      true      false     false      true
build  ESP    true   false     false     false     true       false           true

echo "=================================================="
echo ">> 全部完成："
ls -la bin/MQSim_*
