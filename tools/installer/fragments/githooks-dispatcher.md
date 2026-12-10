<!--
pre-push 的共用分派入口：hooks 目录里一个 hook 只能放一个文件，几个闸门都要用 pre-push 时，
hook 文件本身是分派入口，各闸门的入口放进同名的 <hook 名>.d/ 目录，由它依次调用。
给闸门的每 clone 安装脚本用（tools/installer/templates/ 下的模板源文件 include）：bjj-setup-git:revert-gate 的 install.sh
与 bjj-setup-agent:team-roles 的 team-roles-install.sh 各 include 一次。两个 plugin 不共享文件，靠同一片段保证装出的分派入口一致。
是一段 POSIX sh，定义 dispatch_conflict 与 dispatch_install 两个函数；不得含 {{变量}}。
-->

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
