#!/bin/sh
# 在当前 clone 里启用团队角色闸门：sh .githooks/team-roles-install.sh
# 不改 core.hooksPath，只往公共 hooks 目录写：hooks/pre-commit、hooks/commit-msg 与 hooks/pre-push 是共用的分派入口，闸门入口装成
# hooks/<hook 名>.d/team-roles，与别的闸门（如回退闸门）的入口并列。hooks 目录不存在时创建。
# 装不上（core.hooksPath 交给了别的 hook 体系、hook 已被别的东西占用）时只提示、退出码仍是 0，
# 可以接进依赖安装的 prepare 之类的钩子而不让安装失败；没有 git、不在 git 仓库里（如 Docker 构建）时静默退出。
# 每个 clone 执行一次，可重复执行；所有 worktree 共用公共 hooks 目录。
set -u

{{include: githooks-dispatcher}}

command -v git >/dev/null 2>&1 || exit 0
root=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0
common=$(git rev-parse --git-common-dir) && common=$(cd "${common}" && pwd -P) || exit 0
hooks="${common}/hooks"

# 只认配置文件里（含 include 进来的）的 core.hooksPath：-c（GIT_CONFIG_PARAMETERS）与 GIT_CONFIG_COUNT 给的是
# 只对那一棵进程树生效的临时条目（如启动 agent 会话的上层工具注入的），照它判会让闸门静默缺席。
hookspath=$(env -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS git config core.hooksPath || true)
if [ -n "${hookspath}" ]; then
  echo "注意：core.hooksPath 已设置为 ${hookspath}，公共 hooks 目录不会生效，未安装团队角色闸门；请在那套 hook 体系的 pre-commit 里调用 sh .githooks/team-roles-hook.sh pre-commit，commit-msg 里调用 sh .githooks/team-roles-hook.sh commit-msg \"\$1\"，pre-push 里调用 sh .githooks/team-roles-hook.sh pre-push \"\$@\"（原样转发 stdin）。" >&2
  exit 0
fi
# 三个 hook 各自装：一个被占用不影响别的，推送前那道是兜底，优先保证它。
installed=
for hook in pre-push commit-msg pre-commit; do
  case ${hook} in
    pre-push) call="sh .githooks/team-roles-hook.sh pre-push \"\$@\"（原样转发 stdin）" ;;
    pre-commit) call="sh .githooks/team-roles-hook.sh pre-commit" ;;
    *) call="sh .githooks/team-roles-hook.sh commit-msg \"\$1\"" ;;
  esac
  if dispatch_conflict "${hooks}" "${hook}"; then
    echo "注意：${hooks}/${hook} 已存在且不是闸门的分派入口，未覆盖，团队角色闸门的 ${hook} 一道没装上；请在其中调用 ${call}。" >&2
  elif dispatch_install "${hooks}" "${hook}" team-roles "${root}/.githooks/team-roles-hook.sh"; then
    installed="${installed} ${hook}"
  else
    echo "注意：无法写入 ${hooks}/${hook}，团队角色闸门的 ${hook} 一道没装上。" >&2
  fi
done
[ -n "${installed}" ] || exit 0
echo "团队角色闸门已启用（${installed# }）：提交时给新写的行补上提交者的出处代号并检查，推送前检查本次推送新增的提交对受管文档的改动。"
command -v python3 >/dev/null 2>&1 ||
  echo "注意：PATH 里找不到 python3，提交时不补代号、不检查，推送时闸门会拦下；装好 python3 后再推送。" >&2
