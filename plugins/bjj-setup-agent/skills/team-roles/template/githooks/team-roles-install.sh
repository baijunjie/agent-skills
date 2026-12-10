#!/bin/sh
# 在当前 clone 里启用团队角色闸门：sh .githooks/team-roles-install.sh
# 不改 core.hooksPath，只往公共 hooks 目录写：hooks/pre-commit、hooks/commit-msg 与 hooks/pre-push 是共用的分派入口，闸门入口装成
# hooks/<hook 名>.d/team-roles，与别的闸门（如回退闸门）的入口并列。hooks 目录不存在时创建。
# 装不上（core.hooksPath 交给了别的 hook 体系、hook 已被别的东西占用）时只提示、退出码仍是 0，
# 可以接进依赖安装的 prepare 之类的钩子而不让安装失败；没有 git、不在 git 仓库里（如 Docker 构建）时静默退出。
# 每个 clone 执行一次，可重复执行；所有 worktree 共用公共 hooks 目录。
set -u

# —— 共用的 githooks 分派入口（各闸门安装脚本里这一段相同）——
# hooks 目录里的 <hook 名> 是分派入口，依次调用 <hook 名>.d/ 下的各闸门入口。
# dispatch_conflict <hooks 目录> <hook 名>：该 hook 已被别的东西占用（不是分派入口、也不是回退闸门直接装的入口）时返回 0。
dispatch_conflict() {
  [ -e "$1/$2" ] || return 1
  ! grep -q -e '^# githooks dispatcher entry' -e '^# revert-gate hook entry' "$1/$2"
}
# dispatch_install <hooks 目录> <hook 名> <入口名> <入口脚本>：把 hook 写成分派入口，入口脚本复制成 <hook 名>.d/<入口名>。
# hook 原来是回退闸门直接装的入口时，先把它挪进 <hook 名>.d/revert-gate，不丢掉它。任一步失败返回非零。
dispatch_install() {
  _hook="$1/$2"
  mkdir -p "${_hook}.d" || return 1
  if [ -f "${_hook}" ] && grep -q '^# revert-gate hook entry' "${_hook}"; then
    cp "${_hook}" "${_hook}.d/revert-gate" || return 1
  fi
  cp "$4" "${_hook}.d/$3" || return 1
  cat >"${_hook}" <<'EOF_DISPATCH'
#!/bin/sh
# githooks dispatcher entry —— 这一行是分派入口的识别标志，改动时保留。
# 依次调用同目录下 <hook 名>.d/ 里的各闸门入口（按文件名顺序），以 `sh <入口> <hook 名> <参数>...` 调用、
# stdin 原样转给每一个；任一个非零退出就拒绝。由各闸门的安装脚本写出，内容相同，谁后装谁覆盖。
input=$(cat)
status=0
for entry in "$0.d"/*; do
  [ -f "${entry}" ] || continue
  if [ -n "${input}" ]; then
    printf '%s\n' "${input}" | sh "${entry}" "${0##*/}" "$@" || status=1
  else
    sh "${entry}" "${0##*/}" "$@" </dev/null || status=1
  fi
done
exit "${status}"
EOF_DISPATCH
  [ $? -eq 0 ] || return 1
  chmod +x "${_hook}"
}
# —— 共用的 githooks 分派入口到此为止 ——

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
