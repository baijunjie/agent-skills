#!/usr/bin/env bash
# 闸门的变异测试：把每处关键判据逐个改坏，确认指定的用例会 FAIL——回退闸门对 gate 套件（teeth_*），
# 团队角色闸门对 roles 套件（teeth_roles_*）。
#   bash tools/tests/mutation/run.sh [-v] [<用例名>...]
# 不认 GATE_TEMPLATE_DIR / ROLES_TEMPLATE_DIR：锚点钉死在仓库这份闸门的字面文本上，指向别处会逐条报「出现 0 次」。
#
# 它回答的是 gate 套件回答不了的问题：那些用例到底压没压在这段逻辑上。
# 判据改坏了而 gate 全绿，说明这段逻辑没有用例钉住——复核时靠人逐个试出来过两次，这里把它变成回归。
# 每条变异声明「替换哪段原文、期望哪些 gate 用例 FAIL」；原文不是恰好出现一次就报错，
# 免得闸门改写之后变异悄悄落空、这个套件变成永远全绿的摆设。
#
# 命名：teeth_<被改坏的判据>。新增或修改闸门判据时在这里补一条，见 tools/tests/README.md。

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)/lib/common.sh"

GATE_SRC=$REPO_ROOT/plugins/bjj-setup-git/skills/revert-gate/template/githooks
GATE_SRC=$(cd "$GATE_SRC" && pwd -P)
[ -f "$GATE_SRC/revert-gate.py" ] || die "找不到闸门脚本：$GATE_SRC"
GATE_RUN=$REPO_ROOT/tools/tests/gate/run.sh
[ -f "$GATE_RUN" ] || die "找不到 gate 套件：$GATE_RUN"
ROLES_SRC=$REPO_ROOT/plugins/bjj-setup-agent/skills/team-roles/template
ROLES_SRC=$(cd "$ROLES_SRC" && pwd -P)
[ -f "$ROLES_SRC/githooks/team-roles-gate.py" ] || die "找不到团队角色闸门：$ROLES_SRC"
ROLES_RUN=$REPO_ROOT/tools/tests/roles/run.sh
[ -f "$ROLES_RUN" ] || die "找不到 roles 套件：$ROLES_RUN"

SNAP_BEFORE=$(repo_snapshot)
make_tmp

# 按字节替换，原文出现次数不是 1 就报错。
cat >"$T/bin/mut" <<'EOF'
#!/usr/bin/env python3
import sys
from pathlib import Path

path, old, new = sys.argv[1:4]
p = Path(path)
s = p.read_bytes().decode("utf-8")
n = s.count(old)
if n != 1:
    sys.exit(f"mut: {path} 里「{old[:60]}」出现 {n} 次，期望 1 次")
p.write_bytes(s.replace(old, new).encode("utf-8"))
EOF
chmod +x "$T/bin/mut"

# 复制一份闸门到本用例目录，返回路径。
copy_gate() {
  local m=$CASE_DIR/githooks
  mkdir -p "$m"
  cp -p "$GATE_SRC/"* "$m/"
  echo "$m"
}

run_gate() { # run_gate <闸门目录> <gate 用例>...
  local dir=$1
  shift
  # 内层退回串行：外层已经在并行跑 teeth，再乘一层并发只会互相挤。
  try env GATE_TEMPLATE_DIR="$dir" TEST_JOBS=1 bash "$GATE_RUN" "$@"
}

# 期望 FAIL 的用例之外，每条变异还要跑一条期望 PASS 的对照：闸门被改成跑不起来时，
# 点名的 block_* 也会 FAIL，报错字串与「这段逻辑没人钉住」一模一样。
# 对照必须是条 block_*——闸门死了它会跟着 FAIL，假冒当场露馅；用 allow_* 做对照假冒不出来。
# 默认这条走的是内容判据的主路径，下面的变异都不碰它；碰它的变异要自己换一条对照。
CONTROL_CASE=block_update_ref_published

expect_cases_fail() { # expect_cases_fail <期望 FAIL 的用例>... -- <期望 PASS 的对照>...
  local c pass=0
  expect_nonzero "改坏判据后 gate 应当有用例 FAIL"
  # 子层自己的安全兜底失败不能被当成「变异生效」：那是别的问题。
  expect_not_out "FAIL safety" "子层报了安全违规"
  expect_not_out "FAIL repo_untouched" "子层报真实仓库被改动"
  for c in "$@"; do
    if [ "$c" = -- ]; then
      pass=1
      continue
    fi
    if [ "$pass" = 1 ]; then
      case $OUT in
        *"PASS $c "*) ;;
        *) fail "对照用例 $c 没有 PASS：闸门多半是被改成跑不起来了，这条变异说明不了问题" ;;
      esac
    else
      case $OUT in
        *"FAIL $c:"*) ;;
        *) fail "改坏判据后 $c 仍然 PASS：这段逻辑没有用例钉住" ;;
      esac
    fi
  done
}

teeth() { # teeth <文件> <原文> <新文> -- <期望 FAIL 的 gate 用例>... [-- <对照用例>]
  local file=$1 old=$2 new=$3 dir control=$CONTROL_CASE expected=()
  shift 3
  [ "${1:-}" = -- ] || fail "teeth 的用例名前要有 --"
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    expected+=("$1")
    shift
  done
  [ ${#expected[@]} -gt 0 ] || fail "teeth 必须点名期望 FAIL 的 gate 用例，否则等于跑全套、什么都没钉住"
  [ "${1:-}" != -- ] || control=$2
  for c in "${expected[@]}" "$control"; do
    case " ${BASELINE_CASES[*]} " in
      *" $c "*) ;;
      *) fail "$c 不在 BASELINE_CASES 里：点名的用例要同时登记进去，否则没人验证它本来是绿的" ;;
    esac
  done
  dir=$(copy_gate)
  "$T/bin/mut" "$dir/$file" "$old" "$new"
  run_gate "$dir" "${expected[@]}" "$control"
  expect_cases_fail "${expected[@]}" -- "$control"
}

# ---------------------------------------------------------------------------

# 下面各条 teeth 点名到的全部 gate 用例（含对照）。teeth 会核对点名的用例都在这里，
# baseline_unmutated 用未改坏的副本把它们整批跑一遍——没验证过「本来是绿的」的用例，
# 将来因为别的原因变红时，对应的 teeth 会变成永远空转的 PASS。
BASELINE_CASES=(
  block_update_ref_published
  block_wrong_squash
  block_commit_min_lines_batch
  allow_commit_min_lines_below
  allow_commit_partial_restore
  allow_trivial_lines_not_counted
  block_prepush_pr_revert
  allow_push_after_new_worktree
  allow_rename_fresh_file
  allow_delete_postfork_file_reverts_trailer
  allow_reverts_trailer
  allow_git_revert
  allow_upstream_manual_revert_recover
  edge_prepush_pr_not_rebased
  edge_detach_branch_f_allowed
  block_merge_target_behind_remote
  block_prepush_target_behind_remote
  block_prepush_pr_append_only_squash
  block_prepush_pr_delete_fresh_file
  block_prepush_pr_rename_prefork_rewritten
  block_prepush_pr_beyond_window
  block_prepush_pr_push_head
  block_prepush_pr_renamed_dest
  block_prepush_pr_remote_only_target
  block_prepush_revert_commit
  block_force_push_rewrite
  block_force_push_remote_ahead
  block_s7_reset_checked_out_main
  block_reset_unpushed_only_on_main
  block_align_beyond_window
  block_commit_on_main_revert
  block_prepush_pr_fixed_script_wins
  allow_pr_prepare_on_target
  edge_hook_script_error_allows
  edge_prepush_pr_no_remote_target
  edge_prepush_pr_parent_without_remote
  check_pr_head_arg
  check_usage_nonzero
  check_behind
  check_pr_not_rebased
  install_pr_only_keeps_branches
  install_pr_only_rejects_args
  install_existing_prepush_atomic
  install_from_branches_file
  install_typo_branch
  install_from_subdir
  install_injected_hookspath
)

register baseline_unmutated
case_baseline_unmutated() {
  # 没改坏时这些用例必须全绿：否则下面每条变异的 FAIL 都说明不了问题。
  local dir
  dir=$(copy_gate)
  run_gate "$dir" "${BASELINE_CASES[@]}"
  expect_rc 0 "未改坏的副本"
}

register teeth_bases_skip_self
case_teeth_bases_skip_self() {
  teeth revert-gate.py '    bases = [b for b in bases if b != new]
' '' -- allow_push_after_new_worktree
}

register teeth_bases_on_tips
case_teeth_bases_on_tips() {
  teeth revert-gate.py '[old, *forks, *(f"{sha}^" for sha in published)],
                                               bases=forks)' \
    '[old, *forks, *(f"{sha}^" for sha in published)])' -- block_merge_target_behind_remote
}

register teeth_bases_on_prepush
case_teeth_bases_on_prepush() {
  teeth revert-gate.py 'ok = check_move(branch, remote, local, "pre-push",
                        forks=recorded_forks(b for b in branches_at(local) if b != branch)) and ok' \
    'ok = check_move(branch, remote, local, "pre-push") and ok' -- block_prepush_target_behind_remote
}

register teeth_bases_on_check_pr
case_teeth_bases_on_check_pr() {
  teeth revert-gate.py 'return 0 if check_pr(argv[3], argv[2], tip, new, "check-pr",
                                 bases=recorded_forks({argv[3], *branches_at(new)})) else 1' \
    'return 0 if check_pr(argv[3], argv[2], tip, new, "check-pr") else 1' -- check_pr_head_arg
}

register teeth_usage_nonzero
case_teeth_usage_nonzero() {
  # 用法分支返回 0 会让升级期的旧脚本、拼错的子命令被读成「预检通过」
  teeth revert-gate.py '(无参数)'"'"'}", file=sys.stderr)
    return 2' '(无参数)'"'"'}", file=sys.stderr)
    return 0' -- check_usage_nonzero
}

register teeth_structural_suspects
case_teeth_structural_suspects() {
  teeth revert-gate.py '    suspects = [p for p in touched if p not in authored]' \
    '    suspects = []' -- block_prepush_pr_append_only_squash block_prepush_pr_delete_fresh_file
}

register teeth_authored_finds_renames
case_teeth_authored_finds_renames() {
  teeth revert-gate.py 'git("diff-tree", "-r", "--find-renames", "--name-only", "-z", base, new,' \
    'git("diff-tree", "-r", "--no-renames", "--name-only", "-z", base, new,' \
    -- block_prepush_pr_rename_prefork_rewritten
}

register teeth_rename_sources_exempt
case_teeth_rename_sources_exempt() {
  teeth revert-gate.py '    renamed = rename_sources(old, new)' '    renamed = set()' \
    -- allow_rename_fresh_file
}

register teeth_structural_reverts_trailer
case_teeth_structural_reverts_trailer() {
  teeth revert-gate.py '        sha, _, subject = out.partition(" ")
        if any(sha.startswith(a) for a in allowed):
            continue' \
    '        sha, _, subject = out.partition(" ")' -- allow_delete_postfork_file_reverts_trailer
}

register teeth_fork_point_window
case_teeth_fork_point_window() {
  teeth revert-gate.py 'f"branch.{name}.forkPoint"' 'f"branch.{name}.noSuchKey"' \
    -- block_prepush_pr_beyond_window
}

register teeth_not_rebased_skipped
case_teeth_not_rebased_skipped() {
  teeth revert-gate.py '    if not is_ancestor(tip, new):' '    if False:' \
    -- edge_prepush_pr_not_rebased
}

register teeth_hook_remote_ref_match
case_teeth_hook_remote_ref_match() {
  teeth hook.sh '      *"${nl}refs/heads/${branch} "*|*" refs/heads/${branch} "*) pr="${pr} ${name}" ;;' \
    '      *"${nl}refs/heads/${branch} "*) pr="${pr} ${name}" ;;' -- block_prepush_pr_push_head
}

register teeth_reverts_trailer_main
case_teeth_reverts_trailer_main() {
  # 主路径的 Reverts: / git revert 放行阀（结构判据里那处另有 teeth_structural_reverts_trailer）
  teeth revert-gate.py '    allowed = overridden(old, new)' '    allowed = []' \
    -- allow_reverts_trailer allow_git_revert allow_delete_postfork_file_reverts_trailer
}

register teeth_non_fast_forward
case_teeth_non_fast_forward() {
  # 对照换成走内容判据的那条：默认的 block_update_ref_published 靠的就是这条非快进判据，会跟着被打掉。
  teeth revert-gate.py '    if not is_ancestor(old, new):' '    if False:' \
    -- block_force_push_rewrite -- block_commit_on_main_revert
}

register teeth_remote_ahead
case_teeth_remote_ahead() {
  teeth revert-gate.py '        if not has_commit(remote):' '        if False:' \
    -- block_force_push_remote_ahead
}

register teeth_both_checks_on_prepush
case_teeth_both_checks_on_prepush() {
  # 受守护那套与 PR 那套必须都跑，不是二选一
  teeth revert-gate.py '        if branch not in guarded or is_null(remote):' \
    '        if True or branch not in guarded or is_null(remote):' \
    -- block_prepush_revert_commit block_prepush_target_behind_remote
}

register teeth_busy_branches_exception
case_teeth_busy_branches_exception() {
  teeth revert-gate.py '    if unpushed and local and branch not in busy_branches():' \
    '    if unpushed and local:' -- block_s7_reset_checked_out_main
}

register teeth_align_needs_no_stranded
case_teeth_align_needs_no_stranded() {
  # 与远端跟踪分支对齐只在「不丢下未推送提交」时才直接放行
  teeth revert-gate.py '    if local and not stranded and new in remote_tips(branch):' \
    '    if local and new in remote_tips(branch):' -- block_reset_unpushed_only_on_main
}

register teeth_tips_below
case_teeth_tips_below() {
  # 对齐远程时改以远端尖端为参照：去掉它，正常的恢复流程会被误拦
  teeth revert-gate.py '        tips = tips_below(branch, old, new)' '        tips = []' \
    -- allow_upstream_manual_revert_recover
}

register teeth_upstream_ok
case_teeth_upstream_ok() {
  teeth revert-gate.py '            if not upstream_ok(argv[2]):
                return 1' '            if False:
                return 1' -- check_behind
}

register teeth_prepush_source_branch
case_teeth_prepush_source_branch() {
  teeth revert-gate.py '        source = parts[0][len("refs/heads/"):] if parts[0].startswith("refs/heads/") else branch' \
    '        source = branch' -- block_prepush_pr_renamed_dest
}

register teeth_hook_script_remote_fallback
case_teeth_hook_script_remote_fallback() {
  teeth hook.sh '  for ref in "refs/heads/${name}" "refs/remotes/${remote}/${name}" "refs/remotes/origin/${name}"; do' \
    '  for ref in "refs/heads/${name}"; do' -- block_prepush_pr_remote_only_target
}

register teeth_install_atomic
case_teeth_install_atomic() {
  # 已有别人的 pre-push 时整体不装：去掉这项检查，reference-transaction 装上了、原 pre-push 也被分派入口覆盖
  teeth install.sh '  if dispatch_conflict "${hooks}" pre-push; then' \
    '  if false; then' -- install_existing_prepush_atomic
}

register teeth_install_flags_exclusive
case_teeth_install_flags_exclusive() {
  teeth install.sh '[ "${hooks_too}${branches_too}" != 00 ] || {' '[ 1 = 1 ] || {' \
    -- install_pr_only_rejects_args
}

register teeth_min_lines
case_teeth_min_lines() {
  # 门槛调高 = 局部撤销那一支整个失效
  teeth revert-gate.py 'MIN_LINES = 3' 'MIN_LINES = 9999' -- block_commit_min_lines_batch
}

register teeth_min_lines_loose
case_teeth_min_lines_loose() {
  # 门槛调到 1 = 零星几行撞上也报，正常改动被误拦
  teeth revert-gate.py 'MIN_LINES = 3' 'MIN_LINES = 1' -- allow_commit_min_lines_below
}

register teeth_ratio_loose
case_teeth_ratio_loose() {
  teeth revert-gate.py 'RATIO = 0.5' 'RATIO = 0.0' -- allow_commit_partial_restore
}

register teeth_ratio_tight
case_teeth_ratio_tight() {
  teeth revert-gate.py 'RATIO = 0.5' 'RATIO = 0.99' -- block_prepush_pr_revert
}

register teeth_trivial_line
case_teeth_trivial_line() {
  teeth revert-gate.py 'TRIVIAL_LINE = re.compile(r"^[\s{}()\[\];,.:<>/*#-]*$")' \
    'TRIVIAL_LINE = re.compile(r"^$")' -- allow_trivial_lines_not_counted
}

register teeth_window
case_teeth_window() {
  teeth revert-gate.py 'WINDOW = 50' 'WINDOW = 1' -- block_align_beyond_window
}

register teeth_install_pr_only_keeps_branches
case_teeth_install_pr_only_keeps_branches() {
  teeth install.sh 'if [ "${branches_too}" = 0 ]; then' 'if false; then' \
    -- install_pr_only_keeps_branches
}

register teeth_align_tip_shortcut
case_teeth_align_tip_shortcut() {
  # 「对齐远端跟踪分支、又不丢下本地未推送提交就直接放行」这条早退本身：
  # 去掉它，git-pr 第 1 步的 `switch -c` + `branch -f` 退回远端会被内容判据误拦。
  teeth revert-gate.py '    if local and not stranded and new in remote_tips(branch):' \
    '    if False:' -- allow_pr_prepare_on_target edge_detach_branch_f_allowed
}

register teeth_hook_script_fixed_first
case_teeth_hook_script_fixed_first() {
  # 取闸门脚本的候选顺序：常驻守护分支优先，否则哪个旧分支上的旧脚本就成了所有分支的规则
  teeth hook.sh 'for name in ${fixed} ${hit} ${pr}; do' 'for name in ${pr} ${hit} ${fixed}; do' \
    -- block_prepush_pr_fixed_script_wins
}

register teeth_hook_hit_ref_space
case_teeth_hook_hit_ref_space() {
  # 受守护分支的两种匹配形态之一：pre-push 的每行里 ref 后面跟着空格
  teeth hook.sh '    *" refs/heads/${name}${nl}"*|*" refs/heads/${name} "*) hit="${hit} ${name}" ;;' \
    '    *" refs/heads/${name}${nl}"*) hit="${hit} ${name}" ;;' \
    -- block_prepush_revert_commit block_force_push_rewrite
}

register teeth_hook_hit_ref_eol
case_teeth_hook_hit_ref_eol() {
  # 另一种形态：reference-transaction 的每行以 ref 结尾。对照换成走 pre-push 的那条——
  # 默认的 block_wrong_squash 正是这条变异要打掉的。
  teeth hook.sh '    *" refs/heads/${name}${nl}"*|*" refs/heads/${name} "*) hit="${hit} ${name}" ;;' \
    '    *" refs/heads/${name} "*) hit="${hit} ${name}" ;;' \
    -- block_wrong_squash block_commit_on_main_revert -- block_prepush_revert_commit
}

register teeth_hook_prepared_stage
case_teeth_hook_prepared_stage() {
  # reference-transaction 只在 prepared 阶段查：认错阶段名，本地那一层就整个失效。
  # 对照同样换成 pre-push 那条（这条变异只打掉 reference-transaction 一层）。
  teeth hook.sh '[ "$1" != prepared ]' '[ "$1" != committed ]' \
    -- block_wrong_squash block_commit_on_main_revert -- block_prepush_revert_commit
}

register teeth_hook_exit_code_contract
case_teeth_hook_exit_code_contract() {
  # 入口只把退出码 3 当作拒绝，别的非零（脚本跑不起来、与本机 Python 不兼容）一律放行。
  teeth hook.sh '[ $? -ne 3 ] || exit 1' '[ $? -eq 0 ] || exit 1' \
    -- edge_hook_script_error_allows
}

register teeth_prepush_pr_no_target
case_teeth_prepush_pr_no_target() {
  # PR 路径的第一条放行支路：被推的分支没记 targetBranch 就不走这套检查。
  # 对照换成 block_prepush_pr_revert——默认那条中途要成功推一次 main，会被这条变异打掉。
  teeth revert-gate.py '    if not target:
        return True' '    if not target:
        return False' -- allow_push_after_new_worktree -- block_prepush_pr_revert
}

register teeth_prepush_pr_unresolved_notice
case_teeth_prepush_pr_unresolved_notice() {
  # 第二条支路：目标分支的远端状态定不下时放行，但必须打一行「没查」，退出码 0 不能让人以为查过了。
  teeth revert-gate.py '        print(f"\n[revert-gate] 没查 {branch}：定不下 {target} 的远端状态——它有多个同名远端跟踪分支、"
              f"却没设上游，或上游不是远端分支。`git branch -u <远端>/{target} {target}` 设好上游后再推。\n",
              file=sys.stderr)
' '' -- edge_prepush_pr_no_remote_target
}

register teeth_prepush_pr_target_without_remote
case_teeth_prepush_pr_target_without_remote() {
  # 第三条支路：目标分支一个远端跟踪分支都没有（只在本地的目标分支）是「不查」而不是「查不了」，
  # 不打提示——每次推送都刷一行只会让人把它当噪声。
  teeth revert-gate.py '        if not remote_refs(target):' '        if False:' \
    -- edge_prepush_pr_parent_without_remote
}

register teeth_check_pr_not_rebased_notice
case_teeth_check_pr_not_rebased_notice() {
  # check-pr 预检遇上「还没 rebase 到最新目标分支」要提示并退出码 1，而不是像 pre-push 那样静默放行
  teeth revert-gate.py '        if mode == "check-pr":' '        if False:' \
    -- check_pr_not_rebased
}

register teeth_install_branches_trim_tail
case_teeth_install_branches_trim_tail() {
  # branches 的行尾空白要去掉，否则 CRLF 的文件里每个分支名都带着 \r
  teeth install.sh $'-e \'s/[[:space:]]*$//\' ' '' -- install_from_branches_file
}

register teeth_install_branches_trim_head
case_teeth_install_branches_trim_head() {
  # 行首空白要去掉，否则缩进过的注释行躲过 /^#/d，被当成分支名
  teeth install.sh $'-e \'s/^[[:space:]]*//\' ' '' -- install_from_branches_file
}

register teeth_install_branch_exists
case_teeth_install_branch_exists() {
  # 拼错的分支名要挡住：本地或某个远端得有这个分支
  teeth install.sh '    git rev-parse --verify -q "refs/heads/${branch}" >/dev/null ||' '    true ||' \
    -- install_typo_branch
}

register teeth_install_hookspath_scope
case_teeth_install_hookspath_scope() {
  # 判「hook 由别的体系接管」只认配置文件：GIT_CONFIG_COUNT 注入的也算进去，注入了 core.hooksPath 的会话里就装不上 hook
  teeth install.sh 'env -u GIT_CONFIG_COUNT ' 'env ' -- install_injected_hookspath
}

register teeth_install_hookspath_cli
case_teeth_install_hookspath_cli() {
  # -c 经 GIT_CONFIG_PARAMETERS 传给 install.sh，同样不算
  teeth install.sh ' -u GIT_CONFIG_PARAMETERS git config' ' git config' -- install_injected_hookspath
}

register teeth_install_repo_root
case_teeth_install_repo_root() {
  # 仓库根要用 --show-toplevel 取，不能当成当前目录：从子目录执行照样要装得上
  teeth install.sh 'root=$(git rev-parse --show-toplevel)' 'root=$(pwd)' -- install_from_subdir
}

# ---------------------------------------------------------------------------
# 团队角色闸门（plugins/bjj-setup-agent/skills/team-roles/template/）：同样逐处改坏，确认指定的 roles 用例会 FAIL。
# 文件路径相对 template 目录（githooks/team-roles-gate.py 等）；roles 套件经 ROLES_TEMPLATE_DIR 测改坏的副本。

copy_roles() {
  local m=$CASE_DIR/roles-template
  mkdir -p "$m"
  cp -pR "$ROLES_SRC/." "$m/"
  echo "$m"
}

run_roles() { # run_roles <template 目录> <roles 用例>...
  local dir=$1
  shift
  try env ROLES_TEMPLATE_DIR="$dir" TEST_JOBS=1 bash "$ROLES_RUN" "$@"
}

# 默认对照：改产品经理的行那条主路径，下面多数变异不碰它；碰它的自己换一条。
ROLES_CONTROL_CASE=block_edit_pm_line

# 下面各条 teeth_roles_* 点名到的全部 roles 用例（含对照），作用同 BASELINE_CASES。
BASELINE_ROLES_CASES=(
  block_edit_pm_line
  allow_edit_lower_or_unmarked
  block_code_last_wins
  block_pure_delete_trailer
  allow_trailer_covers_commit
  block_code_same_hunk_other_line
  block_new_line_unmarked
  allow_exempt_lines
  allow_kept_lines
  block_move_to_other_doc
  block_standards_weights
  allow_unmanaged_files
  block_delete_whole_file
  block_rename_cross_group
  block_special_filenames
  block_quoted_path
  block_diff_prefix_configs
  block_dash_dash_content
  block_gitattributes_binary
  block_merge_resolution
  allow_merge_keep_both_sides
  allow_merge_clean
  block_merge_handmade
  block_config_deleted_in_range
  config_from_parent_version
  config_group_order_independent
  config_parent_missing_skip
  config_parent_invalid_warns
  config_custom
  msg_header_and_hints
  select_default_unpushed
  select_prepush_new_branch
  select_prepush_merged_published
  select_prepush_delete_and_empty
  select_prepush_unknown_remote_sha
  select_prepush_remote_sha
  block_prepush_base_remote_tip
  allow_show_signature_config
  check_config_lists_roles
  check_config_missing_path_warns
  check_config_errors
  mark_existing_by_blame
  precommit_marks_author_code
  precommit_kept_lines_untouched
  precommit_author_not_in_roster
  precommit_unstaged_changes
  precommit_skips_merge
  precommit_non_markdown_untouched
  precommit_crlf
  precommit_autocrlf
  hook_commit_only_paths
  hook_commit_marks_and_passes
  hook_commit_blocked
  hook_commit_author_option
  hook_commit_all_flag
  hook_commit_gate_changed_in_index
  hook_commit_merge_skipped
  hook_commit_message_encoding
  hook_no_python3_blocks
  hook_push_blocked
  hook_no_gate_script_allows
  hook_gate_removed_in_push_still_checks
  hook_multi_ref_old_gate
  hook_dispatch_calls_all
  hook_push_with_revert_gate
  install_direct
  install_foreign_prepush
  install_injected_hookspath
  install_hookspath_config
  install_not_a_repo
  install_linked_worktree
  install_creates_hooks_dir
  install_migrates_revert_entry
)

teeth_roles() { # teeth_roles <文件> <原文> <新文> -- <期望 FAIL 的 roles 用例>... [-- <对照用例>]
  local file=$1 old=$2 new=$3 dir control=$ROLES_CONTROL_CASE expected=()
  shift 3
  [ "${1:-}" = -- ] || fail "teeth_roles 的用例名前要有 --"
  shift
  while [ $# -gt 0 ] && [ "$1" != -- ]; do
    expected+=("$1")
    shift
  done
  [ ${#expected[@]} -gt 0 ] || fail "teeth_roles 必须点名期望 FAIL 的 roles 用例"
  [ "${1:-}" != -- ] || control=$2
  for c in "${expected[@]}" "$control"; do
    case " ${BASELINE_ROLES_CASES[*]} " in
      *" $c "*) ;;
      *) fail "$c 不在 BASELINE_ROLES_CASES 里：点名的用例要同时登记进去，否则没人验证它本来是绿的" ;;
    esac
  done
  dir=$(copy_roles)
  "$T/bin/mut" "$dir/$file" "$old" "$new"
  run_roles "$dir" "${expected[@]}" "$control"
  expect_cases_fail "${expected[@]}" -- "$control"
}

RG=githooks/team-roles-gate.py
RH=githooks/team-roles-hook.sh
RI=githooks/team-roles-install.sh

register baseline_roles_unmutated
case_baseline_roles_unmutated() {
  local dir
  dir=$(copy_roles)
  run_roles "$dir" "${BASELINE_ROLES_CASES[@]}"
  expect_rc 0 "未改坏的副本"
}

# 判定

register teeth_roles_removed_code
case_teeth_roles_removed_code() {
  teeth_roles $RG '            if given < required:' '            if False:' -- block_edit_pm_line -- allow_unmanaged_files
}

register teeth_roles_unmarked_check
case_teeth_roles_unmarked_check() {
  teeth_roles $RG 'for h, _, line in fresh if config.code_level(line, h["group"]) is None]' 'for h, _, line in fresh if False]' \
    -- block_new_line_unmarked -- allow_edit_lower_or_unmarked
}

register teeth_roles_code_last
case_teeth_roles_code_last() {
  teeth_roles $RG 'return self.level(self.role_of(found[-1]), group) if found else None' \
    'return self.level(self.role_of(found[0]), group) if found else None' -- block_code_last_wins
}

register teeth_roles_trailer_given
case_teeth_roles_trailer_given() {
  teeth_roles $RG 'given = max([config.trailer_level(message, g)] + ' 'given = max([1] + ' -- block_pure_delete_trailer allow_trailer_covers_commit
}

register teeth_roles_trailer_anchor
case_teeth_roles_trailer_anchor() {
  teeth_roles $RG 'r"^" + name_pattern(self.trailer)' 'name_pattern(self.trailer)' -- block_pure_delete_trailer
}

register teeth_roles_code_min
case_teeth_roles_code_min() {
  # 一处改动取新写的带代号行里最低的
  teeth_roles $RG '([min(levels)] if levels else [])' '([max(levels)] if levels else [])' -- block_code_same_hunk_other_line
}

register teeth_roles_kept
case_teeth_roles_kept() {
  teeth_roles $RG '    return removed & added' '    return set()' -- allow_kept_lines precommit_kept_lines_untouched
}

register teeth_roles_kept_ascii
case_teeth_roles_kept_ascii() {
  teeth_roles $RG 'SPACE = re.compile(r"[ \t\n\v\f\r]+")' 'SPACE = re.compile(r"\s+")' -- allow_kept_lines
}

register teeth_roles_kept_group
case_teeth_roles_kept_group() {
  # 只在同组里认作保留：移到别组按删除算
  teeth_roles $RG 'added.update((h["group"], normalized(line))' 'added.update((0, normalized(line))' -- block_move_to_other_doc
}

register teeth_roles_needs_code
case_teeth_roles_needs_code() {
  teeth_roles $RG 'result[number] = bool(has_content(line) and not HEADING.match(line) and not header and not setext)' \
    'result[number] = has_content(line)' -- allow_exempt_lines precommit_marks_author_code
}

register teeth_roles_fence
case_teeth_roles_fence() {
  teeth_roles $RG '                fence = None
            result[number] = False' '                pass
            result[number] = False' -- allow_exempt_lines
}

register teeth_roles_table_header
case_teeth_roles_table_header() {
  teeth_roles $RG 'header = "|" in line and' 'header = False and' -- allow_exempt_lines
}

register teeth_roles_new_line_number
case_teeth_roles_new_line_number() {
  teeth_roles $RG 'if flags[h["file"]].get(h["new_start"] + index, has_content(line)):' \
    'if flags[h["file"]].get(h["new_start"], has_content(line)):' -- allow_exempt_lines
}

register teeth_roles_group_level
case_teeth_roles_group_level() {
  # 组里没列出的角色按最低一级
  teeth_roles $RG 'return len(group_roles) - group_roles.index(role_index) if role_index in group_roles else 1' \
    'return len(self.roles) - role_index' -- block_standards_weights config_custom
}

register teeth_roles_delete_file
case_teeth_roles_delete_file() {
  teeth_roles $RG '            path = new_file or old_file' '            path = new_file' -- block_delete_whole_file
}

register teeth_roles_cross_group_rename
case_teeth_roles_cross_group_rename() {
  teeth_roles $RG 'if config.group_of(old) != config.group_of(new)' 'if False' -- block_rename_cross_group
}

register teeth_roles_unquote
case_teeth_roles_unquote() {
  teeth_roles $RG 'path = unquote(line[4:].rstrip("\t"))
            new_file' 'path = line[4:].rstrip("\t")
            new_file' -- block_quoted_path
}

register teeth_roles_path_tab
case_teeth_roles_path_tab() {
  teeth_roles $RG 'path = unquote(line[4:].rstrip("\t"))
            new_file' 'path = unquote(line[4:])
            new_file' -- block_special_filenames
}

register teeth_roles_diff_prefix
case_teeth_roles_diff_prefix() {
  teeth_roles $RG '"-U0",
        "--src-prefix=a/", "--dst-prefix=b/"]' '"-U0"]' -- block_diff_prefix_configs
}

register teeth_roles_dash_content
case_teeth_roles_dash_content() {
  teeth_roles $RG '        if removed_left > 0 and line.startswith("-"):' '        if removed_left > 0 and line.startswith("-") and not line.startswith("--- "):' \
    -- block_dash_dash_content
}

register teeth_roles_diff_text
case_teeth_roles_diff_text() {
  teeth_roles $RG '"--text", ' '' -- block_gitattributes_binary
}

register teeth_roles_no_merges
case_teeth_roles_no_merges() {
  teeth_roles $RG '*show, "--remerge-diff"]' '*show]' -- block_merge_resolution
}

register teeth_roles_merge_git_version
case_teeth_roles_merge_git_version() {
  teeth_roles $RG 'if merges and git_version() < (2, 36):' 'if merges and git_version() < (99, 0):' -- block_merge_resolution
}

register teeth_roles_merge_superseded
case_teeth_roles_merge_superseded() {
  teeth_roles $RG 'return key in base and any(key not in side for side in sides)' 'return False' -- allow_merge_keep_both_sides
}

# 闸门文件与基点

register teeth_roles_group_order
case_teeth_roles_group_order() {
  # 各组顺序自成权重，不要求与 roles 的顺序一致
  teeth_roles $RG '            if len(set(order)) != len(order):' '            if order != sorted(order) or len(set(order)) != len(order):' \
    -- config_group_order_independent
}

register teeth_roles_parent_config
case_teeth_roles_parent_config() {
  teeth_roles $RG 'findings.judge(commit_change(sha, parents[sha], base))' 'findings.judge(commit_change(sha, parents[sha], sha))' \
    -- config_from_parent_version config_parent_missing_skip
}

register teeth_roles_push_base
case_teeth_roles_push_base() {
  teeth_roles $RG 'base = (base_of(sha, set(parents),' 'base = (base_of(sha, set(),' -- block_config_deleted_in_range
}

register teeth_roles_config_error_skip
case_teeth_roles_config_error_skip() {
  teeth_roles $RG '        print(f"团队角色闸门：{base[:7]} 的 {CONFIG_FILE} 有误（{e}），跳过 {header()}。", file=sys.stderr)
        return None' '        raise' -- config_parent_invalid_warns
}

register teeth_roles_prepush_remotes
case_teeth_roles_prepush_remotes() {
  teeth_roles $RG 'commits_in(local, "--not", *exclude, "--remotes", base=' 'commits_in(local, "--not", *exclude, base=' \
    -- select_prepush_new_branch select_prepush_merged_published
}

register teeth_roles_prepush_exclude_remote_sha
case_teeth_roles_prepush_exclude_remote_sha() {
  teeth_roles $RG 'exclude = [remote] if not ZERO.match(remote)' 'exclude = [] if not ZERO.match(remote)' -- select_prepush_remote_sha
}

register teeth_roles_prepush_delete
case_teeth_roles_prepush_delete() {
  teeth_roles $RG 'if len(fields) < 4 or ZERO.match(fields[1]):' 'if len(fields) < 4:' -- select_prepush_delete_and_empty
}

register teeth_roles_prepush_unknown_remote
case_teeth_roles_prepush_unknown_remote() {
  teeth_roles $RG ' and git("cat-file", "-e", remote + "^{commit}", check=False) is not None' '' -- select_prepush_unknown_remote_sha
}

register teeth_roles_prepush_remote_tip
case_teeth_roles_prepush_remote_tip() {
  teeth_roles $RG 'base=exclude[0] if exclude else None' 'base=None' -- block_prepush_base_remote_tip
}

register teeth_roles_default_unpushed
case_teeth_roles_default_unpushed() {
  teeth_roles $RG 'commits_in("HEAD", "--not", "--remotes")' 'commits_in("HEAD")' -- select_default_unpushed
}

# 配置

register teeth_roles_code_case
case_teeth_roles_code_case() {
  teeth_roles $RG 'self.code_re = re.compile(r"〔\s*(" + codes + r")\s*〕", re.I)' 'self.code_re = re.compile(r"〔(" + codes + r")〕")' \
    -- block_edit_pm_line config_custom -- allow_edit_lower_or_unmarked
}

register teeth_roles_group_code_case
case_teeth_roles_group_code_case() {
  # documents 里的代号与 roles 里的代号不分大小写对上
  teeth_roles $RG 'if not (isinstance(code, str) and code.lower() in lowered):' 'if not (isinstance(code, str) and code in self.codes):' -- config_custom
}

register teeth_roles_trailer_name
case_teeth_roles_trailer_name() {
  teeth_roles $RG 'codes + "|" + names + r")\s*$"' 'codes + r")\s*$"' -- block_pure_delete_trailer hook_commit_message_encoding
}

register teeth_roles_cell_order
case_teeth_roles_cell_order() {
  teeth_roles $RG 'for index, words in enumerate(self.matches[:-1]):' 'for index, words in reversed(list(enumerate(self.matches[:-1]))):' \
    -- check_config_lists_roles
}

register teeth_roles_check_config_missing
case_teeth_roles_check_config_missing() {
  teeth_roles $RG '            if not os.path.exists(path):' '            if False:' -- check_config_missing_path_warns
}

register teeth_roles_config_code_unique
case_teeth_roles_config_code_unique() {
  teeth_roles $RG 'if code.lower() in (c.lower() for c in self.codes):' 'if code in self.codes:' -- check_config_errors
}

# 自动补代号与补标已有内容

register teeth_roles_precommit_author_code
case_teeth_roles_precommit_author_code() {
  teeth_roles $RG '    code = config.codes[roster[author]]' '    code = config.codes[-1]' -- precommit_marks_author_code hook_commit_marks_and_passes
}

register teeth_roles_precommit_table_cell
case_teeth_roles_precommit_table_cell() {
  teeth_roles $RG 'if body.lstrip().startswith("|") and' 'if False and' -- precommit_marks_author_code mark_existing_by_blame
}

register teeth_roles_precommit_trailing_space
case_teeth_roles_precommit_trailing_space() {
  teeth_roles $RG '    return f"{body}〔{code}〕{tail}"' '    return f"{line}〔{code}〕"' -- precommit_marks_author_code mark_existing_by_blame
}

register teeth_roles_precommit_unstaged
case_teeth_roles_precommit_unstaged() {
  teeth_roles $RG ' or git("hash-object", "--", path, check=False) != old_blob + "\n":' ' or False:' -- precommit_unstaged_changes
}

register teeth_roles_markdown_only
case_teeth_roles_markdown_only() {
  teeth_roles $RG ' and path.lower().endswith(MARKDOWN)) or path == p:' ') or path == p:' -- precommit_non_markdown_untouched
}

register teeth_roles_binary_skip
case_teeth_roles_binary_skip() {
  teeth_roles $RG '    if "\0" in text:
        return None' '    if False:
        return None' -- precommit_non_markdown_untouched
}

register teeth_roles_add_code_cr
case_teeth_roles_add_code_cr() {
  teeth_roles $RG 'body = line.rstrip(" \t\r")' 'body = line.rstrip(" \t")' -- precommit_crlf
}

register teeth_roles_precommit_clean_filter
case_teeth_roles_precommit_clean_filter() {
  teeth_roles $RG 'git("hash-object", "--", path, check=False)' 'git("hash-object", "--no-filters", "--", path, check=False)' -- precommit_autocrlf
}

register teeth_roles_precommit_worktree
case_teeth_roles_precommit_worktree() {
  teeth_roles $RG '    git("checkout-index", "-f", "--", path)' '    pass' -- precommit_marks_author_code precommit_autocrlf
}

register teeth_roles_precommit_only_paths
case_teeth_roles_precommit_only_paths() {
  teeth_roles $RG '.startswith("next-index")' '.startswith("no-such-index")' -- hook_commit_only_paths
}

register teeth_roles_precommit_roster
case_teeth_roles_precommit_roster() {
  teeth_roles $RG '    if author not in roster:' '    if False:' -- precommit_author_not_in_roster
}

register teeth_roles_precommit_merge
case_teeth_roles_precommit_merge() {
  teeth_roles $RG 'def mark_staged():
    """pre-commit 模式：给暂存区里新写、没带代号的行补上提交者在名单上的角色代号。补不上的留给 commit-msg 那一道报。"""
    if git("rev-parse", "-q", "--verify", "MERGE_HEAD", check=False) is not None:' 'def mark_staged():
    if False:' -- precommit_skips_merge
}

register teeth_roles_commit_author
case_teeth_roles_commit_author() {
  teeth_roles $RG 'ident = git("var", "GIT_AUTHOR_IDENT")' 'ident = git("var", "GIT_COMMITTER_IDENT")' -- hook_commit_author_option
}

register teeth_roles_commit_merge
case_teeth_roles_commit_merge() {
  teeth_roles $RG '    """commit-msg 模式：检查暂存区相对 HEAD 的改动与正在写的提交信息。正在提交的 merge 不在这里查（拿不到自动合并的结果），推送前那一道查。"""
    if git("rev-parse", "-q", "--verify", "MERGE_HEAD", check=False) is not None:' '    if False:' -- hook_commit_merge_skipped
}

register teeth_roles_commit_encoding
case_teeth_roles_commit_encoding() {
  teeth_roles $RG '.strip() or "utf-8"' '.strip() and "utf-8" or "utf-8"' -- hook_commit_message_encoding
}

register teeth_roles_mark_existing_lowest
case_teeth_roles_mark_existing_lowest() {
  teeth_roles $RG 'if role is None or config.level(role, group) == 1:' 'if role is None:' -- mark_existing_by_blame
}

register teeth_roles_mark_existing_mailmap
case_teeth_roles_mark_existing_mailmap() {
  teeth_roles $RG '"--format=%H %ae"' '"--format=%H %aE"' -- mark_existing_by_blame
}

register teeth_roles_label
case_teeth_roles_label() {
  teeth_roles $RG 'return f"{self.roles[role]}（〔{self.codes[role]}〕）"' 'return self.roles[role]' -- block_edit_pm_line -- allow_unmanaged_files
}

# hook 入口

register teeth_roles_hook_no_python
case_teeth_roles_hook_no_python() {
  # 找不到 python3 时拦下推送（放行等于不检查）
  teeth_roles $RH '已拦下推送。请在能找到 python3 的终端里推送。" >&2
  exit 1' '已拦下推送。请在能找到 python3 的终端里推送。" >&2
  exit 0' -- hook_no_python3_blocks -- hook_push_blocked
}

register teeth_roles_hook_no_gate
case_teeth_roles_hook_no_gate() {
  teeth_roles $RH '[ -n "${base}" ] || base=$(base_of "${local}") || continue' '[ -n "${base}" ] || base=$(base_of "${local}") || exit 1' \
    -- hook_no_gate_script_allows -- hook_push_blocked
}

register teeth_roles_gate_from_base
case_teeth_roles_gate_from_base() {
  teeth_roles $RH 'blob=$(git rev-parse -q --verify "${base}:.githooks/team-roles-gate.py" 2>/dev/null) || continue' \
    'blob=$(git rev-parse -q --verify "${local}:.githooks/team-roles-gate.py" 2>/dev/null) || continue' \
    -- hook_gate_removed_in_push_still_checks
}

register teeth_roles_commit_gate_from_base
case_teeth_roles_commit_gate_from_base() {
  teeth_roles $RH 'blob=$(git rev-parse -q --verify "${base}:.githooks/team-roles-gate.py" 2>/dev/null) || blob=' \
    'blob=$(git hash-object -w .githooks/team-roles-gate.py) || blob=' -- hook_commit_gate_changed_in_index
}

register teeth_roles_hook_per_ref
case_teeth_roles_hook_per_ref() {
  teeth_roles $RH '--pre-push || status=1' '--pre-push && exit 0 || status=1' -- hook_multi_ref_old_gate -- hook_push_blocked
}

register teeth_roles_hook_precommit
case_teeth_roles_hook_precommit() {
  teeth_roles $RH '      run_gate "${blob}" "" --pre-commit' '      :' -- hook_commit_marks_and_passes -- hook_push_blocked
}

register teeth_roles_install_precommit
case_teeth_roles_install_precommit() {
  teeth_roles $RI 'for hook in pre-push commit-msg pre-commit; do' 'for hook in pre-push commit-msg; do' \
    -- install_direct hook_commit_marks_and_passes -- hook_push_blocked
}

register teeth_roles_install_conflict
case_teeth_roles_install_conflict() {
  teeth_roles $RI 'if dispatch_conflict "${hooks}" "${hook}"; then' 'if false; then' \
    -- install_foreign_prepush -- install_direct
}

register teeth_roles_install_hookspath_scope
case_teeth_roles_install_hookspath_scope() {
  teeth_roles $RI 'hookspath=$(env -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS git config core.hooksPath || true)' \
    'hookspath=$(git config core.hooksPath || true)' -- install_injected_hookspath -- install_direct
}

register teeth_roles_install_hookspath
case_teeth_roles_install_hookspath() {
  teeth_roles $RI 'if [ -n "${hookspath}" ]; then' 'if false; then' -- install_hookspath_config -- install_direct
}

register teeth_roles_install_not_repo
case_teeth_roles_install_not_repo() {
  teeth_roles $RI 'root=$(git rev-parse --show-toplevel 2>/dev/null) || exit 0' \
    'root=$(git rev-parse --show-toplevel 2>/dev/null) || exit 1' -- install_not_a_repo -- install_direct
}

register teeth_roles_install_common_dir
case_teeth_roles_install_common_dir() {
  teeth_roles $RI 'common=$(git rev-parse --git-common-dir)' 'common=$(git rev-parse --git-dir)' \
    -- install_linked_worktree -- install_direct
}

register teeth_roles_install_mkdir
case_teeth_roles_install_mkdir() {
  teeth_roles $RI '  mkdir -p "${_hook}.d"' '  mkdir "${_hook}.d"' -- install_creates_hooks_dir -- install_direct
}

register teeth_roles_dispatch_migrate
case_teeth_roles_dispatch_migrate() {
  teeth_roles $RI '    cp "${_hook}" "${_hook}.d/revert-gate"' '    :' -- install_migrates_revert_entry -- install_direct
}

register teeth_roles_dispatch_revert_marker
case_teeth_roles_dispatch_revert_marker() {
  # 回退闸门直接装的入口不算冲突
  teeth_roles $RI "! grep -q -e '^# githooks dispatcher entry' -e '^# revert-gate hook entry' \"\$1/\$2\"" \
    "! grep -q -e '^# githooks dispatcher entry' \"\$1/\$2\"" -- install_migrates_revert_entry -- install_direct
}

register teeth_roles_dispatch_status
case_teeth_roles_dispatch_status() {
  # 任一入口拒绝即拒绝
  teeth_roles $RI 'exit "${status}"' 'exit 0' -- hook_dispatch_calls_all hook_push_with_revert_gate -- install_direct
}

register teeth_roles_dispatch_stdin
case_teeth_roles_dispatch_stdin() {
  # stdin 原样转给每个入口
  teeth_roles $RI '    printf '"'"'%s\n'"'"' "${input}" | sh "${entry}" "${0##*/}" "$@" || status=1' \
    '    sh "${entry}" "${0##*/}" "$@" </dev/null || status=1' -- hook_dispatch_calls_all hook_push_blocked -- install_direct
}

# ---------------------------------------------------------------------------

set +e
run_cases "$@"
rc=$?
set -e

if compare_snapshots "$SNAP_BEFORE" "$(repo_snapshot)"; then
  echo "PASS repo_untouched"
else
  echo "FAIL repo_untouched: 真实仓库在运行前后不一致"
  rc=1
fi
exit "$rc"
