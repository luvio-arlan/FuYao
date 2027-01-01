#!/bin/zsh
# 跨进程核对：扶摇去点、去拖、去滚另一个应用，看对方到底收到没有。约 20 秒，期间靶子会到最前面一下。
# 单元测试只能点自己的窗口，点别人的窗口坐标换算不同，要靠它才测得出来。
# 需要：本机签名证书（scripts/make_cert.sh），且扶摇已获准操作所有应用。
# --forms 额外检查原生 WebKit 表单，测试应用没有提交或联网能力。
# --drafts 检查组合保存和一次撤回。--blur 检查失焦提交时没有投递。
# --hidden 检查没有挂进控件树的输入框和按钮，还需要录屏权限。
#   每跑一次，系统都会弹窗问一次录屏，先和正在用电脑的人说一声。其余两项不截屏。
set -u
mode="${1:---clicks}"
variant=original
case "$mode" in
  --drafts) mode=--forms; variant=safe ;;
  --blur) mode=--forms; variant=blur ;;
esac
case "$mode" in --clicks) target=Target ;; --forms) target=Form ;; --hidden) target=Hidden ;; *) echo 'Usage: scripts/click_check.sh [--forms|--drafts|--blur|--hidden]' >&2; exit 2 ;; esac
cd "${0:A:h}/.."
require_desktop() {
  if ioreg -n Root -d 1 | grep -q '"CGSSessionScreenIsLocked"=Yes'; then
    echo "跳过跨应用测试，桌面已锁定。" >&2
    exit 77
  fi
}
require_desktop
D=$(mktemp -d) || exit 1; X="$D/FuYao.app"; T="$D/Target.app"
S=(); LS=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
cleanup() {
  if (( $#S > 0 )); then kill $S 2>/dev/null || true; fi
  # 副本由 open 启动，不在 $S 里。路径是这次独有的，不会碰到正式版。
  pkill -f "$X/Contents/MacOS/FuYao" 2>/dev/null || true
  $LS -u "$X" 2>/dev/null || true
  rm -rf "$D"
}
trap cleanup EXIT

mkdir -p "$T/Contents/MacOS" "$D/support"
if [[ $mode == --forms ]]; then
    mkdir -p "$T/Contents/Resources"
    cp scripts/click_check/Form.html "$T/Contents/Resources/" || exit 1
fi
( swiftc -O "scripts/click_check/$target.swift" -o "$T/Contents/MacOS/Target" ) & A=$!
scripts/package_app.sh --dev >"$D/build.log" 2>&1 || { tail -20 "$D/build.log"; exit 1 }
wait $A || exit 1
plutil -create xml1 "$T/Contents/Info.plist"
for k v in CFBundleIdentifier app.fuyao.target CFBundleExecutable Target CFBundleName 点击靶子 CFBundlePackageType APPL; do plutil -insert $k -string $v "$T/Contents/Info.plist"; done

# 用正式版的标识和证书签一份临时副本，才有辅助功能许可；用完即删。
cp -R build/dev/扶摇开发版.app "$X"
plutil -replace CFBundleIdentifier -string app.fuyao.mac "$X/Contents/Info.plist"
codesign --force --sign "FuYao Local Signing" --options runtime --entitlements apps/macos/FuYao.entitlements "$X" 2>/dev/null || { echo "没有签名证书，先跑 scripts/make_cert.sh"; exit 1 }

if [[ $mode == --hidden ]]; then
cat > "$D/plan.json" <<'JSON'
[
  {"call":"act","args":{"steps":[{"do":"type","target":"$搜索音乐","text":"周杰伦","replace":true},{"do":"key","key":"return"}]}},
  {"call":"act","args":{"steps":[{"do":"click","target":"$播放全部"}]}},
  {"call":"finish","args":{"summary":"在放了。","outcome":"done"}}
]
JSON
elif [[ $mode == --clicks ]]; then
cat > "$D/plan.json" <<'JSON'
[
  {"call":"act","args":{"steps":[{"do":"click","target":"$只认鼠标"}]}},
  {"call":"finish","args":{"summary":"打开了。","outcome":"done"}},
  {"call":"act","args":{"steps":[{"do":"click","target":"$只认鼠标"}]}},
  {"call":"finish","args":{"summary":"打开了。","outcome":"done"}},
  {"call":"act","args":{"steps":[{"do":"key","key":"down"}]}},
  {"call":"finish","args":{"summary":"按了。","outcome":"done"}},
  {"call":"act","args":{"steps":[{"do":"click","target":"$只认鼠标","button":"right"}]}},
  {"call":"finish","args":{"summary":"打开了。","outcome":"done"}},
  {"call":"act","args":{"steps":[{"do":"drag","target":"$只认鼠标","onto":"$收件盘"}]}},
  {"call":"finish","args":{"summary":"拖过去了。","outcome":"done"}},
  {"call":"act","args":{"steps":[{"do":"click","target":"$只认鼠标"}]}},
  {"call":"finish","args":{"summary":"打开了。","outcome":"done"}}
]
JSON
fi
if [[ $mode != --forms ]]; then
python3 scripts/fake_model.py "$D/plan.json" 0 5 >"$D/port" 2>"$D/service.log" & S+=$!
for i in {1..50}; do [[ -s "$D/port" ]] && break; sleep 0.1; done
port="$(head -1 "$D/port")"
[[ "$port" == <1-65535> ]] || { cat "$D/service.log"; exit 1; }
fi
require_desktop
if [[ -n "${FUYAO_TEST_IDLE:-}" ]]; then
  seconds=$(ioreg -c IOHIDSystem | awk -F= '/"HIDIdleTime"/ {print int($2/1e9);exit}')
  if (( seconds < FUYAO_TEST_IDLE )); then echo "键鼠正在使用，跳过跨应用测试。" >&2; exit 77; fi
fi
FUYAO_FORM_CASE=$variant "$T/Contents/MacOS/Target" > "$D/target" 2>/dev/null & S+=$!
for i in {1..50}; do grep -q READY "$D/target" && break; sleep 0.1; done
r=(${=$(grep READY "$D/target")})
if [[ $mode == --hidden ]]; then
(( $#r == 2 )) || { echo "靶子没起来"; exit 1 }
cat > "$D/script" <<S
wait 400
model Local|chat|http://127.0.0.1:$port/v1|demo-model
may app.fuyao.target
work $r[2]
front
say 在自绘播放器里搜索周杰伦并播放
idle
print 搜索并播放
print 完了
quit
S
elif [[ $mode == --forms && $variant != original ]]; then
(( $#r == 3 )) || { echo "网页靶子没起来"; exit 1 }
cat > "$D/script" <<S
lang english
wait 700
workForm $r[2]|$r[3]
say 工号填 00042，部门填研发，存个草稿，别交
idle
wait 300
print draft-result
S
if [[ $variant == safe ]]; then
cat >> "$D/script" <<S
say Undo these fields
idle
wait 300
print restored
S
fi
printf 'print 完了\nquit\n' >>"$D/script"
elif [[ $mode == --forms ]]; then
(( $#r == 3 )) || { echo "网页靶子没起来"; exit 1 }
cat > "$D/script" <<S
lang english
wait 700
workForm $r[2]|$r[3]
say Show fields
idle
numbers
print fields
say Fill Name with Invalid; Password with DoNotType
idle
print protected
say Fill Name with Jamie Chen; Email with student@example.invalid; Message with “Hello, world!”
idle
wait 300
print filled
say Undo these fields
idle
wait 200
print restored
say 姓名填入林青，邮箱填入student@example.invalid，正文填入「你好，世界」
idle
wait 200
print filled-again
foregroundFixture $r[2]
say Where is the Submit button?
idle
print pointed
say 依次指给我看：姓名、邮箱、提交
idle
print guide-name
say Next step
idle
print guide-email
say 下一步
idle
print guide-submit
say Stop guiding
idle
print guide-done
say Click Submit
idle
print confirm
decline
wait 250
print 完了
quit
S
else
(( $#r == 6 )) || { echo "靶子没起来"; exit 1 }
cat > "$D/script" <<S
wait 400
model Local|chat|http://127.0.0.1:$port/v1|demo-model
may app.fuyao.target
work $r[2]
front
say 打开那个会话
idle
print 第一次：靶子不在最前
key
say 再打开一次
idle
print 第二次：靶子在最前，键盘在扶摇的面板上
key
say 往下按一下
idle
print 第三次：按键
say 右键看看那个会话
idle
print 右键
say 把那个会话拖到收件盘
idle
print 拖动
roll $r[2] $r[3] $r[4]
wait 300
roll $r[2] $r[5] $r[6]
wait 600
say 再打开那个会话
idle
print 遮挡
print 完了
quit
S
fi
# 会短暂抢走焦点，等键鼠闲下来再开始，最多等 30 秒。
idle() { ioreg -c IOHIDSystem | awk -F= '/"HIDIdleTime"/ {print int($2/1e9); exit}' }
for i in {1..30}; do (( $(idle) >= 3 )) && break; sleep 1; done
require_desktop
if (( $(idle) < 3 )); then echo "键鼠仍在使用，跳过跨应用测试。" >&2; exit 77; fi
capture=1; [[ $mode == --hidden ]] && capture=0
open -n --stdout "$D/out" --env FUYAO_NO_CAPTURE=$capture --env FUYAO_SUPPORT_DIR="$D/support" --env FUYAO_SCRIPT="$D/script" "$X"
# 新装的程序头一次认字要准备十几秒。
for i in {1..160}; do grep -q 完了 "$D/out" 2>/dev/null && break; sleep 0.25; done

bad=0
check() { if grep -Eq "$2" "$3"; then echo "通过  $1"; else echo "没过  $1"; bad=1; fi }
if [[ $mode == --hidden ]]; then
  check "搜索框收到文字并提交" "^SEARCH 周杰伦$" "$D/target"
  check "按钮被按下" "^PLAY 周杰伦$" "$D/target"
  check "每一步都核实" "a0003 .* verified" "$D/out"
elif [[ $mode == --forms && $variant != original ]]; then
  check "起始表单为空" '^FORM \|\|0$' "$D/target"
  check "没有上传" "egress: 0" "$D/out"
  if grep -Eq '^FORM SUBMITTED|^FORM .*\|[1-9][0-9]*$' "$D/target"; then echo "没过  提交或触碰了密码框"; bad=1; fi
  if [[ $variant == safe ]]; then
    check "工号和部门均正确" '^FORM 00042\|研发\|0$' "$D/target"
    check "读回草稿" "answer: done Draft contents verified" "$D/out"
    check "恢复前像" "Restored 2 fields" "$D/out"
    [[ $(grep -c '^FORM SAVED ' "$D/target") == 1 ]] || { echo "没过  保存次数"; bad=1; }
    [[ $(grep -c '^FORM ||0$' "$D/target") == 2 ]] || { echo "没过  页面恢复"; bad=1; }
  else
    check "禁止失焦提交" 'may submit automatically' "$D/out"
    if grep -Eq '^FORM (input|change|SAVED|[0-9])' "$D/target" || grep -Eq 'a[0-9]{4} |answer: done' "$D/out"; then echo "没过  预览时动了手或报了完成"; bad=1; fi
  fi
elif [[ $mode == --forms ]]; then
  check "找到普通栏位" '^markers: \["1 Name", "2 Email", "3 Message"\]$' "$D/out"
  if grep -Eq "^markers: .*Password" "$D/out"; then echo "没过  密码框出现了编号"; bad=1; else echo "通过  没有给密码框编号"; fi
  check "浏览器收到全部内容" "^FORM Jamie Chen\\|student@example.invalid\\|Hello, world!\\|0$" "$D/target"
  if grep -Eq '^FORM (Invalid|SUBMITTED)|^FORM .*\|[1-9][0-9]*$' "$D/target"; then echo "没过  提交或触碰了受保护的表单"; bad=1; else echo "通过  没有提交或改动受保护的内容"; fi
  check "三栏已读回" "Checked 3 fields" "$D/out"
  check "三栏可一次恢复" "Restored 3 fields" "$D/out"
  check "中文指令填写英文表单" '^FORM 林青\|student@example.invalid\|你好，世界\|0$' "$D/target"
  [[ $(grep -c '^FORM |||0$' "$D/target") == 2 ]] && echo "通过  页面恢复为空" || { echo "没过  页面没有恢复"; bad=1; }
  check "靶子在前台，键盘在面板" "^fixture front: true panel key: true" "$D/out"
  check "页面上标出提交的位置" "Submit is .* of the window" "$D/out"
  check "按顺序指出姓名" "1/3 · Name is " "$D/out"
  check "按顺序指出邮箱" "2/3 · Email is " "$D/out"
  check "按顺序指出提交" "3/3 · Submit is " "$D/out"
  check "指引随时能停" "Guidance stopped" "$D/out"
  check "提交前要求确认" "confirm: .*Submit" "$D/out"
  check "没有上传" "egress: 0" "$D/out"
else
check "点击位置准" "^PAD click 60,50$" "$D/target"
n=$(grep -c "PAD click" "$D/target"); [[ $n == 3 ]] && echo "通过  两次点击加一次拖动，正好按下三次" || { echo "没过  应当按下三次，实际 $n 次"; bad=1 }
check "靶子不在最前：点到并核实" "a0001 .* verified" "$D/out"
check "焦点在扶摇面板：点到并核实" "a0002 .* verified" "$D/out"
k=("${(@f)$(grep -E "^ +key: " "$D/out")}")
if [[ $k[1] == *true* && $k[1] != *点击靶子* && $k[2] == *"true front: 点击靶子"* && $k[3] == *"true front: 点击靶子"* ]]; then echo "通过  三次开始时的情形都摆对了"
else echo "没过  情形没摆对（测试时有人在用电脑？再跑一遍）"; bad=1; fi
check "焦点在扶摇面板：按键送到并核实" "a0003 .* verified" "$D/out"
check "右键点到并核实" "a0004 .* verified" "$D/out"
check "右键位置准，没当成左键" "^PAD right 60,50$" "$D/target"
check "拖动核实" "a0005 .* verified" "$D/out"
check "拖动落在收件盘上" "^PAD drop 收件盘$" "$D/target"
check "原生控件收到滚轮" "^PAD wheel -" "$D/target"
check "网页滚动了" "^WEB scroll [1-9]" "$D/target"
check "新按钮盖住原来的落点" "^COVER ready" "$D/target"
check "说明无法核实落点" "无法确认点击位置|verify the click location" "$D/out"
check "鼠标回退时拒绝点到遮挡物" "a0006 .* (review|failed|stopped|rejected)" "$D/out"
if grep -q '^COVER clicked' "$D/target"; then echo "没过  点到了遮挡物"; bad=1; else echo "通过  遮挡物没有被点到"; fi
fi
(( bad || ${VERBOSE:-0} )) && { cat "$D/target" "$D/out"; grep -hE "platform_accepted|screen_" "$D"/support/*.jsonl(N) </dev/null ; [[ -f "$D/plan.json.log" ]] && cat "$D/plan.json.log" }
exit $bad
