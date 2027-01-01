#!/bin/zsh
# Exercise Apple's local transcriber without recording from a real microphone.
# Needs English (US) and Mandarin (mainland China) downloaded in Voice settings.
set -eu
if [[ "${1:-}" == "--office" ]]; then
    shift
    case "${1:-}" in
        en|zh) export FUYAO_TEST_OFFICE_SPEECH="$1"; shift ;;
        *) echo "Usage: $0 --office en|zh [--{standard,compatible}-{en,zh}]" >&2; exit 2 ;;
    esac
fi
case "${1:-}" in
    "") ;;
    --compatible-en|--compatible-zh|--standard-en|--standard-zh)
        export FUYAO_TEST_LOCALE="${1##*-}"
        recognizer="${1%-*}"
        export FUYAO_TEST_RECOGNIZER="${recognizer#--}"
        [[ "${FUYAO_TEST_OFFICE_SPEECH:-$FUYAO_TEST_LOCALE}" == "$FUYAO_TEST_LOCALE" ]] || exit 2 ;;
    *) echo "Usage: $0 [--{standard,compatible}-{en,zh}]" >&2; exit 2 ;;
esac
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIR="$(mktemp -d "${TMPDIR:-/tmp}/fuyao-asr-XXXXXXXX")"
trap 'rm -rf "$DIR"' EXIT
if [[ -n "${FUYAO_TEST_OFFICE_SPEECH:-}" ]]; then
    if [[ "$FUYAO_TEST_OFFICE_SPEECH" == en ]]; then
        say -v Samantha -o "$DIR/form.aiff" "Set name to Jamie, and city to London, but do not submit."
        say -v Samantha -o "$DIR/negative.aiff" "Do not click Send."
        say -v Samantha -o "$DIR/long.aiff" "Compare the prices in both files and tell me which supplier has the lowest total cost including delivery and tax."
        say -v Samantha -o "$DIR/change.aiff" "Show numbers, [[slnc 120]] no, show fields instead."
        say -v Samantha -o "$DIR/chain.aiff" "Show fields. [[slnc 1000]] Where is the send button? [[slnc 1000]] Stop now."
    else
        say -v Tingting -o "$DIR/form.aiff" "姓名填入李明，城市填入伦敦，先不要提交。"
        say -v Tingting -o "$DIR/negative.aiff" "不要点击发送。"
        say -v Tingting -o "$DIR/long.aiff" "比较这两个文件里面的报价，告诉我哪家供应商的含税价格加上运费以后最便宜。"
        say -v Tingting -o "$DIR/change.aiff" "显示编号，[[slnc 120]]不对，改成显示输入框。"
        say -v Tingting -o "$DIR/chain.aiff" "显示输入框。[[slnc 1000]]发送按钮在哪里？[[slnc 1000]]停一下。"
    fi
    cd "$ROOT/apps/macos"
    FUYAO_TEST_SPEECH="$DIR" swift test --filter OfficeSpeechTests
    exit
fi
say -v Tingting -o "$DIR/zh-fields.aiff" '显示输入框'
say -v Samantha -o "$DIR/en-fields.aiff" 'Show fields'
say -v Tingting -o "$DIR/zh-where.aiff" '发送按钮在哪里'
say -v Samantha -o "$DIR/en-where.aiff" 'Where is the send button?'
say -v Samantha -o "$DIR/en-stop.aiff" 'Stop now'
say -v Tingting -o "$DIR/zh-stop.aiff" '停一下'
say -v Tingting -o "$DIR/zh-approve.aiff" '确认执行'
say -v Samantha -o "$DIR/en-approve.aiff" 'Confirm.'
say -v Tingting -o "$DIR/zh-handoff.aiff" '确认执行。[[slnc 1200]]显示输入框'
say -v Samantha -o "$DIR/en-handoff.aiff" 'Confirm. [[slnc 1200]]Show fields.'
say -v Tingting -o "$DIR/zh-read.aiff" '朗读回答'
say -v Tingting -o "$DIR/zh-readback.aiff" '把回答读出来'
say -v Samantha -o "$DIR/en-read.aiff" 'Read the answer.'
say -v Tingting -o "$DIR/zh-resume.aiff" '继续读'
say -v Samantha -o "$DIR/en-resume.aiff" 'Continue reading.'
say -v Tingting -o "$DIR/zh-copy.aiff" '复制回答'
say -v Samantha -o "$DIR/en-copy.aiff" 'Copy the answer.'
say -v Tingting -o "$DIR/zh-model.aiff" '使用本机模型'
say -v Samantha -o "$DIR/en-model.aiff" 'Use the local model.'
cd "$ROOT/apps/macos"
FUYAO_TEST_SPEECH="$DIR" swift test --filter "SpokenCommandTests|QuietSpeechTests"
