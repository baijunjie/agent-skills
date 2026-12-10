#!/bin/sh
# 在当前 clone 里启用回退闸门：sh .githooks/install.sh [--branches-only|--pr-only] [<常驻守护分支>...]
# 常驻守护分支（通常是主分支）写进本 clone 的 git 配置 revert-gate.branch，替换原有列表；各 worktree
# 分支记录的目标分支另外自动受守护。给了分支参数就用参数；不给就读随仓库提交的 .githooks/branches
# （每行一个分支，主分支在第一行，# 开头的行与空行忽略）。闸门运行时只读 git 配置、不读这个文件：
# 工作区里的文件会被待合并的分支改掉，不能让它影响闸门判定。
# --branches-only：只写常驻守护分支配置、不装 hook，用于 hook 由 husky 等体系接管
# （配置文件里设了 core.hooksPath、在那套体系里调用 .githooks/hook.sh）的 clone。
# --pr-only：只装 hook，不读 .githooks/branches、不碰 revert-gate.branch，用于不要常驻守护分支的 clone
# （那里没有常驻守护分支，闸门靠各分支记的 PR 目标分支触发）；与 --branches-only 互斥，不接分支参数。
# pre-push 经共用的分派入口调用：hooks/pre-push 是分派入口，闸门入口装在 hooks/pre-push.d/revert-gate，
# 别的闸门（如团队角色闸门）的入口与它并列；reference-transaction 只有本闸门用，直接装。
# 每个 clone 执行一次，可重复执行；所有 worktree 共用公共 hooks 目录。
set -eu

{{include: githooks-dispatcher}}

hooks_too=1
branches_too=1
while :; do
  case "${1:-}" in
    --branches-only) hooks_too=0 ;;
    --pr-only) branches_too=0 ;;
    *) break ;;
  esac
  shift
done
[ "${hooks_too}${branches_too}" != 00 ] || {
  echo "--branches-only 与 --pr-only 互斥，只能给一个，什么都没装。" >&2
  exit 1
}
[ "${branches_too}" = 1 ] || [ $# -eq 0 ] || {
  echo "--pr-only 不写常驻守护分支，不接分支参数（给了：$*），什么都没装。" >&2
  exit 1
}

root=$(git rev-parse --show-toplevel)
hooks="$(git rev-parse --git-common-dir)/hooks"
list="${root}/.githooks/branches"

# 只认配置文件里（含 include 进来的）的 core.hooksPath。-c（经 GIT_CONFIG_PARAMETERS 传下来）与 GIT_CONFIG_COUNT
# 给的是临时条目，只对那一棵进程树生效（如启动 agent 会话的上层工具注入、指向转调本 clone 原有 hook 的 dispatcher），
# 照它判会只写常驻守护分支、不装 hook，闸门静默不生效。
hookspath=$(env -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS git config core.hooksPath || true)
if [ "${hooks_too}" = 1 ] && [ -n "${hookspath}" ]; then
  echo "core.hooksPath 已设置为 ${hookspath}，公共 hooks 目录不会生效；请在那套 hook 体系里调用 sh .githooks/hook.sh <reference-transaction|pre-push> \"\$@\"。要写常驻守护分支的再执行 sh .githooks/install.sh --branches-only；不要常驻守护分支的不用再执行什么。" >&2
  exit 1
fi

if [ "${branches_too}" = 1 ]; then
  if [ $# -gt 0 ]; then
    from="参数"
  else
    [ -f "${list}" ] || {
      echo "没有 ${list}，什么都没装；用 sh .githooks/install.sh <主分支> 指定常驻守护分支，不要常驻守护分支的用 sh .githooks/install.sh --pr-only。" >&2
      exit 1
    }
    branches=$(sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' -e '/^#/d' -e '/^$/d' "${list}")
    [ -n "${branches}" ] || {
      echo "${list} 里没有分支，什么都没装。" >&2
      exit 1
    }
    set -f
    # shellcheck disable=SC2086 # 分支名不含空白，按行拆开即可
    set -- ${branches}
    set +f
    from="${list} "
  fi

  # 新 clone 里除默认分支外通常只有远端跟踪分支，只要求本地或某个远端有这个分支，用来挡住拼错的名字。
  for branch in "$@"; do
    git rev-parse --verify -q "refs/heads/${branch}" >/dev/null ||
      [ -n "$(git for-each-ref --count=1 "refs/remotes/*/${branch}")" ] || {
      echo "${from}里的分支 ${branch} 在本地和远端都找不到，什么都没装。" >&2
      exit 1
    }
  done
fi

if [ "${hooks_too}" = 1 ]; then
  # 先查完再写：中途退出会留下装了一半的 hook 和没写的常驻守护分支。
  target="${hooks}/reference-transaction"
  if [ -e "${target}" ] && ! grep -q '^# revert-gate hook entry' "${target}"; then
    echo "${target} 已存在且不是闸门入口，什么都没装；请在其中调用 sh .githooks/hook.sh reference-transaction \"\$@\"。" >&2
    exit 1
  fi
  if dispatch_conflict "${hooks}" pre-push; then
    echo "${hooks}/pre-push 已存在且不是闸门入口，什么都没装；请在其中调用 sh .githooks/hook.sh pre-push \"\$@\"。" >&2
    exit 1
  fi

  mkdir -p "${hooks}"
  cp "${root}/.githooks/hook.sh" "${target}"
  chmod +x "${target}"
  dispatch_install "${hooks}" pre-push revert-gate "${root}/.githooks/hook.sh"
fi

if [ "${branches_too}" = 0 ]; then
  # --pr-only 不碰 revert-gate.branch：本 clone 可能已经写过它。
  echo "回退闸门已启用（只装 hook，没写常驻守护分支，原有的也不动）。"
  echo "推送记了目标分支的分支时按内容检查；闸门脚本取自目标分支上已提交的那份（本地没有该分支就取它的远端跟踪分支，都没有就不检查）。"
  # 刚复制进工作树、还没提交时闸门取不到脚本、静默放行，所以实查一次 HEAD。
  git cat-file -e "HEAD:.githooks/revert-gate.py" 2>/dev/null ||
    echo "注意：当前分支上还没有 .githooks/revert-gate.py，提交并合进目标分支之后闸门才开始检查。" >&2
  exit 0
fi

git config --unset-all revert-gate.branch || true
for branch in "$@"; do
  git config --add revert-gate.branch "${branch}"
done

if [ "${hooks_too}" = 1 ]; then
  echo "回退闸门已启用。常驻守护：$*；各 worktree 分支记录的目标分支另外受守护，记了 PR 目标分支的分支推送时按内容检查。"
else
  echo "已写入常驻守护分支：$*（未装 hook，由现有 hook 体系调用 .githooks/hook.sh）。"
fi
# 手动预检（revert-gate.py check）只从第一个常驻守护分支的本地分支读脚本，新 clone 里它可能只在远端。
first=$1
for branch in "$@"; do
  if ! git rev-parse --verify -q "refs/heads/${branch}" >/dev/null; then
    [ "${branch}" != "${first}" ] ||
      echo "注意：本 clone 没有本地分支 ${branch}，手动预检要从它读脚本；先 git branch ${branch} <远端>/${branch} 建本地分支。" >&2
    continue
  fi
  git cat-file -e "refs/heads/${branch}:.githooks/revert-gate.py" 2>/dev/null ||
    echo "注意：${branch} 上还没有 .githooks/revert-gate.py，提交进去之后闸门才开始检查。" >&2
done
