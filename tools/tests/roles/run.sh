#!/usr/bin/env bash
# 团队角色闸门（plugins/bjj-setup-agent/skills/team-roles/template/）的回归测试。
#   bash tools/tests/roles/run.sh [-v] [<用例名>...]
# 环境变量 ROLES_TEMPLATE_DIR 可指向另一份 template 目录（含 githooks/ 与 team-roles.json，如故意改坏的副本），
# 默认测仓库里的那份；分派入口的用例另外用到回退闸门的 githooks（REVERT_TEMPLATE_DIR，默认仓库里的那份）。
#
# 夹具 proj（每个用例复制一份）：默认配置；名单上有产品经理、leader、默认作者（开发担当）；
# 看板 $DOC 里四行：〔DEV〕、〔PM〕、〔TL〕各一行与一行没标代号的旧内容；开发规范 $CODE_DOC 里〔TL〕、〔DEV〕、〔PM〕各一行。
# 闸门的判定看退出码与关键片段，不断言整句。

source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)/lib/common.sh"

ROLES_SRC=${ROLES_TEMPLATE_DIR:-$REPO_ROOT/plugins/bjj-setup-agent/skills/team-roles/template}
ROLES_SRC=$(cd "$ROLES_SRC" && pwd -P)
GATE=$ROLES_SRC/githooks/team-roles-gate.py
[ -f "$GATE" ] || die "找不到闸门脚本：$GATE"
[ -f "$ROLES_SRC/team-roles.json" ] || die "找不到默认配置：$ROLES_SRC/team-roles.json"
REVERT_SRC=${REVERT_TEMPLATE_DIR:-$REPO_ROOT/plugins/bjj-setup-git/skills/revert-gate/template/githooks}
REVERT_SRC=$(cd "$REVERT_SRC" && pwd -P)
[ -f "$REVERT_SRC/install.sh" ] || die "找不到回退闸门：$REVERT_SRC"

SNAP_BEFORE=$(repo_snapshot)
make_tmp

# ---------------------------------------------------------------------------
# 常量

DOC=docs/product/kds/board.md
CODE_DOC=docs/standards/coding.md
TEAM=docs/team.md
ME=tester@example.invalid   # make_tmp 设的默认作者，登记为开发担当
PM_MAIL=pm@example.test
LEAD_MAIL=lead@example.test
NOBODY_MAIL=nobody@example.test    # 不在名单上

DEV='- 普通决策：卡片按时间排序〔DEV〕'
PM='- 经理决策：超时变红〔PM〕'
LEADER='- 老板决策：默认三列〔TL〕'
PLAIN='- 没标出处的旧内容'
PM_BAD='- 经理决策：超时变橙'          # 改了产品经理的行、没标代号
PM_OK='- 经理决策：超时变橙〔PM〕'
BASE_TEXT=$(printf '%s\n' '# 看板' "$DEV" "$PM" "$LEADER" "$PLAIN")
CODE_TL='- 命名用大驼峰〔TL〕'
CODE_DEV='- 缩进两格〔DEV〕'
CODE_PM='- 经理写的规范〔PM〕'
CODE_TEXT=$(printf '%s\n' '# 规范' "$CODE_TL" "$CODE_DEV" "$CODE_PM")
PM_TRAILER='决策来源: PM'
LEADER_TRAILER='决策来源: TL'
SUMMARY_TAIL='修改报出的提交本身（git commit --amend 或 git rebase -i），追加新提交无效。'
ZERO_SHA=0000000000000000000000000000000000000000

# ---------------------------------------------------------------------------
# 夹具与小工具

put() { # put <文件> <行>...
  mkdir -p "$(dirname "$1")"
  printf '%s\n' "${@:2}" >"$1"
}

sha() { git -C "$1" rev-parse "$2"; }

# commit_as <目录> <邮箱> <提交信息段>...：author 与 committer 都用这个邮箱，每段一个 -m。
commit_as() {
  local d=$1 mail=$2 m=() s
  shift 2
  for s in "$@"; do m+=(-m "$s"); done
  git -C "$d" add -A
  # 夹具与违规样本不经提交时那两道，留给要查的那一层去判
  GIT_AUTHOR_EMAIL=$mail GIT_COMMITTER_EMAIL=$mail git -C "$d" commit -q --no-verify "${m[@]}"
}

# 把闸门（三个脚本与配置）按安装后的布局放进 <目录>/.githooks/。
install_roles() {
  mkdir -p "$1/.githooks"
  cp -p "$ROLES_SRC/githooks/"* "$1/.githooks/"
  cp "$ROLES_SRC/team-roles.json" "$1/.githooks/team-roles.json"
}

# 闸门：gate <仓库> [参数]...；带 stdin 的用 with_input。
gate() {
  local d=$1
  shift
  run_at "$d" python3 -I "$GATE" "$@"
}

with_input() { # with_input <stdin 内容> <命令>...
  local input=$1
  shift
  printf '%s' "$input" | "$@"
}

prepush_line() { # prepush_line <本地 sha> <远端 sha> [<ref>]
  local ref=${3:-refs/heads/main}
  printf '%s %s %s %s\n' "$ref" "$1" "$ref" "$2"
}

team_doc() { # team_doc [<追加的表格行>]...
  printf '%s\n' '# 团队与职责' '' '## 成员' '' \
    '| 角色 | 成员（git 邮箱） | 职责范围 |' \
    '|------|------------------|----------|' \
    "| 产品经理 | \`$PM_MAIL\` | 产品决策的最终归属 |" \
    "| 项目开发 leader | \`$LEAD_MAIL\` | 全项目开发 |" \
    "| 管理端开发担当 | \`$ME\` | Admin |" "$@"
}

build_proj() {
  local d=$T/base-proj
  git -C "$T" init -q -b main "$d"
  install_roles "$d"
  mkdir -p "$d/$(dirname "$DOC")" "$d/$(dirname "$CODE_DOC")"
  team_doc >"$d/$TEAM"
  printf '%s\n' "$BASE_TEXT" >"$d/$DOC"
  printf '%s\n' "$CODE_TEXT" >"$d/$CODE_DOC"
  commit_as "$d" "$ME" "docs: base"
}

# 每个用例的夹具：复制基础夹具，P 为仓库、BASE 为起点、FILE 为被改的受管文档。
fixture() {
  P=$CASE_DIR/repo
  cp -R "$T/base-proj" "$P"
  BASE=$(sha "$P" HEAD)
  FILE=$DOC
}

# attempt <内容> [<提交信息段>...]：回到 BASE，以默认作者提交一次对 $FILE 的改动，再查 BASE..HEAD。
attempt() {
  local content=$1
  shift
  git -C "$P" reset -q --hard "$BASE"
  printf '%s\n' "$content" >"$P/$FILE"
  commit_as "$P" "$ME" "${@:-docs: change}"
  try gate "$P" "$BASE..HEAD"
}

# change <期望退出码> <说明> <内容> [<提交信息段>...]
change() {
  local rc=$1 what=$2
  shift 2
  attempt "$@"
  expect_rc "$rc" "$what"
}

add_remote() { # 在用例目录建 bare remote 并推送 main，路径写入 R
  R=$CASE_DIR/remote.git
  git -C "$CASE_DIR" init -q --bare -b main remote.git
  git -C "$P" remote add origin "$R"
  git -C "$P" push -q origin main
}

expect_blocked() {
  expect_rc 1 "$1"
  expect_out "团队角色闸门" "$1"
}

UNMARKED='新写的行没有出处代号'
LOWER='这处改动只有'

# ---------------------------------------------------------------------------
# 删改带代号的行

register block_edit_pm_line
case_block_edit_pm_line() {
  fixture
  change 1 "改产品经理的行、没标代号" "${BASE_TEXT/"$PM"/$PM_BAD}"
  expect_out "$UNMARKED"
  expect_out "删改了「产品经理（〔PM〕）」所定的内容，这处改动只有「开发担当（〔DEV〕）」的出处"
  expect_out "    - $PM"
  change 1 "标〔DEV〕" "${BASE_TEXT/"$PM"/${PM_BAD}〔DEV〕}"
  expect_not_out "$UNMARKED"
  expect_out "$LOWER"
  change 1 "标〔TL〕" "${BASE_TEXT/"$PM"/${PM_BAD}〔TL〕}"
  change 0 "标〔PM〕" "${BASE_TEXT/"$PM"/$PM_OK}"
  change 0 "代号大小写与空白宽松" "${BASE_TEXT/"$PM"/${PM_BAD}〔 pm 〕}"
  change 0 "代号标在行中间也认" "${BASE_TEXT/"$PM"/- 经理决策〔PM〕：超时变橙}"
  change 1 "半角括号不认" "${BASE_TEXT/"$PM"/${PM_BAD}[PM]}"
  change 1 "旧写法（来自产品经理）不认" "${BASE_TEXT/"$PM"/${PM_BAD}（来自产品经理）}"
}

register allow_edit_lower_or_unmarked
case_allow_edit_lower_or_unmarked() {
  fixture
  change 0 "改 leader 的行标〔TL〕" "${BASE_TEXT/"$LEADER"/- 老板决策：默认四列〔TL〕}"
  change 0 "改 leader 的行标〔PM〕" "${BASE_TEXT/"$LEADER"/- 老板决策：默认四列〔PM〕}"
  change 1 "改 leader 的行标〔DEV〕" "${BASE_TEXT/"$LEADER"/- 老板决策：默认四列〔DEV〕}"
  expect_out "删改了「项目 leader（〔TL〕）」所定的内容"
  change 0 "改担当的行" "${BASE_TEXT/"$DEV"/- 普通决策：卡片按优先级排序〔DEV〕}"
  change 0 "改没标代号的旧行" "${BASE_TEXT/"$PLAIN"/- 改过的内容〔DEV〕}"
  change 0 "删没标代号的旧行" "$(printf '%s\n' '# 看板' "$DEV" "$PM" "$LEADER")"
  change 0 "删担当的行" "$(printf '%s\n' '# 看板' "$PM" "$LEADER" "$PLAIN")"
}

register block_code_last_wins
case_block_code_last_wins() {
  # 一行有几个代号时认最后一个
  fixture
  change 1 "最后一个是〔DEV〕" "${BASE_TEXT/"$PM"/${PM_BAD}〔PM〕〔DEV〕}"
  change 0 "最后一个是〔PM〕" "${BASE_TEXT/"$PM"/${PM_BAD}〔DEV〕〔PM〕}"
}

register block_pure_delete_trailer
case_block_pure_delete_trailer() {
  local t=${BASE_TEXT/"$PM"$'\n'/}
  fixture
  change 1 "纯删除产品经理的行" "$t"
  expect_out "删改了「产品经理（〔PM〕）」所定的内容，这处改动只有「开发担当（〔DEV〕）」的出处"
  change 0 "声明了 PM" "$t" "docs: remove" "$PM_TRAILER"
  change 0 "声明写角色名也认" "$t" "docs: remove" "决策来源: 产品经理"
  change 0 "全角冒号" "$t" "docs: remove" "决策来源：PM"
  change 1 "声明了 TL 不够" "$t" "docs: remove" "$LEADER_TRAILER"
  change 1 "声明写在句子里不算" "$t" "docs: remove per $PM_TRAILER"
  change 1 "声明写成旧的标注不算" "$t" "docs: remove（来自产品经理）"
}

register allow_trailer_covers_commit
case_allow_trailer_covers_commit() {
  # 来源声明作用于整个提交
  fixture
  change 0 "删两行加声明" "$(printf '%s\n' '# 看板' "$DEV" "$PLAIN")" "docs: remove" "$PM_TRAILER"
  change 1 "声明 TL 删不了 PM 的行" "$(printf '%s\n' '# 看板' "$DEV" "$PLAIN")" "docs: remove" "$LEADER_TRAILER"
  expect_out "    - $PM"
  expect_not_out "    - $LEADER"
}

register block_code_same_hunk_other_line
case_block_code_same_hunk_other_line() {
  # 一处改动的出处取新写的带代号行里最低的：一行〔PM〕捎带不了同一处标〔DEV〕的删改
  fixture
  change 1 "相邻行的〔PM〕不算" "$(printf '%s\n' '# 看板' "$DEV" "${PM_BAD}〔DEV〕" '- 紧邻的新决策〔PM〕' "$PLAIN")"
  change 0 "每行都是〔PM〕" "$(printf '%s\n' '# 看板' "$DEV" "$PM_OK" '- 老板决策：默认四列〔PM〕' "$PLAIN")"
}

register block_multiple_violations_reported
case_block_multiple_violations_reported() {
  fixture
  change 1 "两处违规" "$(printf '%s\n' '# 看板' "$DEV" '- 改一〔DEV〕' "$PLAIN" '- 新加')"
  expect_out "团队角色闸门：3 处问题。$SUMMARY_TAIL"
}

# ---------------------------------------------------------------------------
# 新写的行要带代号

register block_new_line_unmarked
case_block_new_line_unmarked() {
  fixture
  change 1 "新加一行没标代号" "$BASE_TEXT"$'\n- 新加的一条'
  expect_out "docs/product/kds/board.md: $UNMARKED"
  expect_out "    + - 新加的一条"
  expect_out "可用的代号：〔PM〕产品经理、〔TL〕项目 leader、〔DEV〕开发担当"
  change 0 "标〔DEV〕" "$BASE_TEXT"$'\n- 新加的一条〔DEV〕'
  change 0 "不含字母或数字的行" "$BASE_TEXT"$'\n\n---\n|---|---|\n- *\n```\n```'
}

register allow_exempt_lines
case_allow_exempt_lines() {
  # 标题、表格表头、代码块（含围栏）里的行不要求代号；表格的数据行要
  local table=$'| 列 | 说明 |\n|---|---|'
  fixture
  change 0 "标题" "$BASE_TEXT"$'\n## 新的一节\n### 再一节'
  change 0 "setext 标题" "$BASE_TEXT"$'\n\n新的一节\n====\n\n另一节\n----'
  change 0 "代码块" "$BASE_TEXT"$'\n```js\nconst a = 1\n```\n~~~~\nplain text\n~~~~'
  change 1 "代码块关上之后照查" "$BASE_TEXT"$'\n```\ncode\n```\n- 块后新加'
  change 0 "缩进的围栏也认" "$BASE_TEXT"$'\n  ```\n  code\n  ```'
  change 0 "表头与带代号的数据行" "$BASE_TEXT"$'\n'"$table"$'\n| A | 甲〔DEV〕 |'
  change 1 "数据行没标代号" "$BASE_TEXT"$'\n'"$table"$'\n| A | 甲 |'
  expect_out "    + | A | 甲 |"
  expect_not_out "    + | 列 | 说明 |"
}

register allow_kept_lines
case_allow_kept_lines() {
  # 改动前后去掉 ASCII 空白后相同的行：移动、改缩进、表格重新对齐，不算删改，也不要求补代号
  fixture
  change 0 "把产品经理的行移到末尾" "$(printf '%s\n' '# 看板' "$DEV" "$LEADER" "$PLAIN" "$PM")"
  change 0 "改缩进" "${BASE_TEXT/"$PM"/  $PM}"
  change 0 "移动没标代号的旧行" "$(printf '%s\n' '# 看板' "$PLAIN" "$DEV" "$PM" "$LEADER")"
  git -C "$P" reset -q --hard "$BASE"
  put "$P/$DOC" '# 看板' '| 列 | 说明 |' '|---|---|' '| A | 甲〔PM〕 |' '| B | 旧行 |'
  commit_as "$P" "$PM_MAIL" "docs: table"
  BASE=$(sha "$P" HEAD)
  change 0 "表格重新对齐" "$(printf '%s\n' '# 看板' '| 列  | 说明      |' '|-----|-----------|' '| A   | 甲〔PM〕  |' '| B   | 旧行      |')"
  change 1 "插全角空格不是只改空白" "$(printf '%s\n' '# 看板' '| 列 | 说明 |' '|---|---|' '| A | 甲〔PM〕 |' '| B | 旧　行 |')"
  expect_out "    + | B | 旧　行 |"
}

register block_move_to_other_doc
case_block_move_to_other_doc() {
  # 同组的另一份文档里也认作保留；移到别组按删除算
  fixture
  git -C "$P" reset -q --hard "$BASE"
  printf '%s\n' "${BASE_TEXT/"$PM"$'\n'/}" >"$P/$DOC"
  put "$P/docs/product/other.md" '# 别的' "$PM"
  commit_as "$P" "$ME" "docs: move in group"
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "同组内移动"
  git -C "$P" reset -q --hard "$BASE"
  printf '%s\n' "${BASE_TEXT/"$PM"$'\n'/}" >"$P/$DOC"
  printf '%s\n' "$CODE_TEXT" "$PM" >"$P/$CODE_DOC"
  commit_as "$P" "$ME" "docs: move to standards"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "移到别组"
  expect_out "    - $PM"
}

# ---------------------------------------------------------------------------
# 文档组的权重

register block_standards_weights
case_block_standards_weights() {
  # 开发规范组只列 leader 与开发担当：〔PM〕在这里按最低一级算
  fixture
  FILE=$CODE_DOC
  change 1 "改 leader 的规范标〔PM〕" "${CODE_TEXT/"$CODE_TL"/- 命名用小驼峰〔PM〕}"
  expect_out "删改了「项目 leader（〔TL〕）」所定的内容，这处改动只有「开发担当（〔DEV〕）」的出处"
  change 1 "新加一条没标" "$CODE_TEXT"$'\n- 新规范'
  expect_out "可用的代号：〔TL〕项目 leader、〔DEV〕开发担当"
  change 0 "标〔TL〕" "${CODE_TEXT/"$CODE_TL"/- 命名用小驼峰〔TL〕}"
  change 0 "〔PM〕标的规范谁都能改" "${CODE_TEXT/"$CODE_PM"/- 改了〔DEV〕}"
  change 0 "新加一条标〔PM〕也算有代号" "$CODE_TEXT"$'\n- 新规范〔PM〕'
}

register block_mixed_groups
case_block_mixed_groups() {
  # 一个提交里同时改两组：各按各的权重
  fixture
  printf '%s\n' "${BASE_TEXT/"$LEADER"/- 老板决策：默认四列〔TL〕}" >"$P/$DOC"
  printf '%s\n' "${CODE_TEXT/"$CODE_TL"/- 命名用小驼峰〔DEV〕}" >"$P/$CODE_DOC"
  commit_as "$P" "$ME" "docs: both"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "规范那组违规"
  expect_out "$CODE_DOC: 删改了"
  expect_not_out "$DOC: 删改了"
}

register allow_unmanaged_files
case_allow_unmanaged_files() {
  # 目录前缀相同的别的目录、受管目录下的非 Markdown、按文件列出的路径加了后缀的，都不受管
  fixture
  config_tweak "d['documents'][1]['paths'].append('docs/rules.md')"
  commit_as "$P" "$ME" "config: add file" "$PM_TRAILER"
  BASE=$(sha "$P" HEAD)
  put "$P/docs/productx/a.md" '- 没标'
  put "$P/docs/standards/coding.md.bak" '- 没标'
  put "$P/docs/rules.md.bak" '- 没标'
  put "$P/README.md" '- 没标'
  commit_as "$P" "$NOBODY_MAIL" "docs: unmanaged"
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "非受管文件"
  expect_eq "$OUT" "" "不输出任何东西"
}

register block_new_doc_in_standards_dir
case_block_new_doc_in_standards_dir() {
  # 默认配置里 docs/standards/ 下新建的文档自动受管
  fixture
  put "$P/docs/standards/api.md" '# 接口规范' '- 错误码统一用 E 开头'
  commit_as "$P" "$ME" "docs: api standard"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "docs/standards/ 下的新文档受管"
  expect_out "docs/standards/api.md: $UNMARKED"
}

register allow_roster_change_unchecked
case_allow_roster_change_unchecked() {
  # 名单不参与判定：改名单不用声明
  fixture
  team_doc "| 产品经理 | \`$NOBODY_MAIL\` | 新人 |" >"$P/$TEAM"
  commit_as "$P" "$ME" "docs: roster"
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "改名单"
}

# ---------------------------------------------------------------------------
# 整份文件与文件名

register block_delete_whole_file
case_block_delete_whole_file() {
  fixture
  git -C "$P" rm -q "$DOC"
  commit_as "$P" "$ME" "docs: drop board"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "删整份文档"
  expect_out "    - $PM"
  expect_out "    - $LEADER"
  git -C "$P" commit -q --amend --no-verify -m "docs: drop board" -m "$PM_TRAILER"
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "声明了 PM"
  git -C "$P" reset -q --hard "$BASE"
  put "$P/docs/product/plain.md" '# x' "$DEV" "$PLAIN"
  commit_as "$P" "$ME" "docs: plain"
  git -C "$P" rm -q docs/product/plain.md
  commit_as "$P" "$ME" "docs: drop plain"
  try gate "$P" "HEAD~1..HEAD"
  expect_rc 0 "删只有低级与无代号内容的文档"
}

register block_rename_cross_group
case_block_rename_cross_group() {
  # 跨组改名按旧组整份删除算；同组改名照常
  fixture
  mkdir -p "$P/docs/standards"
  git -C "$P" mv "$DOC" docs/standards/board.md
  commit_as "$P" "$ME" "docs: move to standards"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "原样改名到别组"
  expect_out "删改了「产品经理（〔PM〕）」所定的内容"
  git -C "$P" reset -q --hard "$BASE"
  git -C "$P" mv "$DOC" docs/product/board.md
  commit_as "$P" "$ME" "docs: rename in group"
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "同组原样改名"
}

special_name() { # special_name <文件名> <说明>
  local f=$1
  fixture
  put "$P/$f" "$BASE_TEXT"
  commit_as "$P" "$PM_MAIL" "docs: add"
  BASE=$(sha "$P" HEAD)
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$f"
  commit_as "$P" "$ME" "docs: edit"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "$2"
  expect_out "    - $PM"
}

register block_special_filenames
case_block_special_filenames() {
  # 中文与空格；按文件配置的受管路径也认得出（git 给含空格的路径行尾补制表符）
  local f='docs/规范 文件.md'
  special_name 'docs/product/看板 设计.md' "中文与空格"
  rm -rf "$P"
  fixture
  config_tweak "d['documents'][1]['paths'].append('$f')"
  put "$P/$f" "$CODE_TEXT"
  commit_as "$P" "$ME" "docs: add file" "$PM_TRAILER"
  BASE=$(sha "$P" HEAD)
  FILE=$f
  change 1 "按文件配置的路径含空格" "${CODE_TEXT/"$CODE_TL"/- 命名用小驼峰〔DEV〕}"
}

register block_quoted_path
case_block_quoted_path() {
  special_name 'docs/product/b"d\\x.md' "引号与反斜杠"
}

register block_diff_prefix_configs
case_block_diff_prefix_configs() {
  # 本地的 diff 前缀、颜色、外部 diff 等设置不影响解析
  local k
  fixture
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  for k in "diff.noprefix=true" "diff.mnemonicPrefix=true" "diff.srcPrefix=x/" "diff.dstPrefix=y/" "color.ui=always" "diff.external=true" "diff.renames=false"; do
    git -C "$P" config "${k%%=*}" "${k#*=}"
    try gate "$P" "$BASE..HEAD"
    expect_blocked "$k"
    git -C "$P" config --unset "${k%%=*}"
  done
}

register block_dash_dash_content
case_block_dash_dash_content() {
  # 内容以 -- 或 ++ 开头的行照常解析
  fixture
  put "$P/$DOC" '# 看板' '-- 经理定的〔PM〕' '++ 别的〔DEV〕'
  commit_as "$P" "$PM_MAIL" "docs: dashes"
  BASE=$(sha "$P" HEAD)
  change 1 "改 -- 开头的行" "$(printf '%s\n' '# 看板' '-- 改了〔DEV〕' '++ 别的〔DEV〕')"
  change 0 "改 ++ 开头的行" "$(printf '%s\n' '# 看板' '-- 经理定的〔PM〕' '++ 改了〔DEV〕')"
}

register block_gitattributes_binary
case_block_gitattributes_binary() {
  # 工作树的 .gitattributes 把受管文档标成 -diff，也不能让改动从 diff 里消失
  fixture
  printf 'docs/** -diff\n' >"$P/.gitattributes"
  commit_as "$P" "$ME" "chore: attributes"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "受管文档标成 -diff"
}

register allow_shallow_clone
case_allow_shallow_clone() {
  # 判定只看文字，浅克隆照常判
  local s=$CASE_DIR/shallow
  fixture
  git -C "$CASE_DIR" clone -q --depth 1 "file://$P" shallow
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_OK}" >"$s/$DOC"
  commit_as "$s" "$ME" "docs: ok in shallow"
  try gate "$s" "HEAD~1..HEAD"
  expect_rc 0 "浅克隆里合规"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$s/$DOC"
  commit_as "$s" "$ME" "docs: violate in shallow"
  try gate "$s" "HEAD~1..HEAD"
  expect_blocked "浅克隆里违规"
}

# ---------------------------------------------------------------------------
# merge

merge_conflict() { # merge_conflict <side 的看板> <main 的看板>：在 side 与 main 上各提交一次再 merge（冲突）
  git -C "$P" switch -q -c side
  printf '%s\n' "$1" >"$P/$DOC"
  commit_as "$P" "$PM_MAIL" "docs: side"
  git -C "$P" switch -q main
  printf '%s\n' "$2" >"$P/$DOC"
  commit_as "$P" "$PM_MAIL" "docs: main"
  try git -C "$P" merge -q side
  expect_rc 1 "merge 应当冲突"
}

resolve() { # resolve <看板> [<提交信息段>...]：写入解冲突的结果并以默认作者提交 merge
  local m=() s
  printf '%s\n' "$1" >"$P/$DOC"
  shift
  for s in "merge side" "$@"; do m+=(-m "$s"); done
  git -C "$P" add -A
  git -C "$P" commit -q --no-verify "${m[@]}"
}

register block_merge_resolution
case_block_merge_resolution() {
  # merge 查相对自动合并结果多出来的改动：解冲突时改掉产品经理的内容要有出处
  fixture
  merge_conflict "${BASE_TEXT/"$PM"/- 经理决策：超时变橙〔PM〕}" "${BASE_TEXT/"$PM"/- 经理决策：超时变黄〔PM〕}"
  resolve "${BASE_TEXT/"$PM"/- 经理决策：超时变紫}"
  [ -n "$(git -C "$P" rev-list --merges -1 HEAD)" ] || fail "HEAD 应是 merge 提交"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "解冲突时改成自己的写法"
  expect_out "超时变黄〔PM〕"
  expect_out "超时变橙〔PM〕"
  expect_out "$UNMARKED"
  git -C "$P" reset -q --hard HEAD^
  try git -C "$P" merge -q side
  resolve "${BASE_TEXT/"$PM"/- 经理决策：超时变橙〔PM〕}"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "取一侧的写法也丢掉了另一侧产品经理的决策"
  expect_out "    - - 经理决策：超时变黄〔PM〕"
  expect_not_out "    - - 经理决策：超时变橙〔PM〕"
  git -C "$P" commit -q --amend --no-verify -m "merge side" -m "$PM_TRAILER"
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "声明了 PM"
}

merge_keep_both() { # merge_keep_both <merge.conflictStyle>
  fixture
  git -C "$P" config merge.conflictStyle "$1"
  put "$P/$DOC" '# 看板' '- 甲决策：一〔PM〕' '- 乙决策：二〔PM〕'
  commit_as "$P" "$PM_MAIL" "docs: reset"
  BASE=$(sha "$P" HEAD)
  merge_conflict "$(printf '%s\n' '# 看板' '- 甲决策：一改〔PM〕' '- 乙决策：二〔PM〕')" \
    "$(printf '%s\n' '# 看板' '- 甲决策：一〔PM〕' '- 乙决策：二改〔PM〕')"
  resolve "$(printf '%s\n' '# 看板' '- 甲决策：一改〔PM〕' '- 乙决策：二改〔PM〕')"
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "两边都留（$1）"
  printf '%s\n' '# 看板' '- 甲决策：一改〔PM〕' '- 乙决策：开发改〔DEV〕' >"$P/$DOC"
  git -C "$P" add -A
  git -C "$P" commit -q --amend --no-verify -m "merge side"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "换成自己的写法（$1）"
}

register allow_merge_keep_both_sides
case_allow_merge_keep_both_sides() { merge_keep_both merge; }

register allow_merge_keep_both_sides_diff3
case_allow_merge_keep_both_sides_diff3() { merge_keep_both diff3; }

register allow_merge_clean
case_allow_merge_clean() {
  # 没有冲突、没有手改的 merge 没有可查的改动
  fixture
  git -C "$P" switch -q -c side
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: side violate"
  git -C "$P" switch -q main
  put "$P/other.txt" x
  commit_as "$P" "$ME" "chore: main"
  git -C "$P" merge -q --no-ff --no-verify -m "merge side" side
  try gate "$P" "HEAD^1..HEAD" "^side"
  expect_rc 0 "干净的 merge 本身"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "带进来的违规提交照查"
  expect_out "docs: side violate"
  expect_not_out "merge side"
}

register block_merge_handmade
case_block_merge_handmade() {
  # 手造的 merge（第二父提交就是第一父提交的祖先）里改受管文档，一样查
  local tree c
  fixture
  put "$P/x.txt" x
  commit_as "$P" "$ME" "chore: x"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  git -C "$P" add -A
  tree=$(git -C "$P" write-tree)
  c=$(git -C "$P" commit-tree "$tree" -p HEAD -p HEAD~1 -m "Merge")
  git -C "$P" reset -q --hard "$c"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "手造的 merge"
  expect_out "删改了「产品经理（〔PM〕）」所定的内容"
}

# ---------------------------------------------------------------------------
# 闸门的配置与脚本

register block_gate_files_need_top_trailer
case_block_gate_files_need_top_trailer() {
  local f
  for f in .githooks/team-roles.json .githooks/team-roles-gate.py .githooks/team-roles-hook.sh .githooks/team-roles-install.sh; do
    fixture
    printf '\n' >>"$P/$f"
    commit_as "$P" "$ME" "chore: touch $f"
    try gate "$P" "$BASE..HEAD"
    expect_blocked "改 $f 没声明"
    expect_out "$f: 闸门的配置与脚本要由「产品经理」定"
    expect_out "在提交信息里加一行「决策来源: PM」"
    git -C "$P" commit -q --amend --no-verify -m "chore: touch $f" -m "$LEADER_TRAILER"
    try gate "$P" "$BASE..HEAD"
    expect_blocked "声明 TL 不够：$f"
    git -C "$P" commit -q --amend --no-verify -m "chore: touch $f" -m "$PM_TRAILER"
    try gate "$P" "$BASE..HEAD"
    expect_rc 0 "声明 PM：$f"
    rm -rf "$P"
  done
}

register block_config_deleted_in_range
case_block_config_deleted_in_range() {
  # 先删配置、再改、再恢复，一起推：配置取自推送基点，照查
  fixture
  git -C "$P" rm -q .githooks/team-roles.json
  commit_as "$P" "$ME" "chore: drop config" "$PM_TRAILER"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: edit pm line"
  cp "$ROLES_SRC/team-roles.json" "$P/.githooks/team-roles.json"
  commit_as "$P" "$ME" "chore: restore config" "$PM_TRAILER"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "删配置绕过"
  expect_out "docs: edit pm line"
}

config_tweak() { # config_tweak <python 语句，d 为配置对象>
  python3 -c 'import json,sys; p=sys.argv[1]; d=json.load(open(p)); exec(sys.argv[2]); open(p,"w").write(json.dumps(d, ensure_ascii=False))' \
    "$P/.githooks/team-roles.json" "$1"
}

register config_from_parent_version
case_config_from_parent_version() {
  # 定级用基点的配置：同一提交里把产品经理降成最低也不影响本次判定，下一个提交起才生效
  fixture
  config_tweak 'd["documents"][0]["roles"]=["TL","DEV"]'
  printf '%s\n' "${BASE_TEXT/"$PM"/${PM_BAD}〔DEV〕}" >"$P/$DOC"
  commit_as "$P" "$ME" "chore: demote pm and edit" "$PM_TRAILER"
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "声明了 PM：配置与删改都放行"
  git -C "$P" commit -q --amend --no-verify -m "chore: demote pm and edit" -m "$LEADER_TRAILER"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "同一提交里改的配置不参与判定"
  expect_out "删改了「产品经理（〔PM〕）」所定的内容"
  git -C "$P" reset -q --hard "$BASE"
  config_tweak 'd["documents"][0]["roles"]=["TL","DEV"]'
  commit_as "$P" "$ME" "chore: demote pm" "$PM_TRAILER"
  printf '%s\n' "${BASE_TEXT/"$PM"/- 再改〔DEV〕}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: edit under new config"
  try gate "$P" "HEAD~1..HEAD"
  expect_rc 0 "下一个提交起按新配置"
}

register config_parent_missing_skip
case_config_parent_missing_skip() {
  # 基点里没有配置的提交不查（含引入闸门的那个提交与根提交）
  P=$CASE_DIR/repo
  git -C "$CASE_DIR" init -q -b main repo
  put "$P/$DOC" '# 看板' "$PM"
  commit_as "$P" "$ME" "docs: v0"
  put "$P/$DOC" '# 看板' '- 改一'
  commit_as "$P" "$ME" "docs: v1"
  install_roles "$P"
  put "$P/$DOC" '# 看板' '- 改二'
  commit_as "$P" "$ME" "docs: v2 adds gate"
  try gate "$P" HEAD
  expect_rc 0 "引入闸门之前与引入时的提交都不查"
  put "$P/$DOC" '# 看板' '- 改三'
  commit_as "$P" "$ME" "docs: v3"
  try gate "$P" HEAD
  expect_blocked "引入闸门之后照查"
  expect_out "docs: v3"
  expect_not_out "docs: v1"
  expect_not_out "docs: v2"
}

register config_parent_invalid_warns
case_config_parent_invalid_warns() {
  fixture
  printf '{ broken\n' >"$P/.githooks/team-roles.json"
  commit_as "$P" "$ME" "chore: break config" "$PM_TRAILER"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate under broken config"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "范围里改坏配置照查"
  try gate "$P" "HEAD~1..HEAD"
  expect_rc 0 "基点配置有误时跳过"
  expect_out "的 .githooks/team-roles.json 有误（不是合法的 JSON"
  expect_out "，跳过 "
}

# 自定义配置：四个角色、受管目录 specs/ 与文件 ./STYLE.md、trailer Decided-By。
CUSTOM_CONFIG='{
  "roster": "people/roster.md",
  "roles": [
    {"name": "Director", "code": "D", "match": ["director"]},
    {"name": "Arch Lead", "code": "ARCH", "match": ["architect"]},
    {"name": "设计师", "code": "设计", "match": ["设计"]},
    {"name": "成员", "code": "M"}
  ],
  "documents": [
    {"paths": ["specs/"], "roles": ["D", "ARCH", "设计", "M"]},
    {"paths": ["./STYLE.md"], "roles": ["设计", "m"]}
  ],
  "trailer": "Decided-By"
}'
SPEC_TEXT=$(printf '%s\n' '# Spec' '- 接口走 v2〔D〕' '- 缓存放在边缘层〔ARCH〕' '- 主色用蓝〔设计〕' '- 示例用 TS〔M〕')
STYLE_TEXT=$(printf '%s\n' '# Style' '- 按钮不用阴影〔D〕' '- 圆角 8px〔设计〕')

custom_fixture() {
  P=$CASE_DIR/repo
  git -C "$CASE_DIR" init -q -b main repo
  install_roles "$P"
  printf '%s\n' "$CUSTOM_CONFIG" >"$P/.githooks/team-roles.json"
  put "$P/people/roster.md" '| Role | Who |' '|---|---|' "| Director | \`$PM_MAIL\` |" "| 前端 | \`$ME\` |"
  put "$P/specs/a.md" "$SPEC_TEXT"
  put "$P/STYLE.md" "$STYLE_TEXT"
  commit_as "$P" "$ME" "docs: base"
  BASE=$(sha "$P" HEAD)
}

register config_custom
case_config_custom() {
  custom_fixture
  FILE=specs/a.md
  change 1 "成员改架构的行" "${SPEC_TEXT/缓存放在边缘层〔ARCH〕/缓存放在源站〔M〕}"
  expect_out "删改了「Arch Lead（〔ARCH〕）」所定的内容，这处改动只有「成员（〔M〕）」的出处"
  expect_out "可用的代号：〔D〕Director、〔ARCH〕Arch Lead、〔设计〕设计师、〔M〕成员"
  change 0 "标〔arch〕" "${SPEC_TEXT/缓存放在边缘层〔ARCH〕/缓存放在源站〔arch〕}"
  change 1 "默认代号不认" "${SPEC_TEXT/缓存放在边缘层〔ARCH〕/缓存放在源站〔PM〕}"
  change 0 "Decided-By 声明" "${SPEC_TEXT/- 缓存放在边缘层〔ARCH〕$'\n'/}" "docs: remove" "Decided-By: ARCH"
  change 0 "声明写角色名" "${SPEC_TEXT/- 缓存放在边缘层〔ARCH〕$'\n'/}" "docs: remove" "decided-by: arch lead"
  change 1 "默认 trailer 不认" "${SPEC_TEXT/- 缓存放在边缘层〔ARCH〕$'\n'/}" "docs: remove" "决策来源: ARCH"
  FILE=STYLE.md
  change 1 "样式组只列设计师与成员" "${STYLE_TEXT/圆角 8px〔设计〕/圆角 4px〔D〕}"
  expect_out "删改了「设计师（〔设计〕）」所定的内容"
  change 0 "〔D〕在样式组按最低一级" "${STYLE_TEXT/按钮不用阴影〔D〕/按钮加阴影〔M〕}"
  git -C "$P" reset -q --hard "$BASE"
  put "$P/docs/product/x.md" '- 没标'
  put "$P/specs/sub/b.md" '- 没标'
  commit_as "$P" "$ME" "docs: paths"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "受管范围来自配置"
  expect_out "specs/sub/b.md: $UNMARKED"
  expect_not_out "docs/product/x.md"
}

# ---------------------------------------------------------------------------
# 报错文案

register msg_pass_silent
case_msg_pass_silent() {
  fixture
  change 0 "合规" "${BASE_TEXT/"$PM"/$PM_OK}"
  expect_eq "$OUT" "" "放行时不输出"
}

register msg_header_and_hints
case_msg_header_and_hints() {
  fixture
  change 1 "两类问题" "${BASE_TEXT/"$PM"/$PM_BAD}"
  expect_out "$(git -C "$P" log -1 --format='%h tester <tester@example.invalid> docs: change')"
  expect_out "团队角色闸门：2 处问题。$SUMMARY_TAIL"
  expect_out "在新写的行里（一般在行末，表格写在最后一格里）标上出处代号「〔X〕」"
  expect_out "删改确由对应的人决定时，新写的行标上他的代号；纯删除时在提交信息里加一行「决策来源: <代号>」。"
}

register check_git_error
case_check_git_error() {
  fixture
  try gate "$P" no-such-rev..HEAD
  expect_rc 2 "范围无效"
  expect_out "团队角色闸门：git 命令失败"
}

# ---------------------------------------------------------------------------
# 提交选择：默认模式、--pre-push

register select_range
case_select_range() {
  fixture
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_OK}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: fix"
  try gate "$P" "$BASE..HEAD"
  expect_blocked "范围里有违规提交，后面修好也照报"
  expect_out "docs: violate"
  expect_not_out "docs: fix"
  try gate "$P" "HEAD~1..HEAD"
  expect_rc 0 "只查修好的提交"
}
register select_default_unpushed
case_select_default_unpushed() {
  fixture
  add_remote
  try gate "$P"
  expect_rc 0 "推送后没有要查的"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  try gate "$P"
  expect_rc 1 "有未推送的违规提交"
  git -C "$P" push -q origin main
  try gate "$P"
  expect_rc 0 "推送后不再查"
}

register select_default_no_remote
case_select_default_no_remote() {
  fixture
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  try gate "$P"
  expect_rc 1 "没有远端时查全部提交"
}

register select_prepush_remote_sha
case_select_prepush_remote_sha() {
  local violating clean
  fixture
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  violating=$(sha "$P" HEAD)
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" '- 新决策〔DEV〕' >"$P/$DOC"
  commit_as "$P" "$ME" "docs: clean"
  clean=$(sha "$P" HEAD)
  try with_input "$(prepush_line "$clean" "$BASE")" gate "$P" --pre-push origin url
  expect_blocked "远端在 BASE：两个提交都查"
  expect_out "$PM"
  try with_input "$(prepush_line "$clean" "$violating")" gate "$P" --pre-push origin url
  expect_rc 0 "远端已有违规提交：只查之后的"
}

register select_prepush_new_branch
case_select_prepush_new_branch() {
  local violating line
  fixture
  add_remote
  git -C "$P" switch -q -c feature
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  violating=$(sha "$P" HEAD)
  line=$(prepush_line "$violating" "$ZERO_SHA" refs/heads/feature)
  try with_input "$line" gate "$P" --pre-push
  expect_rc 1 "新分支：查不在任何远端上的提交"
  git -C "$P" push -q origin feature:other
  try with_input "$line" gate "$P" --pre-push
  expect_rc 0 "已推到别的远端分支"
}

register select_prepush_unknown_remote_sha
case_select_prepush_unknown_remote_sha() {
  local violating
  fixture
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  violating=$(sha "$P" HEAD)
  try with_input "$(prepush_line "$violating" 1111111111111111111111111111111111111111)" gate "$P" --pre-push
  expect_rc 1 "远端 sha 本地不存在时按新分支处理"
}

register select_prepush_delete_and_empty
case_select_prepush_delete_and_empty() {
  local violating
  fixture
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  violating=$(sha "$P" HEAD)
  try with_input "(delete) $ZERO_SHA refs/heads/x $violating"$'\n' gate "$P" --pre-push
  expect_rc 0 "删除远端分支不查"
  try with_input "" gate "$P" --pre-push
  expect_rc 0 "空输入"
}

register select_prepush_multi_ref
case_select_prepush_multi_ref() {
  local violating input ok
  fixture
  git -C "$P" branch clean-ref
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  violating=$(sha "$P" HEAD)
  input=$(prepush_line "$BASE" "$BASE" refs/heads/clean-ref)$'\n'$(prepush_line "$violating" "$BASE")
  try with_input "$input" gate "$P" --pre-push
  expect_rc 1 "一次推送多个 ref，任一有违规"
  git -C "$P" reset -q --hard "$BASE"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_OK}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: ok"
  ok=$(sha "$P" HEAD)
  try with_input "$(prepush_line "$ok" "$BASE")" gate "$P" --pre-push
  expect_rc 0 "带足够标注的提交"
}

register select_prepush_merged_published
case_select_prepush_merged_published() {
  # 远端分支已存在时，已在任一远端上的提交（merge 进来的目标分支上的）不由本次推送负责
  local remote_feature merged own
  fixture
  add_remote
  git -C "$P" switch -q -c feature
  put "$P/feature.txt" f
  commit_as "$P" "$ME" "feat: feature"
  git -C "$P" push -q origin feature
  remote_feature=$(sha "$P" HEAD)
  git -C "$P" switch -q main
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate on main"
  git -C "$P" push -q origin main
  git -C "$P" switch -q feature
  git -C "$P" merge -q --no-edit main
  put "$P/feature.txt" g
  commit_as "$P" "$ME" "feat: more"
  merged=$(sha "$P" HEAD)
  try with_input "$(prepush_line "$merged" "$remote_feature" refs/heads/feature)" gate "$P" --pre-push
  expect_rc 0 "merge 进来的已发布违规提交不拦"
  local t=${BASE_TEXT/"$PM"/$PM_BAD}
  printf '%s\n' "${t/"$LEADER"/- 老板决策：默认四列}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate leader line on feature"
  own=$(sha "$P" HEAD)
  try with_input "$(prepush_line "$own" "$remote_feature" refs/heads/feature)" gate "$P" --pre-push
  expect_rc 1 "本分支自己新增的违规提交"
  expect_out "violate leader line on feature"
  expect_not_out "violate on main"
}

register select_prepush_other_remote_branch
case_select_prepush_other_remote_branch() {
  local remote_feature violating line
  fixture
  add_remote
  git -C "$P" switch -q -c feature
  put "$P/feature.txt" f
  commit_as "$P" "$ME" "feat: feature"
  git -C "$P" push -q origin feature
  remote_feature=$(sha "$P" HEAD)
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  violating=$(sha "$P" HEAD)
  line=$(prepush_line "$violating" "$remote_feature" refs/heads/feature)
  try with_input "$line" gate "$P" --pre-push
  expect_rc 1 "未推送的违规提交"
  git -C "$P" push -q origin feature:other
  try with_input "$line" gate "$P" --pre-push
  expect_rc 0 "已推到别的远端分支"
}


register block_prepush_base_remote_tip
case_block_prepush_base_remote_tip() {
  # 远端已有这个分支：基点是它的远端 sha，不沿第一父链走到装闸门之前
  local p0
  P=$CASE_DIR/repo
  git -C "$CASE_DIR" init -q -b main repo
  put "$P/README.md" x
  commit_as "$P" "$PM_MAIL" "init"
  p0=$(sha "$P" HEAD)
  install_roles "$P"
  mkdir -p "$P/$(dirname "$DOC")"
  team_doc >"$P/$TEAM"
  printf '%s\n' "$BASE_TEXT" >"$P/$DOC"
  commit_as "$P" "$PM_MAIL" "docs: gate and board"
  BASE=$(sha "$P" HEAD)
  git -C "$P" switch -q -c b "$p0"
  git -C "$P" merge -q --no-ff --no-verify -m "merge main" main
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: edit on old branch"
  try with_input "$(prepush_line "$(sha "$P" HEAD)" "$BASE")" gate "$P" --pre-push
  expect_blocked "从装闸门之前的分支推到 main"
}

register allow_show_signature_config
case_allow_show_signature_config() {
  # log.showSignature=true 时签名验证的输出不能混进提交信息
  local key=$CASE_DIR/key
  command -v ssh-keygen >/dev/null 2>&1 || { echo "SKIP: 没有 ssh-keygen"; return 0; }
  fixture
  ssh-keygen -q -t ed25519 -N '' -f "$key" >/dev/null
  printf '%s %s\n' "$ME" "$(cat "$key.pub")" >"$CASE_DIR/allowed"
  git -C "$P" config gpg.format ssh
  git -C "$P" config user.signingkey "$key"
  git -C "$P" config gpg.ssh.allowedSignersFile "$CASE_DIR/allowed"
  git -C "$P" config commit.gpgSign true
  git -C "$P" config log.showSignature true
  printf '%s\n' "${BASE_TEXT/"$PM"$'\n'/}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: signed removal" "$PM_TRAILER"
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "签名提交的来源声明照认"
}

# ---------------------------------------------------------------------------
# --check-config

check_config() { run_at "$P" python3 -I "$GATE" --check-config; }

register check_config_lists_roles
case_check_config_lists_roles() {
  fixture
  put "$P/$TEAM" '| 角色 | 成员（git 邮箱） | 职责范围 |' '|------|------------------|----------|' \
    '| 产品经理 | `PM@Example.test` | x |' \
    '| 项目开发 leader | `lead@example.test`、`lead.alt@example.test`（同一人） | x |' \
    '| KDS 开发担当 | `dev3@example.test` | x |' \
    '| 产品经理兼 Leader | `both@example.test` | x |' \
    '' '备注：`prose@example.test` 只出现在正文里，不是成员。'
  try check_config
  expect_rc 0 "--check-config"
  expect_out $'pm@example.test\t产品经理\t〔PM〕'
  expect_out $'lead.alt@example.test\t项目 leader\t〔TL〕'
  expect_out $'dev3@example.test\t开发担当\t〔DEV〕'
  expect_out $'both@example.test\t产品经理\t〔PM〕'
  expect_not_out "prose@example.test"
}

register check_config_missing_path_warns
case_check_config_missing_path_warns() {
  fixture
  config_tweak "d['documents'][1]['paths'].append('docs/rules.md')"
  try check_config
  expect_rc 0 "路径不存在不算错"
  expect_out "注意：.githooks/team-roles.json 里的 docs/rules.md 在工作树里不存在"
  expect_not_out "docs/standards/ 在工作树里不存在"
}

register check_config_errors
case_check_config_errors() {
  local orig
  fixture
  orig=$(cat "$P/.githooks/team-roles.json")
  reset_config() { printf '%s\n' "$orig" >"$P/.githooks/team-roles.json"; }
  bad_config() { # bad_config <说明> <期望片段>
    try check_config
    expect_rc 1 "$1"
    expect_out "团队角色闸门：" "$1"
    expect_out "$2" "$1"
    reset_config
  }
  try check_config
  expect_rc 0 "默认配置"
  rm "$P/.githooks/team-roles.json"
  bad_config "没有配置" "读不到 .githooks/team-roles.json"
  printf '{ broken\n' >"$P/.githooks/team-roles.json"
  bad_config "不是 JSON" "有误：不是合法的 JSON"
  printf '[]\n' >"$P/.githooks/team-roles.json"
  bad_config "顶层不是对象" "顶层不是对象"
  config_tweak 'd.pop("trailer")'
  bad_config "缺字段" "缺少字段 trailer"
  config_tweak 'd["roster"]=""'
  bad_config "roster 空" "roster 不是非空字符串"
  config_tweak 'd["trailer"]=""'
  bad_config "trailer 空" "trailer 不是非空字符串"
  config_tweak 'd["roles"]=d["roles"][:1]; d["documents"]=[{"paths":["docs/"],"roles":[d["roles"][0]["code"]]}]'
  bad_config "只有一个角色" "roles 至少要有两个角色"
  config_tweak 'd["roles"][1]["name"]=""'
  bad_config "角色名空" "roles 里每项要有非空的 name"
  config_tweak 'd["roles"][1].pop("code")'
  bad_config "缺代号" "code 要是不含空白与〔〕的非空字符串"
  config_tweak 'd["roles"][1]["code"]="T L"'
  bad_config "代号带空白" "code 要是不含空白与〔〕的非空字符串"
  config_tweak 'd["roles"][1]["code"]="pm"'
  bad_config "代号重复（不分大小写）" "代号 pm 重复"
  config_tweak 'd["roles"][1]["match"]="leader"'
  bad_config "match 不是列表" "match 不是非空字符串列表"
  config_tweak 'd["roles"].append(dict(d["roles"][0]))'
  bad_config "角色重复" "角色 产品经理 重复"
  config_tweak 'd["documents"]=[]'
  bad_config "documents 空" "documents 不能为空"
  config_tweak 'd["documents"][0]["paths"]=[]'
  bad_config "paths 空" "documents 里每项要有非空的 paths"
  config_tweak 'd["documents"][0]["roles"]=[]'
  bad_config "组 roles 空" "documents 里每项要有非空的 roles"
  config_tweak 'd["documents"][0]["roles"].append("ARCH")'
  bad_config "组里的代号不在 roles 里" "documents 里的代号 ARCH 不是 roles 里的代号"
  config_tweak 'd["documents"][0]["roles"][0]="产品经理"'
  bad_config "组里写角色名" "documents 里的代号 产品经理 不是 roles 里的代号"
  config_tweak 'd["documents"][0]["roles"].reverse()'
  bad_config "组里的角色顺序反了" "要按 roles 的顺序从高到低、不重复"
  config_tweak 'd["documents"][0]["paths"]=["docs/product"]'
  bad_config "目录没以 / 结尾" "目录要以 / 结尾"
  rm "$P/$TEAM"
  bad_config "名单文档不存在" "读不到名单 $TEAM"
  put "$P/$TEAM" '# 团队' '' '只在正文里写 `x@example.test`'
  bad_config "名单里没有表格行" "名单 $TEAM 里没有一行带反引号邮箱的表格行"
}

# ---------------------------------------------------------------------------
# --mark-existing：按 git blame 的作者给已有内容补代号

register mark_existing_by_blame
case_mark_existing_by_blame() {
  local before
  P=$CASE_DIR/repo
  git -C "$CASE_DIR" init -q -b main repo
  install_roles "$P"
  mkdir -p "$P/$(dirname "$DOC")"
  team_doc >"$P/$TEAM"
  put "$P/$DOC" '# 看板'
  put "$P/$CODE_DOC" '# 规范'
  commit_as "$P" "$ME" "docs: base"
  put "$P/$DOC" '# 看板' '- 经理定的' '| 列 | 说明 |' '|---|---|' '| A | 经理的格 |'
  put "$P/$CODE_DOC" '# 规范' '- 经理写的规范'
  commit_as "$P" "$PM_MAIL" "docs: pm"
  put "$P/$DOC" '# 看板' '- 经理定的' '| 列 | 说明 |' '|---|---|' '| A | 经理的格 |' '- 老板定的' '- 已标的〔DEV〕' \
    '```' '- 代码块里' '```' '## 老板的标题'
  put "$P/$CODE_DOC" '# 规范' '- 经理写的规范' '- 老板定的规范  '
  commit_as "$P" "$LEAD_MAIL" "docs: lead"
  put "$P/$DOC" '# 看板' '- 经理定的' '| 列 | 说明 |' '|---|---|' '| A | 经理的格 |' '- 老板定的' '- 已标的〔DEV〕' \
    '```' '- 代码块里' '```' '## 老板的标题' '- 担当写的'
  commit_as "$P" "$ME" "docs: dev"
  printf '%s\n' '- 外人写的' >>"$P/$DOC"
  commit_as "$P" "$NOBODY_MAIL" "docs: stranger"
  printf '%s\n' "$(cat "$P/$DOC")" '- 还没提交的' >"$P/$DOC"
  printf 'pm <%s> <%s>\n' "$ME" "$PM_MAIL" >"$P/.mailmap"
  try gate "$P" --mark-existing
  expect_rc 0 "补代号"
  expect_out $'docs/product/kds/board.md\t3'
  expect_out $'docs/standards/coding.md\t1'
  expect_eq "$(cat "$P/$DOC")" "$(printf '%s\n' '# 看板' '- 经理定的〔PM〕' '| 列 | 说明 |' '|---|---|' '| A | 经理的格〔PM〕 |' '- 老板定的〔TL〕' \
    '- 已标的〔DEV〕' '```' '- 代码块里' '```' '## 老板的标题' '- 担当写的' '- 外人写的' '- 还没提交的')" "看板补上的代号"
  expect_eq "$(cat "$P/$CODE_DOC")" "$(printf '%s\n' '# 规范' '- 经理写的规范' '- 老板定的规范〔TL〕  ')" "规范组里产品经理按最低一级、不补"
  before=$(cat "$P/$DOC")
  try gate "$P" --mark-existing
  expect_rc 0 "再跑一次"
  expect_eq "$OUT" "" "已补过的不再补"
  expect_eq "$(cat "$P/$DOC")" "$before" "内容不变"
}

# ---------------------------------------------------------------------------
# --pre-commit：给暂存区里新写的行补提交者的代号（直接调闸门）

precommit() { # precommit <作者邮箱>：在仓库根以该作者执行 --pre-commit
  run_at "$P" env GIT_AUTHOR_EMAIL="$1" python3 -I "$GATE" --pre-commit
}

pushed_fixture() { # 夹具推到远端，暂存区的改动才有已发布的基点
  fixture
  add_remote
}

register precommit_marks_author_code
case_precommit_marks_author_code() {
  pushed_fixture
  printf '%s\n' "$BASE_TEXT" '## 新的一节' '- 新加的' '| 列 | 说明 |' '|---|---|' '| A | 甲 |' '```' 'code' '```' \
    '- 硬换行  ' '- 已标的〔DEV〕' >"$P/$DOC"
  git -C "$P" add -A
  try precommit "$PM_MAIL"
  expect_rc 0 "补代号"
  expect_out "docs/product/kds/board.md 里 3 行新写的内容补上了出处代号〔PM〕"
  expect_eq "$(git -C "$P" show ":$DOC")" "$(printf '%s\n' "$BASE_TEXT" '## 新的一节' '- 新加的〔PM〕' '| 列 | 说明 |' '|---|---|' \
    '| A | 甲〔PM〕 |' '```' 'code' '```' '- 硬换行〔PM〕  ' '- 已标的〔DEV〕')" "暂存区"
  expect_eq "$(cat "$P/$DOC")" "$(git -C "$P" show ":$DOC")" "工作树一并改"
  try precommit "$PM_MAIL"
  expect_rc 0 "再跑一次"
  expect_eq "$OUT" "" "没有要补的"
}

register precommit_kept_lines_untouched
case_precommit_kept_lines_untouched() {
  # 移动、改缩进的行不是新写的，不补代号
  pushed_fixture
  printf '%s\n' '# 看板' "  $PLAIN" "$DEV" "$PM" "$LEADER" >"$P/$DOC"
  git -C "$P" add -A
  try precommit "$PM_MAIL"
  expect_rc 0 "只有挪动"
  expect_eq "$OUT" "" "没有要补的"
  expect_eq "$(git -C "$P" show ":$DOC")" "$(cat "$P/$DOC")" "暂存区不变"
}

register precommit_author_not_in_roster
case_precommit_author_not_in_roster() {
  pushed_fixture
  printf '%s\n' "$BASE_TEXT" '- 新加的' >"$P/$DOC"
  git -C "$P" add -A
  try precommit "$NOBODY_MAIL"
  expect_rc 0 "不拦，留给 commit-msg"
  expect_out "$NOBODY_MAIL 不在 $TEAM 的名单上，没法自动补出处代号"
  expect_eq "$(git -C "$P" show ":$DOC")" "$(cat "$P/$DOC")" "没改"
  team_doc "| 产品经理 | \`$NOBODY_MAIL\` | 新人 |" >"$P/$TEAM"
  git -C "$P" add -A
  try precommit "$NOBODY_MAIL"
  expect_out "补上了出处代号〔PM〕"
}

register precommit_unstaged_changes
case_precommit_unstaged_changes() {
  pushed_fixture
  printf '%s\n' "$BASE_TEXT" '- 新加的' >"$P/$DOC"
  git -C "$P" add -A
  printf '%s\n' "$BASE_TEXT" '- 新加的' '- 还没暂存的' >"$P/$DOC"
  try precommit "$ME"
  expect_out "$DOC 还有没暂存的改动，没法自动补出处代号"
  expect_eq "$(git -C "$P" show ":$DOC")" "$(printf '%s\n' "$BASE_TEXT" '- 新加的')" "暂存区不变"
  expect_eq "$(tail -n 1 "$P/$DOC")" '- 还没暂存的' "工作树不变"
}

register precommit_non_markdown_untouched
case_precommit_non_markdown_untouched() {
  # 受管目录下只认 Markdown，含 NUL 的不当文档看：补代号不写坏它们，推送前也不拦
  local base
  pushed_fixture
  base=$(sha "$P" HEAD)
  printf '\211PNG\r\n\032\n\0\0图像\n- 行\n' >"$P/docs/product/img.png"
  printf '{\n  "a": "值"\n}\n' >"$P/docs/product/data.json"
  printf '# 二进制\n\0\0\n- 行\n' >"$P/docs/product/blob.md"
  git -C "$P" add -A
  try precommit "$ME"
  expect_rc 0 "补代号"
  expect_eq "$OUT" "" "没有要补的"
  expect_eq "$(git -C "$P" diff --name-only)" "" "工作树与暂存区一致"
  printf '{\n  "a": "值"\n}\n' | cmp -s - "$P/docs/product/data.json" || fail "data.json 被改写"
  commit_as "$P" "$ME" "docs: assets"
  try gate "$P" "$base..HEAD"
  expect_rc 0 "推送前不拦"
}

register precommit_crlf
case_precommit_crlf() {
  # CRLF 行的代号标在 \r 之前，表格行仍标在最后一格里
  pushed_fixture
  { printf '%s\n' "$BASE_TEXT"; printf -- '- 新加的\r\n| 列 | 说明 |\r\n|---|---|\r\n| A | 甲 |\r\n'; } >"$P/$DOC"
  git -C "$P" add -A
  try precommit "$ME"
  expect_out "2 行新写的内容补上了出处代号〔DEV〕"
  expect_eq "$(git -C "$P" show ":$DOC" | tail -n 4 | od -c | tr -s ' ' | tr -d '\n')" \
    "$(printf -- '- 新加的〔DEV〕\r\n| 列 | 说明 |\r\n|---|---|\r\n| A | 甲〔DEV〕 |\r\n' | od -c | tr -s ' ' | tr -d '\n')" "暂存区"
}

register precommit_autocrlf
case_precommit_autocrlf() {
  # core.autocrlf 把工作树换成 CRLF 时，按 git 换算后的内容比对，补完写回的工作树仍是 CRLF
  pushed_fixture
  git -C "$P" config core.autocrlf true
  printf '%s\n' "$BASE_TEXT" '- 新加的' | sed 's/$/\r/' >"$P/$DOC"
  git -C "$P" add -A
  try precommit "$ME"
  expect_out "1 行新写的内容补上了出处代号〔DEV〕"
  expect_eq "$(git -C "$P" show ":$DOC" | tail -n 1)" '- 新加的〔DEV〕' "暂存区"
  expect_eq "$(tail -n 1 "$P/$DOC")" "$(printf -- '- 新加的〔DEV〕\r')" "工作树仍是 CRLF"
  expect_eq "$(git -C "$P" diff --name-only)" "" "工作树与暂存区一致"
}

register precommit_skips_merge
case_precommit_skips_merge() {
  pushed_fixture
  printf '%s\n' "$BASE_TEXT" '- 新加的' >"$P/$DOC"
  git -C "$P" add -A
  git -C "$P" rev-parse HEAD >"$P/.git/MERGE_HEAD"
  try precommit "$ME"
  expect_eq "$OUT" "" "正在 merge 时不补"
  rm "$P/.git/MERGE_HEAD"
  try precommit "$ME"
  expect_out "补上了出处代号〔DEV〕"
}
# ---------------------------------------------------------------------------
# 安装脚本与 hook 入口

HOOKS=

# 装了闸门文件（已提交）的仓库，未执行安装脚本。
wired_fixture() {
  fixture
  HOOKS=$P/.git/hooks
}

install_roles_hook() { run_at "${1:-$P}" sh .githooks/team-roles-install.sh; }

expect_roles_installed() {
  [ -x "$HOOKS/pre-push" ] || fail "pre-push 没装上或不可执行"
  grep -q '^# githooks dispatcher entry' "$HOOKS/pre-push" || fail "pre-push 不是分派入口"
  [ -f "$HOOKS/pre-push.d/team-roles" ] || fail "pre-push.d/team-roles 没装上"
  cmp -s "$HOOKS/pre-push.d/team-roles" "$ROLES_SRC/githooks/team-roles-hook.sh" || fail "pre-push.d/team-roles 与 team-roles-hook.sh 不同"
  [ -x "$HOOKS/commit-msg" ] || fail "commit-msg 没装上或不可执行"
  grep -q '^# githooks dispatcher entry' "$HOOKS/commit-msg" || fail "commit-msg 不是分派入口"
  cmp -s "$HOOKS/commit-msg.d/team-roles" "$ROLES_SRC/githooks/team-roles-hook.sh" || fail "commit-msg.d/team-roles 与 team-roles-hook.sh 不同"
  [ -x "$HOOKS/pre-commit" ] || fail "pre-commit 没装上或不可执行"
  grep -q '^# githooks dispatcher entry' "$HOOKS/pre-commit" || fail "pre-commit 不是分派入口"
  cmp -s "$HOOKS/pre-commit.d/team-roles" "$ROLES_SRC/githooks/team-roles-hook.sh" || fail "pre-commit.d/team-roles 与 team-roles-hook.sh 不同"
}

register install_direct
case_install_direct() {
  wired_fixture
  try install_roles_hook
  expect_rc 0 "直接装"
  expect_out "团队角色闸门已启用"
  expect_not_out "注意："
  expect_roles_installed
  expect_eq "$(git -C "$P" config --get core.hooksPath || true)" "" "不改 core.hooksPath"
}

register install_idempotent
case_install_idempotent() {
  local first entry
  wired_fixture
  try install_roles_hook
  expect_rc 0 "第一次"
  first=$(cat "$HOOKS/pre-push")
  entry=$(cat "$HOOKS/pre-push.d/team-roles")
  echo '# 过期内容' >>"$HOOKS/pre-push.d/team-roles"
  try install_roles_hook
  expect_rc 0 "第二次"
  expect_not_out "注意："
  expect_eq "$(cat "$HOOKS/pre-push")" "$first" "pre-push 不变"
  expect_eq "$(cat "$HOOKS/pre-push.d/team-roles")" "$entry" "入口被更新回模板"
  expect_eq "$(ls "$HOOKS/pre-push.d")" team-roles "pre-push.d 里只有一个入口"
}

register install_creates_hooks_dir
case_install_creates_hooks_dir() {
  wired_fixture
  rm -rf "$HOOKS"
  try install_roles_hook
  expect_rc 0 "hooks 目录不存在"
  expect_not_out "注意："
  expect_roles_installed
}

register install_foreign_prepush
case_install_foreign_prepush() {
  local foreign=$'#!/bin/sh\necho foreign hook'
  wired_fixture
  mkdir -p "$HOOKS"
  printf '%s\n' "$foreign" >"$HOOKS/pre-push"
  try install_roles_hook
  expect_rc 0 "已有别人的 pre-push：只提示"
  expect_out "注意："
  expect_out "$HOOKS/pre-push"
  expect_out "sh .githooks/team-roles-hook.sh pre-push"
  expect_out "已启用（commit-msg pre-commit）"
  expect_eq "$(cat "$HOOKS/pre-push")" "$foreign" "原 pre-push 不应被覆盖"
  [ ! -e "$HOOKS/pre-push.d" ] || fail "不应建 pre-push.d"
  [ -f "$HOOKS/commit-msg.d/team-roles" ] || fail "commit-msg 一道照装"
  # 都被占用时不说已启用
  rm -r "$HOOKS/commit-msg" "$HOOKS/commit-msg.d" "$HOOKS/pre-commit" "$HOOKS/pre-commit.d"
  printf '%s\n' "$foreign" >"$HOOKS/commit-msg"
  printf '%s\n' "$foreign" >"$HOOKS/pre-commit"
  try install_roles_hook
  expect_rc 0 "都被占用"
  expect_out "sh .githooks/team-roles-hook.sh commit-msg"
  expect_out "sh .githooks/team-roles-hook.sh pre-commit"
  expect_not_out "已启用"
}

register install_hookspath_config
case_install_hookspath_config() {
  wired_fixture
  mkdir -p "$P/.husky"
  git -C "$P" config core.hooksPath .husky
  try install_roles_hook
  expect_rc 0 "core.hooksPath 在配置文件里：只提示"
  expect_out "注意：core.hooksPath 已设置为 .husky"
  expect_out "sh .githooks/team-roles-hook.sh pre-push"
  [ ! -e "$HOOKS/pre-push" ] && [ ! -e "$HOOKS/pre-push.d" ] || fail "不应写公共 hooks 目录"
  expect_eq "$(ls -A "$P/.husky")" "" "不应往 core.hooksPath 指向的目录写"
  expect_eq "$(git -C "$P" config core.hooksPath)" .husky "不改 core.hooksPath"
}

register install_injected_hookspath
case_install_injected_hookspath() {
  local injected
  wired_fixture
  injected=$CASE_DIR/injected
  mkdir -p "$injected"
  try run_at "$P" env GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0="$injected" \
    sh .githooks/team-roles-install.sh
  expect_rc 0 "GIT_CONFIG_COUNT 注入"
  expect_not_out "注意："
  expect_roles_installed
  expect_eq "$(ls -A "$injected")" "" "注入的目录不应被写"
  rm -rf "$HOOKS/pre-push" "$HOOKS/pre-push.d"
  try run_at "$P" env GIT_CONFIG_PARAMETERS="'core.hooksPath'='$injected'" sh .githooks/team-roles-install.sh
  expect_rc 0 "GIT_CONFIG_PARAMETERS 注入"
  expect_not_out "注意："
  expect_roles_installed
  expect_eq "$(ls -A "$injected")" "" "注入的目录不应被写"
}

register install_not_a_repo
case_install_not_a_repo() {
  local plain=$CASE_DIR/plain
  mkdir -p "$plain"
  cp "$ROLES_SRC/githooks/team-roles-install.sh" "$plain/"
  try run_at "$plain" sh team-roles-install.sh
  expect_rc 0 "不在 git 仓库里"
  expect_eq "$OUT" "" "静默退出"
  expect_eq "$(ls -A "$plain")" team-roles-install.sh "不写任何文件"
}

register install_no_git
case_install_no_git() {
  local bin=$CASE_DIR/empty-bin
  wired_fixture
  mkdir -p "$bin"
  try run_at "$P" env PATH="$bin" /bin/sh .githooks/team-roles-install.sh
  expect_rc 0 "没有 git"
  expect_eq "$OUT" "" "静默退出"
  [ ! -e "$HOOKS/pre-push" ] || fail "不应写 pre-push"
}

register install_from_subdir
case_install_from_subdir() {
  wired_fixture
  mkdir -p "$P/a/b"
  try run_at "$P/a/b" sh ../../.githooks/team-roles-install.sh
  expect_rc 0 "从子目录执行"
  expect_roles_installed
}

register install_linked_worktree
case_install_linked_worktree() {
  local tree
  wired_fixture
  tree=$CASE_DIR/tree
  git -C "$P" worktree add -q -b other "$tree"
  try install_roles_hook "$tree"
  expect_rc 0 "在 linked worktree 里执行"
  expect_roles_installed
}

# 两个闸门都装：仓库里同时有回退闸门与团队角色闸门的文件（都已提交）。
both_fixture() {
  wired_fixture
  cp -p "$REVERT_SRC/"* "$P/.githooks/"
  put "$P/.githooks/branches" main
  commit_as "$P" "$ME" "chore: add revert gate"
  BASE=$(sha "$P" HEAD)
}

expect_both_installed() {
  expect_roles_installed
  [ -x "$HOOKS/reference-transaction" ] || fail "reference-transaction 没装上"
  [ -f "$HOOKS/pre-push.d/revert-gate" ] || fail "pre-push.d/revert-gate 没装上"
  grep -q '^# revert-gate hook entry' "$HOOKS/pre-push.d/revert-gate" || fail "pre-push.d/revert-gate 不是回退闸门入口"
  expect_eq "$(ls "$HOOKS/pre-push.d" | tr '\n' ' ')" "revert-gate team-roles " "pre-push.d 的入口"
}

register install_with_revert_gate_roles_first
case_install_with_revert_gate_roles_first() {
  both_fixture
  try install_roles_hook
  expect_rc 0 "先装团队角色闸门"
  try run_at "$P" sh .githooks/install.sh
  expect_rc 0 "再装回退闸门"
  expect_both_installed
}

register install_with_revert_gate_revert_first
case_install_with_revert_gate_revert_first() {
  both_fixture
  try run_at "$P" sh .githooks/install.sh
  expect_rc 0 "先装回退闸门"
  try install_roles_hook
  expect_rc 0 "再装团队角色闸门"
  expect_not_out "注意："
  expect_both_installed
}

register install_migrates_revert_entry
case_install_migrates_revert_entry() {
  # pre-push 原来是回退闸门直接装的入口（旧布局）：挪进 pre-push.d/revert-gate，不丢
  wired_fixture
  mkdir -p "$HOOKS"
  cp "$REVERT_SRC/hook.sh" "$HOOKS/pre-push"
  echo '# 旧版入口' >>"$HOOKS/pre-push"
  chmod +x "$HOOKS/pre-push"
  try install_roles_hook
  expect_rc 0 "旧布局上装团队角色闸门"
  expect_not_out "注意："
  expect_roles_installed
  [ -f "$HOOKS/pre-push.d/revert-gate" ] || fail "原入口没挪进 pre-push.d/revert-gate"
  expect_eq "$(tail -n 1 "$HOOKS/pre-push.d/revert-gate")" '# 旧版入口' "挪过去的是原来那份"
}

# 两个假的闸门入口：把参数与 stdin 记进用例目录，退出码由同名文件决定。
fake_entries() {
  local n
  mkdir -p "$HOOKS/pre-push.d"
  rm -f "$HOOKS/pre-push.d/"*
  for n in a-first z-second; do
    cat >"$HOOKS/pre-push.d/$n" <<EOF
#!/bin/sh
{ printf 'args:%s\n' "\$*"; cat; } >"$CASE_DIR/$n.log"
exit \$(cat "$CASE_DIR/$n.rc" 2>/dev/null || echo 0)
EOF
  done
}

register hook_dispatch_calls_all
case_hook_dispatch_calls_all() {
  local input want_log
  wired_fixture
  try install_roles_hook
  expect_rc 0 "安装"
  fake_entries
  input="refs/heads/main 1111 refs/heads/main 2222"$'\n'"refs/heads/x 3333 refs/heads/x 4444"
  want_log="args:pre-push origin url"$'\n'"$input"
  try with_input "$input"$'\n' run_at "$P" sh .git/hooks/pre-push origin url
  expect_rc 0 "两个入口都放行"
  expect_eq "$(cat "$CASE_DIR/a-first.log")" "$want_log" "第一个入口收到的参数与 stdin"
  expect_eq "$(cat "$CASE_DIR/z-second.log")" "$want_log" "第二个入口收到的参数与 stdin"
  rm -f "$CASE_DIR/"*.log
  echo 1 >"$CASE_DIR/a-first.rc"
  try with_input "$input"$'\n' run_at "$P" sh .git/hooks/pre-push origin url
  expect_rc 1 "第一个入口拒绝"
  [ -f "$CASE_DIR/z-second.log" ] || fail "第一个拒绝后第二个也要调用"
  rm -f "$CASE_DIR/"*.log "$CASE_DIR/a-first.rc"
  echo 1 >"$CASE_DIR/z-second.rc"
  try with_input "$input"$'\n' run_at "$P" sh .git/hooks/pre-push origin url
  expect_rc 1 "第二个入口拒绝"
  rm -f "$CASE_DIR/z-second.rc"
  try with_input "" run_at "$P" sh .git/hooks/pre-push origin url
  expect_rc 0 "空 stdin"
  expect_eq "$(cat "$CASE_DIR/a-first.log")" "args:pre-push origin url" "空 stdin 时入口收到空输入"
}

register hook_runs_pushed_script
case_hook_runs_pushed_script() {
  # 闸门取自被推的提交，与当前签出了什么无关：工作树里没有 .githooks/ 也照查
  wired_fixture
  try install_roles_hook
  expect_rc 0 "安装"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  rm -r "$P/.githooks"
  try with_input "$(prepush_line "$(sha "$P" HEAD)" "$BASE")" run_at "$P" sh .git/hooks/pre-push origin url
  expect_rc 1 "工作树里没有闸门脚本"
  expect_out "docs: violate"
}


# 用户照常提交（经提交时那两道）：commit_hooked <仓库> <邮箱> <提交信息>...
commit_hooked() {
  local d=$1 mail=$2 m=() x
  shift 2
  for x in "$@"; do m+=(-m "$x"); done
  git -C "$d" add -A
  GIT_AUTHOR_EMAIL=$mail GIT_COMMITTER_EMAIL=$mail git -C "$d" commit -q "${m[@]}"
}

# 接上远端并装好入口，用真实的 git commit / push 触发。
push_fixture() {
  wired_fixture
  add_remote
  try install_roles_hook
  expect_rc 0 "安装"
}

register hook_commit_marks_and_passes
case_hook_commit_marks_and_passes() {
  # 新写的行自动补上提交者的代号，符合要求就直接提交
  push_fixture
  printf '%s\n' "$BASE_TEXT" '- 担当新加的' >"$P/$DOC"
  try commit_hooked "$P" "$ME" "docs: add"
  expect_rc 0 "自动补代号后放行"
  expect_eq "$(git -C "$P" show HEAD:"$DOC" | tail -n 1)" '- 担当新加的〔DEV〕' "提交里补上了代号"
  expect_eq "$(tail -n 1 "$P/$DOC")" '- 担当新加的〔DEV〕' "工作树一并改"
  expect_eq "$(git -C "$P" status --porcelain)" "" "没有遗留的改动"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  try commit_hooked "$P" "$PM_MAIL" "docs: pm edits own line"
  expect_rc 0 "产品经理改自己的行"
  expect_eq "$(git -C "$P" show HEAD:"$DOC" | sed -n 3p)" "$PM_OK" "补的是〔PM〕"
}

register hook_commit_blocked
case_hook_commit_blocked() {
  local head
  push_fixture
  head=$(sha "$P" HEAD)
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  try commit_hooked "$P" "$ME" "docs: violate"
  expect_blocked "担当改产品经理的行：自动补的是〔DEV〕"
  expect_out "补上了出处代号〔DEV〕"
  expect_out "待提交的改动（作者 ${ME}）"
  expect_out "删改了「产品经理（〔PM〕）」所定的内容"
  expect_out "改好暂存的改动或提交信息后重新提交"
  expect_eq "$(sha "$P" HEAD)" "$head" "没有生成提交"
  try commit_hooked "$P" "$ME" "docs: violate" "# $PM_TRAILER"
  expect_blocked "注释行里的声明不算"
  try commit_hooked "$P" "$ME" "docs: decided by pm" "$PM_TRAILER"
  expect_rc 0 "声明了来源就放行"
  expect_eq "$(git -C "$P" log -1 --format=%s)" "docs: decided by pm" "提交生成了"
}

register hook_commit_author_option
case_hook_commit_author_option() {
  # 补代号与判定都按 --author 给的作者
  push_fixture
  printf '%s\n' "$BASE_TEXT" '- 新加的一行' >"$P/$DOC"
  git -C "$P" add -A
  try git -C "$P" commit -q -m "docs: add" --author="Stranger <$NOBODY_MAIL>"
  expect_blocked "--author 给的作者不在名单上"
  expect_out "$NOBODY_MAIL 不在 $TEAM 的名单上"
  expect_out "$UNMARKED"
  try git -C "$P" commit -q -m "docs: add" --author="PM <$PM_MAIL>"
  expect_rc 0 "名单上的作者"
  expect_eq "$(git -C "$P" show HEAD:"$DOC" | tail -n 1)" '- 新加的一行〔PM〕' "按 --author 的角色补"
}

register hook_commit_all_flag
case_hook_commit_all_flag() {
  # git commit -a 用的临时暂存区也能补上
  push_fixture
  printf '%s\n' "$BASE_TEXT" '- 新加的' >"$P/$DOC"
  try git -C "$P" commit -q -a -m "docs: add"
  expect_rc 0 "commit -a"
  expect_eq "$(git -C "$P" show HEAD:"$DOC" | tail -n 1)" '- 新加的〔DEV〕' "提交里补上了代号"
}

register hook_commit_only_paths
case_hook_commit_only_paths() {
  # git commit <路径> 用临时暂存区，补了也到不了真正的暂存区：不补，提示先 git add
  push_fixture
  printf '%s\n' "$BASE_TEXT" '- 新加的' >"$P/$DOC"
  try git -C "$P" commit -q -m "docs: add" -- "$DOC"
  expect_rc 1 "没补上代号，被拦下"
  expect_out "git commit <路径> 提交时没法自动补出处代号"
  expect_eq "$(tail -n 1 "$P/$DOC")" '- 新加的' "工作树不变"
  git -C "$P" add -A
  try git -C "$P" commit -q -m "docs: add"
  expect_rc 0 "git add 后补上并放行"
}

register hook_commit_unpublished_skips
case_hook_commit_unpublished_skips() {
  # 还没有已发布的历史（没推过）时提交时不补也不查，与推送前那一道一致
  wired_fixture
  try install_roles_hook
  expect_rc 0 "安装"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  try commit_hooked "$P" "$ME" "docs: violate"
  expect_rc 0 "没有已发布的历史"
  expect_eq "$(git -C "$P" show HEAD:"$DOC" | sed -n 3p)" "$PM_BAD" "没补代号"
}

register hook_commit_gate_changed_in_index
case_hook_commit_gate_changed_in_index() {
  # 暂存区里把闸门换成空壳：执行的是基点上的那份
  push_fixture
  printf 'import sys\nsys.exit(0)\n' >"$P/.githooks/team-roles-gate.py"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  try commit_hooked "$P" "$ME" "docs: violate with stub"
  expect_blocked "暂存区里换成空壳"
}

register hook_commit_merge_skipped
case_hook_commit_merge_skipped() {
  # 正在提交的 merge 提交时不补不查，留给推送前那一道
  push_fixture
  git -C "$P" switch -q -c side
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: side violate"
  git -C "$P" switch -q main
  put "$P/other.txt" x
  commit_as "$P" "$ME" "chore: other"
  try git -C "$P" merge -q --no-ff -m "merge side" side
  expect_rc 0 "merge 提交时不查"
}

register edge_hook_commit_amend_own_line
case_edge_hook_commit_amend_own_line() {
  # 已知边界：--amend 时被改写的提交里新写的行被当成已有内容比，提交时误拦；推送前那一道按整个提交判、放行
  push_fixture
  printf '%s\n' "$BASE_TEXT" '- 新规则〔PM〕' >"$P/$DOC"
  try commit_hooked "$P" "$ME" "docs: add pm rule"
  expect_rc 0 "带代号新写"
  printf '%s\n' "$BASE_TEXT" '- 新规则改' >"$P/$DOC"
  git -C "$P" add -A
  try git -C "$P" commit -q --amend --no-edit
  expect_blocked "amend 改自己新写的行，提交时误拦"
  expect_out "用 --amend 时"
  git -C "$P" commit -q --amend --no-edit --no-verify
  try gate "$P" "$BASE..HEAD"
  expect_rc 0 "推送前那一道放行"
}

register hook_commit_message_encoding
case_hook_commit_message_encoding() {
  # 提交信息按 i18n.commitEncoding 解码
  push_fixture
  git -C "$P" config i18n.commitEncoding gbk
  printf '%s\n' "${BASE_TEXT/"$PM"$'\n'/}" >"$P/$DOC"
  printf '%s\n' "docs: decided by pm" "" "决策来源: 产品经理" | iconv -f UTF-8 -t GBK >"$CASE_DIR/msg"
  git -C "$P" add -A
  try git -C "$P" commit -q -F "$CASE_DIR/msg"
  expect_rc 0 "GBK 提交信息里的来源声明认得出"
}

register hook_no_python3_blocks
case_hook_no_python3_blocks() {
  local bin=$CASE_DIR/bin tool
  push_fixture
  mkdir -p "$bin"
  for tool in sh cat head; do ln -s "$(command -v "$tool")" "$bin/$tool"; done
  if PATH=$bin command -v python3 >/dev/null 2>&1; then fail "构造的 PATH 里不应找得到 python3"; fi
  ln -s "$(type -P git)" "$bin/git"
  try with_input "$(prepush_line "$(sha "$P" HEAD)" "$ZERO_SHA")" run_at "$P" env PATH="$bin" sh .git/hooks/pre-push origin url
  expect_rc 1 "找不到 python3 时拦下推送"
  expect_out "团队角色闸门：PATH 里找不到 python3"
  printf 'docs: x\n' >"$CASE_DIR/msg"
  try run_at "$P" env PATH="$bin" sh .git/hooks/commit-msg "$CASE_DIR/msg"
  expect_rc 0 "找不到 python3 时提交只提示"
  expect_out "提交时没有检查，推送前会再查"
  try run_at "$P" env PATH="$bin" sh .git/hooks/pre-commit
  expect_rc 0 "pre-commit 同样只提示"
  ln -s "$(command -v python3)" "$bin/python3"
  try with_input "" run_at "$P" env PATH="$bin" sh .git/hooks/pre-push origin url
  expect_rc 0 "有 python3、没有要查的提交"
  expect_eq "$OUT" "" "不输出任何东西"
}

register hook_push_blocked
case_hook_push_blocked() {
  push_fixture
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  try git -C "$P" push origin main
  expect_blocked "违规提交的推送"
  expect_eq "$(git -C "$R" rev-parse main)" "$BASE" "远端 main 不应前进"
  try git -C "$P" push -q --no-verify origin main
  expect_rc 0 "--no-verify 跳过（已知边界）"
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_OK}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: ok"
  try git -C "$P" push -q origin main
  expect_rc 0 "合规的提交"
  git -C "$P" switch -q -c feature
  printf '%s\n' "${BASE_TEXT/"$LEADER"/- 老板决策：默认五列}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate on feature"
  try git -C "$P" push origin feature
  expect_blocked "新分支推送同样检查"
}

register hook_push_unmarked_from_rebase
case_hook_push_unmarked_from_rebase() {
  # 不经提交时那两道的提交（这里用 --no-verify 代替 rebase、cherry-pick）里没标代号的新行，推送前拦下
  push_fixture
  printf '%s\n' "$BASE_TEXT" '- 新加' >"$P/$DOC"
  commit_as "$P" "$NOBODY_MAIL" "docs: unmarked"
  try git -C "$P" push origin main
  expect_blocked "没标代号"
  expect_out "$UNMARKED"
}

register hook_no_gate_script_allows
case_hook_no_gate_script_allows() {
  # 推送基点上没有闸门脚本（还没装闸门的历史）就放行
  push_fixture
  git -C "$P" switch -q --orphan bare
  rm -rf "$P/.githooks" "$P/docs"
  put "$P/$DOC" '# 看板' '- 随便写'
  commit_as "$P" "$NOBODY_MAIL" "docs: no gate"
  try git -C "$P" push -q origin bare
  expect_rc 0 "基点上没有闸门脚本时放行"
}

register hook_gate_removed_in_push_still_checks
case_hook_gate_removed_in_push_still_checks() {
  # 同一次推送里删掉或换掉闸门脚本：执行的是基点上的那份，照查
  push_fixture
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  git -C "$P" branch v1
  git -C "$P" rm -q .githooks/team-roles-gate.py
  commit_as "$P" "$ME" "chore: drop gate" "$PM_TRAILER"
  try git -C "$P" push -q origin main
  expect_blocked "删掉闸门脚本"
  expect_out "docs: violate"
  git -C "$P" reset -q --hard v1
  printf 'import sys\nsys.exit(0)\n' >"$P/.githooks/team-roles-gate.py"
  git -C "$P" add .githooks/team-roles-gate.py
  commit_as "$P" "$ME" "chore: stub gate" "$PM_TRAILER"
  try git -C "$P" push -q origin main
  expect_blocked "换成空壳"
  git -C "$P" branch evil
  try git -C "$P" push -q origin evil:refs/heads/aaa v1:refs/heads/main
  expect_blocked "另一个 ref 带空壳"
}

register hook_multi_ref_old_gate
case_hook_multi_ref_old_gate() {
  # 一起推的旧分支上是旧版闸门：每个 ref 用自己基点上的闸门
  push_fixture
  git -C "$P" switch -q -c legacy
  printf 'import sys\nsys.exit(0)\n' >"$P/.githooks/team-roles-gate.py"
  commit_as "$P" "$ME" "chore: old gate"
  git -C "$P" push -q --no-verify origin legacy
  put "$P/legacy.txt" x
  commit_as "$P" "$ME" "chore: legacy work"
  git -C "$P" switch -q main
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  try git -C "$P" push -q origin legacy main
  expect_blocked "旧分支在前一起推"
  expect_out "docs: violate"
}

register hook_multi_ref_url_push
case_hook_multi_ref_url_push() {
  # 推到 URL（没有远端跟踪分支）时同推一个新分支，不能让别的 ref 丢掉基点
  push_fixture
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  try git -C "$P" push -q "$R" main:refs/heads/main
  expect_blocked "单 ref"
  try git -C "$P" push -q "$R" main:refs/heads/main "$BASE:refs/heads/nb"
  expect_blocked "同推新分支"
}

register hook_push_with_revert_gate
case_hook_push_with_revert_gate() {
  # 两个闸门经同一个分派入口：团队角色闸门拒绝即拒绝，两者都放行才推得出去
  both_fixture
  add_remote
  try run_at "$P" sh .githooks/install.sh
  expect_rc 0 "装回退闸门"
  try install_roles_hook
  expect_rc 0 "装团队角色闸门"
  # 在别的分支上做：本地 main 上退回未推送的提交会被回退闸门的本地一层拦下
  git -C "$P" switch -q -c bad
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_BAD}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: violate"
  try git -C "$P" push origin bad:main
  expect_blocked "团队角色闸门拒绝"
  expect_not_out "[revert-gate]"
  git -C "$P" switch -q -c good origin/main
  printf '%s\n' "${BASE_TEXT/"$PM"/$PM_OK}" >"$P/$DOC"
  commit_as "$P" "$ME" "docs: ok"
  try git -C "$P" push -q origin good:main
  expect_rc 0 "两个闸门都放行"
  expect_eq "$(git -C "$R" rev-parse main)" "$(sha "$P" good)" "远端 main 前进"
}

# ---------------------------------------------------------------------------

build_proj >"$T/base.log" 2>&1 || {
  cat "$T/base.log" >&2
  die "基础夹具构建失败"
}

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
