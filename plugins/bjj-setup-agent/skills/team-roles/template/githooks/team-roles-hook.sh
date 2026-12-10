#!/bin/sh
# team-roles hook entry —— 这一行是团队角色闸门入口的识别标志，改动时保留。
#
# 团队角色闸门的 pre-commit、commit-msg 与 pre-push 入口。用法：由共用的分派入口以 `sh <本文件> <hook 名> "$@"` 调用
# （team-roles-install.sh 把本文件装成 hooks/<hook 名>.d/team-roles），或由别的 hook 体系调用
# `sh .githooks/team-roles-hook.sh pre-commit`、`sh .githooks/team-roles-hook.sh commit-msg "$1"`、
# `sh .githooks/team-roles-hook.sh pre-push "$@"`（原样转发 stdin）。pre-commit 给新写的行补提交者的出处代号，另两道检查。
# 执行的是基点上已提交的那份 .githooks/team-roles-gate.py，与当前签出了什么、本次改成了什么都无关；基点与闸门取配置的基点相同：
# pre-push 时，远端已有这个分支就是它的远端 sha，否则是本次新增的第一父链上最早那个提交的父提交，没有新增提交时是被推的提交本身；
# 每个 ref 各用自己基点上的闸门、只查自己那一行，一起推的旧分支带着旧版闸门也影响不到别的 ref。
# pre-commit 与 commit-msg 时按同样的办法从 HEAD 往回找。找不到脚本（还没装闸门、还没有已发布的历史、删除分支）就放行。
# 找不到 python3 时：推送前拦下（放行等于不检查，拦下的代价只是换个终端推送）；提交时只提示、放行，推送前那一道还会查。

# base_of <提交>：打印它沿第一父提交往回第一个已在远端上的提交；它本身已在远端上就是它自己。还没有已发布的历史时失败。
base_of() {
  _first=$(git rev-list --first-parent --reverse "$1" --not --remotes 2>/dev/null | head -n 1)
  if [ -z "${_first}" ]; then
    printf '%s\n' "$1"
  else
    git rev-parse -q --verify "${_first}^1" 2>/dev/null
  fi
}

# run_gate <闸门 blob> <stdin> <参数>...
run_gate() {
  _blob=$1 _input=$2
  shift 2
  # -I：不把当前目录放进 sys.path、忽略 PYTHON* 环境变量，仓库根下的同名 .py 才遮不住标准库。
  # 脚本按字节读进来再执行，不经命令行参数，免得非 UTF-8 的 locale 把源码里的中文解坏。
  printf '%s\n' "${_input}" | python3 -I -c '
import subprocess, sys
src = subprocess.run(["git", "cat-file", "blob", sys.argv[1]], stdout=subprocess.PIPE, check=True).stdout
sys.argv = ["team-roles-gate.py"] + sys.argv[2:]
exec(compile(src, "team-roles-gate.py", "exec"), {"__name__": "__main__"})
' "${_blob}" "$@"
}

# python3 找不到时：推送前拦下（放行等于不检查）；提交时只提示、放行，推送前那一道还会查。
need_python() {
  command -v python3 >/dev/null 2>&1 && return 0
  if [ "${hook}" != pre-push ]; then
    echo "团队角色闸门：PATH 里找不到 python3，提交时没有检查，推送前会再查。" >&2
    exit 0
  fi
  echo "团队角色闸门：PATH 里找不到 python3，无法检查，已拦下推送。请在能找到 python3 的终端里推送。" >&2
  exit 1
}

hook=${1:-}
[ $# -eq 0 ] || shift
case "${hook}" in
  pre-commit | commit-msg)
    blob=
    head=$(git rev-parse -q --verify HEAD 2>/dev/null) &&
      base=$(base_of "${head}") &&
      blob=$(git rev-parse -q --verify "${base}:.githooks/team-roles-gate.py" 2>/dev/null) || blob=
    [ -n "${blob}" ] || exit 0
    need_python
    if [ "${hook}" = pre-commit ]; then
      run_gate "${blob}" "" --pre-commit
    else
      run_gate "${blob}" "" --commit-msg "${1:-}"
    fi
    ;;
  *)
    input=$(cat)
    status=0
    while read -r lref local rref remote; do
      case "${local}" in '' | *[!0]*) ;; *) continue ;; esac
      [ -n "${local}" ] || continue
      base=
      case "${remote}" in '' | *[!0]*) git cat-file -e "${remote}^{commit}" 2>/dev/null && base=${remote} ;; esac
      [ -n "${base}" ] || base=$(base_of "${local}") || continue
      blob=$(git rev-parse -q --verify "${base}:.githooks/team-roles-gate.py" 2>/dev/null) || continue
      need_python
      run_gate "${blob}" "${lref} ${local} ${rref} ${remote}" --pre-push || status=1
    done <<EOF_INPUT
${input}
EOF_INPUT
    exit "${status}"
    ;;
esac
