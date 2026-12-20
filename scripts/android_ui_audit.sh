#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
MOBILE="$ROOT/mobile"
API="$ROOT/services/api"
ADB="${ANDROID_HOME:-$HOME/Library/Android/sdk}/platform-tools/adb"
EMULATOR="${ANDROID_HOME:-$HOME/Library/Android/sdk}/emulator/emulator"
FLUTTER="$MOBILE/tool/flutterw"
GO="${GO_BIN:-$HOME/development/go/bin/go}"
if [[ ! -x "$GO" ]]; then
  GO="$(command -v go)"
fi
AVD="${ANDROID_AVD:-Suilian_Pixel_7}"
PORT="${SUILIAN_AUDIT_PORT:-18099}"
RUN_ID="$(date +%Y%m%d-%H%M%S)"
OUT="$ROOT/artifacts/android-ui-audit/$RUN_ID"
LATEST="$ROOT/artifacts/android-ui-audit/latest"
RESULTS="$OUT/results.tsv"
UI_XML="$OUT/window.xml"
API_DB="$OUT/audit.db"
API_LOG="$OUT/api.log"
EMULATOR_LOG="$OUT/emulator.log"
VIDEO="$OUT/ui-test.mp4"
DEVICE_VIDEO="/sdcard/suilian-ai-ui-test-$RUN_ID.mp4"
STARTED_EMULATOR=0
API_PID=""
SCREENRECORD_PID=""
HOST_SCREENRECORD_PID=""
SHOW_TOUCHES_BEFORE=""

mkdir -p "$OUT"
: > "$RESULTS"

cleanup() {
  stop_recording
  restore_show_touches
  if [[ -n "$API_PID" ]]; then
    kill "$API_PID" >/dev/null 2>&1 || true
  fi
  if [[ "$STARTED_EMULATOR" == 1 ]]; then
    "$ADB" emu kill >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT INT TERM

restore_show_touches() {
  if [[ -n "$SHOW_TOUCHES_BEFORE" ]]; then
    "$ADB" shell settings put system show_touches "$SHOW_TOUCHES_BEFORE" >/dev/null 2>&1 || true
    SHOW_TOUCHES_BEFORE=""
  fi
}

start_recording() {
  SHOW_TOUCHES_BEFORE="$("$ADB" shell settings get system show_touches 2>/dev/null | tr -d '\r')"
  [[ "$SHOW_TOUCHES_BEFORE" == "null" || -z "$SHOW_TOUCHES_BEFORE" ]] && SHOW_TOUCHES_BEFORE=0
  "$ADB" shell settings put system show_touches 1 >/dev/null || true
  "$ADB" shell pkill -2 screenrecord >/dev/null 2>&1 || true
  sleep 0.5
  "$ADB" shell 'rm -f /sdcard/suilian-ai-ui-test-*.mp4' >/dev/null 2>&1 || true
  "$ADB" shell screenrecord --bit-rate 8000000 --time-limit 300 "$DEVICE_VIDEO" >/dev/null 2>&1 &
  HOST_SCREENRECORD_PID=$!
  sleep 1
  SCREENRECORD_PID="$("$ADB" shell pidof screenrecord 2>/dev/null | tr -d '\r' | awk '{print $NF}')"
  if [[ -z "$SCREENRECORD_PID" ]]; then
    print -u2 'Unable to start Android screen recording'
    return 1
  fi
  print -r -- "[REC] started screenrecord pid=$SCREENRECORD_PID -> $DEVICE_VIDEO"
}

stop_recording() {
  if [[ -z "$SCREENRECORD_PID" && -z "$HOST_SCREENRECORD_PID" ]]; then
    return
  fi

  local pid="$SCREENRECORD_PID"
  SCREENRECORD_PID=""
  set +e
  if [[ -n "$pid" ]]; then
    print -r -- "[REC] stopping screenrecord pid=$pid"
    "$ADB" shell kill -2 "$pid" >/dev/null 2>&1
  fi
  if [[ -n "$HOST_SCREENRECORD_PID" ]]; then
    wait "$HOST_SCREENRECORD_PID" >/dev/null 2>&1
    HOST_SCREENRECORD_PID=""
  fi
  for _ in {1..20}; do
    local alive="$("$ADB" shell pidof screenrecord 2>/dev/null | tr -d '\r')"
    [[ -z "$alive" ]] && break
    sleep 0.5
  done
  sleep 1
  "$ADB" pull "$DEVICE_VIDEO" "$VIDEO"
  "$ADB" shell rm -f "$DEVICE_VIDEO" >/dev/null 2>&1
  set -e
}

require_file() {
  if [[ ! -x "$1" ]]; then
    print -u2 "Missing executable: $1"
    exit 1
  fi
}

record() {
  print -r -- "$1"$'\t'"$2"$'\t'"$3" >> "$RESULTS"
  print -r -- "[$2] $1: $3"
}

dump_ui() {
  "$ADB" shell uiautomator dump /sdcard/suilian-window.xml >/dev/null
  "$ADB" pull /sdcard/suilian-window.xml "$UI_XML" >/dev/null
}

node_for_desc() {
  local desc="$1"
  dump_ui
  sed -E 's/></>\n</g' "$UI_XML" | grep -F "$desc" | head -1
}

wait_desc() {
  local desc="$1"
  local attempts="${2:-20}"
  local node=""
  local i
  for ((i = 1; i <= attempts; i++)); do
    node="$(node_for_desc "$desc" 2>/dev/null || true)"
    if [[ -n "$node" ]]; then
      return 0
    fi
    sleep 0.5
  done
  return 1
}

scroll_down() {
  "$ADB" shell input swipe 540 1750 540 950 250 >/dev/null
  sleep 0.5
}

scroll_to_top() {
  "$ADB" shell input swipe 540 700 540 1900 250 >/dev/null
  sleep 0.3
  "$ADB" shell input swipe 540 700 540 1900 250 >/dev/null
  sleep 0.4
}

scroll_to_desc() {
  local desc="$1"
  local max_scrolls="${2:-3}"
  local node=""
  local i
  for ((i = 0; i <= max_scrolls; i++)); do
    node="$(node_for_desc "$desc" 2>/dev/null || true)"
    if [[ -n "$node" ]]; then
      return 0
    fi
    if ((i < max_scrolls)); then
      scroll_down
    fi
  done
  return 1
}

tap_desc() {
  local desc="$1"
  local node bounds x1 y1 x2 y2
  node="$(node_for_desc "$desc" || true)"
  if [[ -z "$node" ]]; then
    if scroll_to_desc "$desc" 3; then
      node="$(node_for_desc "$desc" || true)"
    fi
  fi
  if [[ -z "$node" ]]; then
    print -u2 "Unable to find tappable semantics: $desc"
    return 1
  fi
  bounds="$(print -r -- "$node" | sed -E 's/.*bounds="\[([0-9]+),([0-9]+)\]\[([0-9]+),([0-9]+)\]".*/\1 \2 \3 \4/')"
  read x1 y1 x2 y2 <<< "$bounds"
  "$ADB" shell input tap $(((x1 + x2) / 2)) $(((y1 + y2) / 2))
}

capture() {
  local name="$1"
  sleep 0.7
  "$ADB" exec-out screencap -p > "$OUT/$name.png"
  dump_ui
  cp "$UI_XML" "$OUT/$name.xml"
}

assert_desc() {
  local checkpoint="$1"
  local desc="$2"
  local attempts="${3:-10}"
  if wait_desc "$desc" "$attempts"; then
    record "$checkpoint" PASS "$desc"
  else
    record "$checkpoint" FAIL "$desc"
    print -u2 "Assertion failed at $checkpoint: $desc"
    capture "fail_$checkpoint" || true
    return 1
  fi
}

assert_scroll_desc() {
  local checkpoint="$1"
  local desc="$2"
  local max_scrolls="${3:-3}"
  if scroll_to_desc "$desc" "$max_scrolls"; then
    record "$checkpoint" PASS "$desc"
  else
    record "$checkpoint" FAIL "$desc"
    print -u2 "Assertion failed at $checkpoint (with scroll): $desc"
    capture "fail_$checkpoint" || true
    return 1
  fi
}

write_report() {
  local apk="$MOBILE/build/app/outputs/flutter-apk/app-debug.apk"
  local apk_sha="$(shasum -a 256 "$apk" | awk '{print $1}')"
  local device="$("$ADB" shell getprop ro.product.model | tr -d '\r')"
  local android="$("$ADB" shell getprop ro.build.version.release | tr -d '\r')"
  local failures="$(awk -F '\t' '$2 == "FAIL" {count++} END {print count + 0}' "$RESULTS")"
  local total="$(wc -l < "$RESULTS" | tr -d ' ')"
  {
    print -r -- '# 随练 AI Android 真实 UI 审计'
    print -r -- ''
    print -r -- "- 运行时间：$(date '+%Y-%m-%d %H:%M:%S %Z')"
    print -r -- "- 设备：$device / Android $android / AVD $AVD"
    print -r -- "- APK SHA-256：\`$apk_sha\`"
    print -r -- "- API：\`http://10.0.2.2:$PORT\`，日志见 [api.log](api.log)"
    print -r -- "- 结果：$([[ "$failures" == 0 ]] && print "全部 $total 项检查通过" || print "$failures / $total 项失败")"
    print -r -- "- 全程录屏：[ui-test.mp4](ui-test.mp4)"
    print -r -- ''
    print -r -- '## 功能断言'
    print -r -- ''
    print -r -- '| 检查点 | 结果 | 断言 |'
    print -r -- '| --- | --- | --- |'
    while IFS=$'\t' read -r checkpoint result_status assertion; do
      print -r -- "| $checkpoint | $result_status | $assertion |"
    done < "$RESULTS"
    print -r -- ''
    print -r -- '## 真实设备截图'
    print -r -- ''
    print -r -- '| 一键登录 | Onboarding | 首页 | 开练状态卡片 |'
    print -r -- '| --- | --- | --- | --- |'
    print -r -- '| ![](00_login.png) | ![](01_welcome.png) | ![](10_home.png) | ![](10_checkin.png) |'
    print -r -- ''
    print -r -- '| 今日计划 | 轻松一点调整后 | 训练执行 | 零组保护 |'
    print -r -- '| --- | --- | --- | --- |'
    print -r -- '| ![](11_plan.png) | ![](11_plan_adjusted.png) | ![](12_workout.png) | ![](12_zero_set_guard.png) |'
    print -r -- ''
    print -r -- '| 休息倒计时 | 倒计时结束 | 问随练 AI 调整 | 杀进程恢复 |'
    print -r -- '| --- | --- | --- | --- |'
    print -r -- '| ![](12_rest.png) | ![](12_rest_complete.png) | ![](12_coach_sheet.png) | ![](12_crash_recovery.png) |'
    print -r -- ''
    print -r -- '| 训练总结 | 完成后首页 | 完成记录即时打开 | 动作能力 Tab |'
    print -r -- '| --- | --- | --- | --- |'
    print -r -- '| ![](13_summary.png) | ![](14_home_completed.png) | ![](14_completed_record.png) | ![](14_history_capabilities.png) |'
    print -r -- ''
    print -r -- '| 个人中心与教练记忆 | 重启持久化 | 动作库 | 哑铃筛选 |'
    print -r -- '| --- | --- | --- | --- |'
    print -r -- '| ![](15_account_memory.png) | ![](16_relaunch_persisted.png) | ![](10_library.png) | ![](10_library_dumbbell.png) |'
    print -r -- ''
    print -r -- '| 动作详情：起始姿势 | 动作详情：结束姿势 | 原生语音弹窗 |'
    print -r -- '| --- | --- | --- |'
    print -r -- '| ![](10_exercise_detail.png) | ![](10_exercise_detail_end.png) | ![](10_voice_dialog.png) |'
  } > "$OUT/REPORT.md"
  rm -f "$LATEST"
  ln -s "$RUN_ID" "$LATEST"
}

require_file "$ADB"
require_file "$EMULATOR"
require_file "$FLUTTER"
require_file "$GO"

if ! "$ADB" devices | awk 'NR > 1 && $2 == "device" {found=1} END {exit !found}'; then
  "$EMULATOR" -avd "$AVD" -no-window -no-audio -no-boot-anim -gpu swiftshader_indirect >"$EMULATOR_LOG" 2>&1 &
  STARTED_EMULATOR=1
fi

"$ADB" wait-for-device
for _ in {1..120}; do
  [[ "$("$ADB" shell getprop sys.boot_completed 2>/dev/null | tr -d '\r')" == 1 ]] && break
  sleep 1
done

(cd "$API" && "$GO" test ./... && "$GO" build -o bin/api ./cmd/api)
HTTP_ADDR="0.0.0.0:$PORT" DATABASE_PATH="$API_DB" "$API/bin/api" >"$API_LOG" 2>&1 &
API_PID=$!
for _ in {1..50}; do
  curl -sf "http://127.0.0.1:$PORT/healthz" >/dev/null && break
  sleep 0.1
done
curl -sf "http://127.0.0.1:$PORT/healthz" >/dev/null

if [[ "${SKIP_BUILD:-0}" != 1 ]]; then
  (cd "$MOBILE" && "$FLUTTER" analyze && "$FLUTTER" build apk --debug --dart-define="API_BASE_URL=http://10.0.2.2:$PORT")
fi

APK="$MOBILE/build/app/outputs/flutter-apk/app-debug.apk"
"$ADB" install -r "$APK" >/dev/null
"$ADB" shell pm clear ai.suilian.suilian_ai >/dev/null
"$ADB" shell pm grant ai.suilian.suilian_ai android.permission.ACCESS_COARSE_LOCATION >/dev/null
"$ADB" shell pm grant ai.suilian.suilian_ai android.permission.ACCESS_FINE_LOCATION >/dev/null
"$ADB" emu geo fix 121.437 31.188 >/dev/null 2>&1 || true
start_recording
"$ADB" shell am start -W -n ai.suilian.suilian_ai/.MainActivity >/dev/null

# 1. Login & Onboarding
assert_desc login '本机一键登录'
capture 00_login
tap_desc '本机一键登录'
assert_desc welcome '开始设置'
capture 01_welcome
tap_desc '开始设置'
assert_desc gender '继续'
capture 02_gender

for screen in 03_birthday 04_height 05_weight 06_experience 07_limitations 08_optional_note; do
  tap_desc '继续'
  capture "$screen"
done
assert_desc optional_note '保存并开始训练'
tap_desc '保存并开始训练'

# 2. Home
assert_desc home '今天怎么练？'
if wait_desc '环境信息已更新' 18; then
  record home_environment PASS '环境信息已更新'
  assert_desc home_humidity '湿度' 6
else
  record home_environment SKIP '模拟器外网天气服务超时，保留日期栏降级展示'
fi
capture 10_home

# 3. Exercise Library
tap_desc '动作库'
assert_desc exercise_library '想练哪里？'
assert_desc exercise_library_count '找到 873 个动作'
capture 10_library
tap_desc '哑铃'
assert_desc exercise_library_dumbbell '找到 123 个动作'
capture 10_library_dumbbell
tap_desc '哑铃卧推'
assert_desc exercise_detail '动作步骤'
tap_desc '暂停播放'
tap_desc '显示起始姿势'
assert_desc exercise_detail_first_frame '哑铃卧推动作演示，第 1 帧'
capture 10_exercise_detail
tap_desc '显示结束姿势'
assert_desc exercise_detail_second_frame '哑铃卧推动作演示，第 2 帧'
capture 10_exercise_detail_end
tap_desc '返回动作库'
assert_desc exercise_library_return '找到 123 个动作'
"$ADB" shell input keyevent 4
assert_desc home_after_library '今天怎么练？'

# 4. Voice -> native speech dialog (if installed) -> graceful fallback to Quick Check-in card
tap_desc '快速生成今天计划'
sleep 1.5
if wait_desc 'Chinese (China)' 3 || wait_desc 'Google' 2; then
  record voice_dialog PASS '系统原生语音识别弹窗正常拉起'
  capture 10_voice_dialog
  "$ADB" shell input keyevent 4
  sleep 0.8
fi
assert_desc checkin_card '理解并生成计划' 15
assert_desc checkin_duration_chips '40 分'
capture 10_checkin
tap_desc '40 分'
tap_desc '理解并生成计划'

assert_desc plan '今日计划' 25
capture 11_plan
assert_desc plan_duration '预计分钟'
assert_desc plan_strength_sets '力量组'
assert_desc plan_cardio '有氧分钟'
assert_desc plan_actions '开始训练'

# 5. Plan adjustment (轻松一点) - capture adjusted preview, then go back and regenerate 60m plan for multi-set workout test
tap_desc '调整计划'
assert_desc plan_adjust_sheet '轻松一点'
tap_desc '轻松一点'
sleep 1.2
assert_desc plan_adjusted_ready '开始训练'
capture 11_plan_adjusted
"$ADB" shell input keyevent 4
assert_desc home_before_60m '今天怎么练？'
tap_desc '60 分'
tap_desc '理解并生成计划'
assert_desc plan_60m '今日计划' 25

# 6. Workout screen: zero-set guard & reduce-set bug fix on Exercise 1 (2 -> 1 set)
tap_desc '开始训练'
assert_desc workout '动作 1 /'
capture 12_workout

# Zero-set guard before completing any set
tap_desc '结束'
assert_desc zero_set_guard '还没有完成任何一组'
capture 12_zero_set_guard
tap_desc '继续训练'

# Reduce Exercise 1 from 2 sets -> 1 set without completing a set
tap_desc '调整本动作'
assert_desc workout_adjust_sheet '减少一组'
tap_desc '减少一组'
assert_desc reduce_set_action '第 1 组，共 1 组'

# Complete the 1 remaining set of Exercise 1 -> advances cleanly to Exercise 2 (2 sets)
tap_desc '完成本组'
assert_desc workout_ex2 '动作 2 /'

# 7. Exercise 2 (2 sets): reduce rest to 15s, select effort chip, complete set 1 -> triggers rest countdown
for _ in {1..5}; do
  tap_desc '减少休息 15 秒'
done
assert_desc minimum_rest '15 秒'
if node_for_desc '合适' >/dev/null 2>&1; then
  tap_desc '合适'
  record effort_chip PASS '已选中可选体感：合适'
fi
tap_desc '完成本组'
assert_desc rest '跳过休息'
capture 12_rest
assert_desc rest_counting '倒计时结束后会响铃提醒'
assert_desc rest_complete '休息完成' 40
assert_desc rest_zero '0 秒'
assert_desc rest_sound '提示音已响，可以开始下一组'
capture 12_rest_complete
tap_desc '继续训练'

# 8. Live AI Coach FAB sheet
tap_desc '问随练 AI'
assert_desc coach_sheet_title '调整剩余训练'
assert_desc coach_sheet_occupied '器械被占了'
assert_desc coach_sheet_shorten '只剩 15 分钟'
capture 12_coach_sheet
"$ADB" shell input keyevent 4
assert_desc workout_after_coach '动作 2 /'

# 9. Crash recovery mid-workout
"$ADB" shell am force-stop ai.suilian.suilian_ai
"$ADB" shell am start -W -n ai.suilian.suilian_ai/.MainActivity >/dev/null
assert_desc crash_recovery_card '继续未完成训练' 15
assert_desc crash_recovery_sets '已完成 2 组'
capture 12_crash_recovery
tap_desc '继续训练'
assert_desc workout_resumed '动作 2 /'

# 10. Finish early & Summary screen
tap_desc '结束'
assert_desc summary '已为你保存' 15
capture 13_summary
assert_desc summary_truth '本次实际完成 2 个有效组。'
assert_scroll_desc summary_muscles '肌群覆盖' 3
tap_desc '完成，回到首页'

# 11. Completed home & instant record open
assert_desc completed_home '今天练得不错。'
assert_desc restart_training '重新开练'
capture 14_home_completed
tap_desc '今日训练已完成'
assert_desc completed_record_instant '训练记录'
capture 14_completed_record
tap_desc '训练记录'
assert_desc completed_home_return '今天练得不错。'

# 12. History & Exercise Capabilities tab
tap_desc '查看历史'
assert_desc history_records_tab '训练记录'
assert_desc history_caps_tab '动作能力'
tap_desc '动作能力'
sleep 0.7
capture 14_history_capabilities
"$ADB" shell input keyevent 4
assert_desc home_after_history '今天练得不错。'

# 13. Account & Coach Memory (profile icon sits on the right side of the merged header row)
"$ADB" shell input tap 965 316
assert_desc account_memory '教练记忆'
assert_scroll_desc account_export '导出本机 JSON 数据' 2
scroll_to_top
capture 15_account_memory
"$ADB" shell input keyevent 4
assert_desc home_after_account '今天练得不错。'

# 14. Final relaunch persistence
"$ADB" shell am force-stop ai.suilian.suilian_ai
"$ADB" shell am start -W -n ai.suilian.suilian_ai/.MainActivity >/dev/null
assert_desc relaunch_persistence '今天练得不错。'
capture 16_relaunch_persisted

stop_recording
restore_show_touches
write_report
print "Android UI audit passed: $OUT/REPORT.md"
