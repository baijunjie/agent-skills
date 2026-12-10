---
name: team-roles
description: {{scope_lead}}agent-team-roles skill、团队名单与决策出处规则，以及提交时给新内容补出处代号、提交时与推送前检查受管文档改动出处的团队角色闸门。{{scope_tail}}用于"给团队开发加角色权限""产品文档只能由产品经理定""装决策出处闸门"等场景。
disable-model-invocation: true
---

# 安装团队角色与决策出处

装四样东西，都只装进当前项目：`agent-team-roles` skill（agent 改受管文档前确认来源、标出处代号、按代号拒绝）；
随仓库提交的闸门（`.githooks/` 下的 `team-roles-gate.py`、`team-roles-hook.sh`、`team-roles-install.sh` 与配置 `team-roles.json`）；
名单文档（成员表与给人看的决策出处规则）；各 clone 自己的 hook 入口（pre-commit、commit-msg 与 pre-push）。
本安装器不写指令文件。当前目录不是 git 仓库时汇报并停下。

## 跨宿主约定

只执行当前宿主对应的分支。

{{include: host-conventions}}

{{include: skill-priority-project}}

{{include: pre-write}}

本安装器另外要查的冲突：

- hook 入口（pre-commit、commit-msg 与 pre-push 各查一遍）：配置文件里设了 `core.hooksPath`（以 `env -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS git config core.hooksPath`
  有输出为准；`-c` 或环境变量 `GIT_CONFIG_COUNT` 临时给的不算），或 `$(git rev-parse --git-common-dir)/hooks/` 下的 `pre-commit`、`commit-msg` 或 `pre-push` 已存在、
  却既不含 `# githooks dispatcher entry` 一行（闸门共用的分派入口），也不含 `# revert-gate hook entry` 一行（回退闸门直接装的入口，会被挪进分派目录、不算冲突）。
  完全覆盖会让原来那套 hook 失效（`core.hooksPath` 指向的目录里的每个 hook 都失效），询问时说明。下列情形不提供完全覆盖，只能融入：
  `core.hooksPath` 不在本仓库自己的配置里（`env -u GIT_CONFIG_COUNT -u GIT_CONFIG_PARAMETERS git config --show-scope core.hooksPath` 既不是 `local` 也不是 `worktree`），改全局或系统配置会影响本机所有仓库，询问时说明融入的调用会写进本机所有仓库共用的 hook 文件；
  `core.hooksPath` 由 husky 这类 hook 管理器或项目的 setup 脚本设置（完全覆盖撤掉它后会被设回去，装在公共 hooks 目录里的闸门随之静默失效）；
  `pre-push` 是 git-lfs 等工具写的（撤掉它推送就不再上传它负责的内容）。
  只有部分 hook 冲突时，其余的照常直接装，冲突的按这里的办法定。
  入口里已调用 `.githooks/team-roles-hook.sh` 的，按第 13 步「融入」那一行处理，不算冲突；
  融入写在对方体系自己的文件里，本安装器重装时不碰，以后一直保留，不适用「写入前检查」里「融入只对这一次有效」的说法。
- `.githooks/` 下的 `team-roles-gate.py`、`team-roles-hook.sh`、`team-roles-install.sh`、`team-roles.json` 是本安装器装出的，已有的按装过处理。
- 第 7 步定了接进依赖安装钩子（如 `package.json` 的 `prepare`）、那里已有别的命令的：问用户把调用接在原命令之前还是之后，不替换原命令。
- 名单文档与受管文档不按冲突与手改处理，见第 9 步。

## 通用步骤

第 1–7 步只读取与询问，第 8 步起才写入；第 8 步之前停止安装的不写任何文件。「写入前检查」在第 6 步之后、第 7 步之前做，依赖安装钩子的冲突在第 7 步一并问。

1. **确认环境**：闸门要 `python3` 3.8+（`python3 -c 'import sys; sys.exit(sys.version_info < (3, 8))'` 退出码 0）。没有或版本不够的，问用户是装 Python 还是停止安装；
   闸门装上后，找不到 `python3` 的机器推送时会被拦下（提交时只提示、不补代号），询问时说明。
2. **读旧配置**：已装过的（`.githooks/team-roles.json` 已存在），读出整份作为第 3–6 步的依据（见「重装」）；读不出、不是合法 JSON 或缺字段的，把问题与改法列给用户定。没装过就跳过。
3. **定名单文档**：项目里已有团队名单（列出成员与角色的文档）就沿用它的路径，没有就问用户放在哪（默认 `docs/team.md`），新建时请用户提供每个成员的角色、git 邮箱（可多个）与职责范围。
   名单必须能被闸门读出：闸门把整份文档里以 `|` 开头、含反引号包住的邮箱的行都当成员行，首格是角色，同一人的全部邮箱写在同一行。
   已有名单不合这个格式、或文档里另有带邮箱的表格（联系人、外部协作者等）的，列出改法交给用户定；用户不改的，改为新建一份名单文档，或停止安装。
4. **定角色**：角色从高到低排列，每个角色定三样：名字；出处代号（标在行里写成「〔<代号>〕」，不含空白与〔〕，不分大小写不能重复）；
   在名单角色格里出现即算这个角色的匹配词（不分大小写，按顺序取第一个匹配的）。最后一个是兜底角色，名单上匹配不到的都算它，不写匹配词；至少两个角色。
   默认是「产品经理」〔PM〕（匹配「产品经理」）、「项目 leader」〔TL〕（匹配「leader」）、「开发担当」〔DEV〕三级，项目的角色划分不同时按用户的定。定好后把名单上每个人按匹配得到的角色列给用户确认。
   受管文档里已有别的写法的出处标注（如「（来自产品经理）」）、或重装时改掉了已在用的代号的，旧写法从此不再被识别、那些行的保护随之消失：列出这些行，问用户是否换成新代号。
5. **定受管文档**：按项目现有的文档推荐受管文档组（产品文档目录、开发规范文件、UI 样式规范等），由用户选定；每组写路径（以 `/` 结尾的是目录，只管其中的 Markdown 文件 `.md`、`.markdown`；其余是文件，按列出的原样受管；相对仓库根）
   与参与定级的角色（第 4 步的角色中的若干个，配置里写它们的代号，按从高到低的顺序；没列出的角色在该组按最低一级算）。用户一组都不选的，停止安装。
   闸门只按路径认文档：不在任何一组路径下的文件不受管，新增的文档不会自动补进来。会陆续新增文档的类别（开发规范、UI 规范等）优先配成目录，询问时说明。
   受管文档里已有内容的作者邮箱（`git log --format=%ae -- <受管路径>`）不在名单上的，第 11 步补代号时补不上他们写的行，列给用户决定是否补进第 3 步的名单。
   受管路径不要覆盖名单文档。
6. **定出处声明键**：提交信息里的出处声明键默认「决策来源」（写成「决策来源: PM」，代号或角色名都认），用户要换的按用户的。
7. **定 hook 入口的接法**：按「写入前检查」里 hook 入口的冲突结果，给 pre-commit、commit-msg 与 pre-push 各定第 13 步走哪一行。直接装或完全覆盖时，项目有依赖安装时自动执行的钩子（如 Node 项目 `package.json` 的 `prepare`）的，
   问用户要不要接进去，让每个 clone 装依赖时自动装上。接进去的写法（`<安装>` 是 `{ f="$(git rev-parse --show-toplevel 2>/dev/null)/.githooks/team-roles-install.sh"; [ ! -f "$f" ] || sh "$f"; }`，钩子不在仓库根执行也找得到）：
   接在原命令之前写 `<安装> && <原命令>`，之后写 `<原命令> && <安装>`，没有原命令的只写 `<安装>`；在 POSIX shell 下它不会让依赖安装失败，
   而 Windows 上 npm 默认用 cmd 跑脚本、读不懂这句，团队里有人这样装依赖的，询问时说明。融入的不接：入口在那套体系里。
8. **复制闸门脚本**：模板里只有 `team-roles-gate.py`、`team-roles-hook.sh`、`team-roles-install.sh` 三个文件，保留可执行位，已有的同名文件直接覆盖，`.githooks/` 里别的文件不动：

   ```bash
   {{include: project-root}}
   : "${TEMPLATE_DIR:?}"
   mkdir -p .githooks && cp -p "$TEMPLATE_DIR/githooks/"* .githooks/
   ```
9. **写名单文档**：
   - 没有名单文档的，按模板 `team-doc.md` 建在第 3 步定的路径：每个 `<…>` 连同尖括号换成实际内容（成员行、代号行、受管文档行、按第 4、6 步写的代号与出处声明示例、按第 7 步写的各 clone 怎么装上 hook 入口），尖括号里的说明不保留。
   - 已有名单文档的，只核对成员表合乎第 3 步的格式；文档里没有讲决策出处规则的，问用户要不要把模板里「决策出处」那一节（同样填好）补进去。
   - 名单文档写好后归项目所有：重装时不比对、不覆盖，只在第 3–7 步的结果与文档里写的代号、受管文档、出处声明、安装方式对不上时列给用户定。
10. **写配置**：以模板 `team-roles.json` 的结构，把第 3–6 步定下的写成 `.githooks/team-roles.json`（`roster` 名单路径、`roles` 角色与代号、匹配词、`documents` 受管文档组、`trailer` 出处声明键），
    再执行下面的校验，它列出名单上每个邮箱按配置定出的角色。列出的邮箱与角色要和第 4 步用户确认的逐一对上（缺的、多的都算不一致；重装时沿用旧配置、第 4 步没问的，直接把列出的结果给用户确认）：
    不一致的，改配置的匹配词，名单本身要改的交给用户定；报错要靠改用户定的内容才能通过的，交给用户定。提示某条受管路径不存在的，列给用户定改路径还是保留（目录以后才建的可以保留）。

    ```bash
    {{include: project-root}}
    python3 -I .githooks/team-roles-gate.py --check-config
    ```
11. **给已有内容补代号**：闸门只保护带代号的行。执行下面的命令，它按 `git blame` 把受管文档里已有、没带代号的行补上作者在当前名单上的角色代号
    （按所在组算最低一级的、作者不在名单上的、还没提交的行不补），输出每份文档补了几行；第 4 步用户要换成新代号的旧写法，同时换掉。
    把改动（`git diff`）列给用户确认：由别人代写的决策会被补成作者的代号，用户指出的按实际出处改；用户不要补的撤回。

    ```bash
    {{include: project-root}}
    python3 -I .githooks/team-roles-gate.py --mark-existing
    ```
12. **写入 skill**：执行所在宿主安装节里的命令，已有的整份覆盖。
13. **接 hook 入口**：pre-commit、commit-msg 与 pre-push 各按第 7 步定的那一行接：

    | 情况 | 做法 |
    |---|---|
    | 没有冲突 | 直接装：执行下面的命令（可重复执行），它把公共 hooks 目录的 `pre-commit`、`commit-msg` 与 `pre-push` 写成闸门共用的分派入口，闸门入口装进各自的 `<hook 名>.d/team-roles`；已被占用的只提示、不覆盖 |
    | 用户选完全覆盖 | 按询问时说给用户的改法撤掉原来那套入口（如 `git config --unset core.hooksPath`、移走原 hook 文件），再按直接装执行 |
    | 用户选融入，或入口里已调用 `.githooks/team-roles-hook.sh` | 在那套体系（如 husky）的 `pre-commit` 里调用 `if [ -f .githooks/team-roles-hook.sh ]; then sh .githooks/team-roles-hook.sh pre-commit || exit 1; fi`，`pre-push` 里调用 `if [ -f .githooks/team-roles-hook.sh ]; then sh .githooks/team-roles-hook.sh pre-push "$@" || exit 1; fi`，`commit-msg` 里调用 `if [ -f .githooks/team-roles-hook.sh ]; then sh .githooks/team-roles-hook.sh commit-msg "$1" || exit 1; fi`，把闸门的拒绝传出去；pre-push 的stdin 只能读一次，原 hook 里已有读 stdin 的命令时，先存下 stdin 再分别转给各个命令。怎么接由用户定；已调用的不重复接 |

    直接装的命令：

    ```bash
    {{include: project-root}}
    sh .githooks/team-roles-install.sh
    ```

    输出以「注意：」起头的是没装上或有隐患，按它处理。第 7 步定了接进依赖安装钩子的，接上那条命令。
14. **告知用户**：
    - `.githooks/`、名单文档、第 11 步补上的代号与装出的 skill 要提交进版本库才随仓库生效；闸门按推送之前（已在远端上的）那一版的配置检查，引入闸门的那次推送本身不查，还没推过的仓库提交时也不补代号、不查。
      重装时 `.githooks/` 下的改动要在提交信息里写最高角色的出处声明（如「决策来源: PM」）。
    - 直接装或完全覆盖的，hook 入口是复制进各 clone `.git/` 的副本，不随仓库生效：其它 clone 各自执行一次 `sh .githooks/team-roles-install.sh`（接进了依赖安装钩子的，装依赖时自动执行；完全覆盖时撤掉的东西，其它 clone 也要先撤），
      这次重装改了 `team-roles-hook.sh` 的，各 clone 都要重新执行一次。融入的，融入的文件随仓库提交的（如 `.husky/pre-push`）其它 clone 不用另做；不随仓库的（如全局 `core.hooksPath` 或 `.git/hooks` 下的文件）每个 clone 各接一次。
    - 受管文档里新写的内容都要带出处代号，提交时没标的会自动补上提交者的角色代号；替别人写的要自己标上那人的代号。没有代号的行谁都能改。
    - 受管文档按配置里的路径认：新增的文档不在已配的目录下的，要把路径补进配置；挪动受管文档要分两次推送，先推让新旧路径都受管的配置，再挪文件，同一次推送里改的配置不参与这次判定。
    - skill 只装进了当前宿主；团队里有人用另一宿主的 agent 的，要在那边再运行一次本安装器。
    - 提交时被拦下的，改好暂存的改动或提交信息再提交；推送时被拦下的，修改报出的提交本身（`git commit --amend` 或 `git rebase -i`），追加新提交无效。提交时那两道只管经 `git commit` 的提交，rebase、cherry-pick 产生的提交由推送前那一道兜住；`--amend` 改的是被改写的提交里新写的行时，提交时那一道可能误拦，确认出处无误后以推送前那一道为准；手动检查用 `python3 -I .githooks/team-roles-gate.py`（默认查尚未推送的提交，可加范围如 `origin/main..HEAD`）。
    - merge 提交查解冲突时的取舍与手改，要 git 2.36 或更新的版本。
    - 已知局限：闸门防的是无意的误操作，`-n`、`--no-verify`、卸载 hook、自己写上更高的代号都能有意绕过（属违规）；闸门只在本地生效，要彻底拦截需另在 CI 上对合并进来的提交跑同一个脚本，并用分支保护禁止强推与删分支。
    - 其余见所在宿主安装节。

## Claude Code 项目级安装

skill 装在 `.claude/skills/agent-team-roles/SKILL.md`。写入 skill（第 12 步）：

```bash
{{include: project-root}}
: "${TEMPLATE_DIR:?}"
mkdir -p .claude/skills/agent-team-roles
cp "$TEMPLATE_DIR/agent-team-roles/SKILL.template.md" .claude/skills/agent-team-roles/SKILL.md
```

**告知用户**：`.claude/skills/agent-team-roles/` 要提交进版本库才随仓库生效；`.gitignore` 整体忽略了 `.claude/` 的项目要为它加例外。
装好后可用 `/agent-team-roles` 调用，也会按描述自动触发；重启 Claude Code 后生效。

## Codex 项目级安装

skill 装在 `.agents/skills/agent-team-roles/SKILL.md`。写入 skill（第 12 步）：

```bash
{{include: project-root}}
: "${TEMPLATE_DIR:?}"
mkdir -p .agents/skills/agent-team-roles
cp "$TEMPLATE_DIR/agent-team-roles/SKILL.template.md" .agents/skills/agent-team-roles/SKILL.md
```

**告知用户**：`.agents/skills/agent-team-roles/` 要提交进版本库才随仓库生效；`.gitignore` 整体忽略了 `.agents/` 的项目要为它加例外。
装好后可用 `$agent-team-roles` 调用，也会按描述自动触发；开启新会话后生效。

{{include: reinstall}}

本安装器的定制值：

- `.githooks/team-roles.json` 整份：第 2 步读出，第 3–6 步以它为依据（名单路径、角色与代号、受管文档、出处声明键都由用户填写，原样沿用、不再问；
  其中的名单路径、受管路径在项目里已不存在的列给用户确认），第 10 步写回。
- 第 7 步定、第 13 步接进依赖安装钩子的那条命令：已接的原样保留，不再问；有没有这条都不参与比对，没接的重装时不再问，用户这次主动要接的照第 7 步接。
- 名单文档与受管文档归项目所有，不进比对，只按第 9 步核对。

{{include: state-mismatch}}
