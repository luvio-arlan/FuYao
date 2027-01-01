#!/bin/bash
# 单向同步源码。既不提交也不上传，不改本地分支的历史。
set -euo pipefail
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR GIT_OBJECT_DIRECTORY
repo=https://github.com/luvio-arlan/FuYao.git

clean_main() {
    local dir="$1" state url changes flags
    [[ -d "$dir/.git" && ! -L "$dir" && ! -L "$dir/.git" ]] || return 1
    url=$(git -C "$dir" config --get remote.origin.url) || return 1
    case "$url" in
        "$repo"|"${repo%.git}"|git@github.com:luvio-arlan/FuYao.git) ;;
        *) return 1 ;;
    esac
    [[ $(git -C "$dir" symbolic-ref -q HEAD) == refs/heads/main ]] || return 1
    for state in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD rebase-apply rebase-merge BISECT_START sequencer index.lock; do
        [[ ! -e "$dir/.git/$state" ]] || return 1
    done
    flags=$(git -C "$dir" ls-files -v | cut -c1 | sort -u) || return 1
    [[ "$flags" == H ]] || return 1
    changes=$(git -C "$dir" --no-optional-locks status --porcelain --untracked-files=normal --ignore-submodules=none) || return 1
    [[ -z "$changes" ]]
}

verify_main() {
    local dir="$1" tip local_head
    clean_main "$dir" || { echo "该目录不是干净的扶摇 main 分支。" >&2; return 1; }
    local_head=$(git -C "$dir" rev-parse HEAD)
    tip=$(git -C "$dir" ls-remote --exit-code origin refs/heads/main)
    if [[ "$tip" != "$local_head"$'\t'refs/heads/main ]]; then
        printf '本地 %s\n远端 %s\n请重新同步。\n' "$local_head" "$tip" >&2
        return 1
    fi
    printf '已核对 GitHub main  %s\n工作区  %s\n' "$local_head" "$dir"
}

sync_main() {
    local check=0 dir script_dir target sha
    if [[ "${1:-}" == --check ]]; then check=1; shift; fi
    if [[ $# -gt 1 || "${1:-}" == -* ]]; then
        echo "用法  sync_main.command [--check] [扶摇工作区路径]" >&2
        return 2
    fi
    script_dir=$(cd "$(dirname "$0")" && pwd -P)
    dir="$HOME/FuYao-main"
    if [[ -d "$script_dir/../.git" && "${script_dir##*/}" == scripts ]]; then dir="${script_dir%/*}"; fi
    if [[ $# == 1 ]]; then dir="${1%/}"; fi
    [[ -n "$dir" ]] || return 2
    if [[ $check == 1 ]]; then verify_main "$dir"; return; fi
    for target in "$dir" "$dir-clean"; do
        if [[ ! -e "$target" && ! -L "$target" ]]; then
            git clone --single-branch --branch main --no-tags -- "$repo" "$target"
        elif clean_main "$target"; then
            git -C "$target" fetch --no-recurse-submodules --no-tags origin refs/heads/main
            sha=$(git -C "$target" rev-parse FETCH_HEAD)
            if ! git -C "$target" merge-base --is-ancestor HEAD "$sha"; then
                printf '保留本地提交  %s\n' "$target"
                continue
            fi
            clean_main "$target" || return 1
            git -C "$target" -c merge.autoStash=false merge --ff-only --no-overwrite-ignore --no-edit "$sha"
        else
            printf '保留原目录与未提交内容  %s\n' "$target"
            continue
        fi
        verify_main "$target"
        return
    done
    echo "两个目录均有本地状态，请指定一个新的工作区路径。" >&2
    return 1
}

sync_main "$@"
