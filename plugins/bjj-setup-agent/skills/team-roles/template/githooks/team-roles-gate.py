#!/usr/bin/env python3
"""团队角色闸门：受管文档里的决策与规范都要标出处代号，删改带代号的内容要有不低于它的出处。

配置是随仓库提交的 .githooks/team-roles.json（字段见 Config）。受管文档是 documents 里列出的文件，与列出的目录（以 / 结尾）下的
Markdown 文件（.md、.markdown）；含 NUL 字节的（二进制）不当文档看。规则：

1. 出处代号写成「〔<代号>〕」，标在行里（一般在行末，表格写在最后一格里），代号对应 roles 里的角色；
   代号的级别按所在文档组的 roles 换算，组里没列出的角色按该组最低一级算。一行有几个代号时认最后一个。
2. 受管文档里新写的、含文字的行都要带代号：标题行、表格表头、代码块（含围栏）里的行，以及不含字母或数字的行除外。
   改动前后去掉 ASCII 空白后相同的行（移动、改缩进、表格重新对齐）不是新写的，不要求，也不算删改。
3. 删改带代号的行时，这处改动（同一 hunk）的出处 = max(新写的带代号行里最低的那个代号，提交信息里的「<trailer>: <代号>」)，
   都按所在文档组换算；不低于被删改行的代号才放行。不带代号的行谁都能改。
4. 本闸门的配置与脚本（GATE_FILES）的改动要在提交信息里声明最高角色的出处。名单只用来在提交时自动补代号，不参与判定。
5. 定级用的配置取自基点：推到远端已有的分支时是它的远端 sha，否则沿第一父提交往回第一个不在本次检查范围里的提交。
   基点里没有配置的提交（引入闸门之前的）不查；往回一直到根都在范围里时：经 hook 不查，手动按范围调用时退回各提交自己的父提交。
6. merge 提交只查相对自动合并结果多出来的改动（git show --remerge-diff，要 git 2.36+，更旧的拦下）；
   冲突段里一侧没改的旧版本行（merge base 里就有、另一侧已改掉）已被取代，丢掉它不算删改。
7. pre-commit 模式把暂存区里新写、没带代号的行补上提交者在名单上的角色代号（正在提交的 merge、
   git commit <路径> 用的临时暂存区、文档还有没暂存的改动时不补）；
   commit-msg 模式查暂存区相对 HEAD 的改动与正在写的提交信息；pre-push 模式查要推送的提交，兜住不经提交时检查的提交。

用法：
  team-roles-gate.py                 检查 HEAD 上尚未推到任何远端的提交
  team-roles-gate.py <rev-range>...  检查指定范围，如 origin/main..HEAD
  team-roles-gate.py --pre-push      作为 pre-push hook，从 stdin 读要推送的 ref
  team-roles-gate.py --pre-commit    作为 pre-commit hook，给暂存区里新写、没带代号的行补上提交者的角色代号
  team-roles-gate.py --commit-msg <提交信息文件>  作为 commit-msg hook，检查暂存区的改动与正在写的提交信息
  team-roles-gate.py --mark-existing 给工作树里受管文档已有、没带代号的行按 git blame 的作者补代号（最低一级不补）
  team-roles-gate.py --check-config  校验工作树里的配置，列出名单上每个邮箱按配置定出的角色；受管路径不存在的另行提示
退出码：0 通过，1 有问题（问题列在 stderr），2 用法或环境错误。
"""
import json
import os
import re
import subprocess
import sys
import unicodedata

CONFIG_FILE = ".githooks/team-roles.json"
GATE_FILES = [CONFIG_FILE, ".githooks/team-roles-gate.py", ".githooks/team-roles-hook.sh", ".githooks/team-roles-install.sh"]
ZERO = re.compile(r"^0+$")
HUNK = re.compile(r"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")
# 只认 ASCII 空白：全角空格等算内容。
SPACE = re.compile(r"[ \t\n\v\f\r]+")
EMAIL = re.compile(r"`([^`\s]+@[^`\s]+)`")
HEADING = re.compile(r"^ {0,3}#{1,6}(\s|$)")
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})")
TABLE_RULE = re.compile(r"^\s*\|?\s*:?-+:?\s*(\|\s*:?-+:?\s*)*\|?\s*$")
SETEXT = re.compile(r"^ {0,3}(=+|-+)\s*$")
MARKDOWN = (".md", ".markdown")


class ConfigError(Exception):
    pass


def git(*args, check=True, stdin=None, raw=False):
    # 签名验证的输出会混进 git show 的 stdout，关掉；.mailmap 会把作者邮箱换成别人的，也关掉。
    result = subprocess.run(["git", "-c", "log.showSignature=false", "-c", "log.mailmap=false", *args],
                            input=stdin, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    if result.returncode != 0:
        if check:
            raise subprocess.CalledProcessError(result.returncode, ["git", *args])
        return None
    return result.stdout if raw else result.stdout.decode("utf-8", "replace")


def has_content(line):
    return any(unicodedata.category(c)[0] in "LN" for c in line)


def normalized(line):
    return SPACE.sub("", line)


def name_pattern(name):
    """名字的匹配式：大小写不敏感，名字里的空白可有可无。"""
    return r"\s*".join(re.escape(part) for part in name.split())


class Config:
    """配置字段：
    roster     名单文档路径（只用来在提交时自动补代号）
    roles      角色从高到低，[{"name": 名, "code": 出处代号, "match": [名单角色格里出现即算这个角色的词]}]；最后一个是兜底角色
    documents  受管文档组，[{"paths": [以 / 结尾的是目录，否则是文件], "roles": [本组参与定级的角色代号，从高到低]}]
    trailer    提交信息里声明出处的 trailer 键，写成「<trailer>: <代号>」
    """

    def __init__(self, data):
        if not isinstance(data, dict):
            raise ConfigError("顶层不是对象")
        try:
            self.roster = data["roster"]
            roles = data["roles"]
            documents = data["documents"]
            self.trailer = data["trailer"]
        except KeyError as e:
            raise ConfigError(f"缺少字段 {e.args[0]}") from None
        if not (isinstance(self.roster, str) and self.roster):
            raise ConfigError("roster 不是非空字符串")
        if not (isinstance(self.trailer, str) and self.trailer.strip()):
            raise ConfigError("trailer 不是非空字符串")
        if not (isinstance(roles, list) and len(roles) >= 2):
            raise ConfigError("roles 至少要有两个角色")
        self.roles, self.codes, self.matches = [], [], []
        for role in roles:
            if not (isinstance(role, dict) and isinstance(role.get("name"), str) and role["name"].strip()):
                raise ConfigError("roles 里每项要有非空的 name")
            code = role.get("code")
            if not (isinstance(code, str) and re.fullmatch(r"[^\s〔〕]+", code)):
                raise ConfigError(f"角色 {role['name']} 的 code 要是不含空白与〔〕的非空字符串")
            match = role.get("match", [])
            if not (isinstance(match, list) and all(isinstance(m, str) and m.strip() for m in match)):
                raise ConfigError(f"角色 {role['name']} 的 match 不是非空字符串列表")
            if role["name"] in self.roles:
                raise ConfigError(f"角色 {role['name']} 重复")
            if code.lower() in (c.lower() for c in self.codes):
                raise ConfigError(f"代号 {code} 重复")
            self.roles.append(role["name"])
            self.codes.append(code)
            self.matches.append([m.lower() for m in match])
        if not (isinstance(documents, list) and documents):
            raise ConfigError("documents 不能为空")
        self.groups = []  # [(paths, 本组角色下标从高到低)]
        lowered = [c.lower() for c in self.codes]
        for doc in documents:
            if not isinstance(doc, dict):
                raise ConfigError("documents 里每项要是对象")
            paths, group_roles = doc.get("paths"), doc.get("roles")
            if not (isinstance(paths, list) and paths and all(isinstance(p, str) and p for p in paths)):
                raise ConfigError("documents 里每项要有非空的 paths")
            if not (isinstance(group_roles, list) and group_roles):
                raise ConfigError("documents 里每项要有非空的 roles")
            for code in group_roles:
                if not (isinstance(code, str) and code.lower() in lowered):
                    raise ConfigError(f"documents 里的代号 {code} 不是 roles 里的代号")
            order = [lowered.index(c.lower()) for c in group_roles]
            if order != sorted(order) or len(set(order)) != len(order):
                raise ConfigError("documents 里每项的 roles 要按 roles 的顺序从高到低、不重复")
            self.groups.append(([p[2:] if p.startswith("./") else p for p in paths], order))
        codes = "|".join(re.escape(c) for c in sorted(self.codes, key=len, reverse=True))
        names = "|".join(name_pattern(n) for n in self.roles)
        self.code_re = re.compile(r"〔\s*(" + codes + r")\s*〕", re.I)
        self.trailer_re = re.compile(
            r"^" + name_pattern(self.trailer) + r"\s*[:：]\s*(" + codes + "|" + names + r")\s*$", re.I | re.M)

    @classmethod
    def parse(cls, text):
        try:
            return cls(json.loads(text))
        except ValueError as e:
            raise ConfigError(f"不是合法的 JSON：{e}") from None

    def group_of(self, path):
        for index, (paths, _) in enumerate(self.groups):
            for p in paths:
                if (p.endswith("/") and path.startswith(p) and path.lower().endswith(MARKDOWN)) or path == p:
                    return index
        return None

    def role_of_cell(self, cell):
        """名单角色格对应的角色下标：第一个匹配词出现在格里的角色，都不匹配就是兜底角色。"""
        lowered = cell.lower()
        for index, words in enumerate(self.matches[:-1]):
            if any(w in lowered for w in words):
                return index
        return len(self.roles) - 1

    def role_of(self, text):
        """代号或角色名对应的角色下标。"""
        compact = re.sub(r"\s+", "", text).lower()
        for index, (name, code) in enumerate(zip(self.roles, self.codes)):
            if compact in (code.lower(), re.sub(r"\s+", "", name).lower()):
                return index
        return len(self.roles) - 1

    def level(self, role_index, group):
        """角色在文档组里的级别：数字越大越高，组里没有的角色按最低一级（1）算。"""
        group_roles = self.groups[group][1]
        return len(group_roles) - group_roles.index(role_index) if role_index in group_roles else 1

    def label(self, level, group):
        group_roles = self.groups[group][1]
        role = group_roles[len(group_roles) - level]
        return f"{self.roles[role]}（〔{self.codes[role]}〕）"

    def code_level(self, text, group):
        """行里最后一个代号的级别；没有代号返回 None。"""
        found = self.code_re.findall(text)
        return self.level(self.role_of(found[-1]), group) if found else None

    def trailer_level(self, message, group):
        return max([self.level(self.role_of(m), group) for m in self.trailer_re.findall(message)], default=1)

    def group_codes(self, group):
        return "、".join(f"〔{self.codes[r]}〕{self.roles[r]}" for r in self.groups[group][1])

    def parse_roster(self, markdown):
        """名单：邮箱（小写）→ 角色下标。只认以 | 开头的表格行，首格是角色。"""
        roster = {}
        for line in markdown.splitlines():
            line = line.strip()
            if not line.startswith("|"):
                continue
            cells = line.split("|")
            role = self.role_of_cell(cells[1] if len(cells) > 1 else "")
            for email in EMAIL.findall(line):
                roster[email.lower()] = role
        return roster


def needs_code(text):
    """文档每一行（从 1 起的行号）是否要带出处代号：含文字、不是标题、表格表头、代码块（含围栏）里的行。二进制的返回 None。"""
    if "\0" in text:
        return None
    lines = text.split("\n")
    result = {}
    fence = None
    for index, line in enumerate(lines):
        number = index + 1
        m = FENCE.match(line)
        if fence:
            if m and m.group(1)[0] == fence[0] and len(m.group(1)) >= len(fence) and not line[m.end():].strip():
                fence = None
            result[number] = False
            continue
        if m:
            fence = m.group(1)
            result[number] = False
            continue
        following = lines[index + 1] if index + 1 < len(lines) else ""
        header = "|" in line and "|" in following and "-" in following and TABLE_RULE.match(following)
        setext = line.strip() and not line.lstrip().startswith(("-", "*", "+", "|", ">")) and SETEXT.match(following)
        result[number] = bool(has_content(line) and not HEADING.match(line) and not header and not setext)
    return result


def unquote(path):
    """git 输出里被 C 引号包起来的路径（含 "、\\、控制字符时）还原成原样。"""
    if len(path) < 2 or path[0] != '"' or path[-1] != '"':
        return path
    body, out, i = path[1:-1], bytearray(), 0
    simple = {"a": 7, "b": 8, "t": 9, "n": 10, "v": 11, "f": 12, "r": 13, '"': 34, "\\": 92}
    while i < len(body):
        c = body[i]
        if c == "\\" and i + 1 < len(body):
            octal = body[i + 1:i + 4]
            if len(octal) == 3 and all(d in "01234567" for d in octal):
                out.append(int(octal, 8))
                i += 4
                continue
            if body[i + 1] in simple:
                out.append(simple[body[i + 1]])
                i += 2
                continue
        out += c.encode("utf-8")
        i += 1
    return out.decode("utf-8", "replace")



def parse_hunks(diff, config):
    """解析 git show -U0（core.quotePath=false、a/ b/ 前缀）的输出，只留受管文档的 hunk；另返回 [(改名前, 改名后)]。"""
    hunks = []
    renames = []
    rename_from = None
    old_file = new_file = None
    current = None
    removed_left = added_left = 0
    for line in diff.split("\n"):
        # 内容行可能以「-- 」「++ 」开头，只能按 hunk 头声明的行数消耗，不能凭前缀认文件头。
        if removed_left > 0 and line.startswith("-"):
            removed_left -= 1
            if current:
                current["removed"].append(line[1:])
        elif added_left > 0 and line.startswith("+"):
            added_left -= 1
            if current:
                current["added"].append(line[1:])
        elif line.startswith("diff --git "):
            old_file = new_file = current = rename_from = None
        elif line.startswith("rename from "):
            rename_from = unquote(line[len("rename from "):])
        elif line.startswith("rename to ") and rename_from is not None:
            renames.append((rename_from, unquote(line[len("rename to "):])))
        elif line.startswith("--- "):
            # 路径含空格时 git 在行尾补一个制表符；含引号、反斜杠、控制字符时整个带前缀的路径被 C 引号包起来。
            path = unquote(line[4:].rstrip("\t"))
            old_file = None if path == "/dev/null" else re.sub(r"^a/", "", path)
        elif line.startswith("+++ "):
            path = unquote(line[4:].rstrip("\t"))
            new_file = None if path == "/dev/null" else re.sub(r"^b/", "", path)
        elif line.startswith("@@"):
            m = HUNK.match(line)
            removed_left = int(m.group(2) or 1) if m else 0
            added_left = int(m.group(4) or 1) if m else 0
            # 删除整个文件时 +++ 是 /dev/null，按原路径归组。
            path = new_file or old_file
            group = config.group_of(path) if path else None
            current = None
            if group is not None:
                current = {"file": path, "group": group, "deleted": new_file is None,
                           "new_start": int(m.group(3)) if m else 0, "removed": [], "added": []}
                hunks.append(current)
    return hunks, renames


def kept_lines(hunks):
    """本次改动前后都在的行（同组、去掉 ASCII 空白后相同）：移动、改缩进、重新对齐的表格。"""
    removed, added = set(), set()
    for h in hunks:
        removed.update((h["group"], normalized(line)) for line in h["removed"] if has_content(line))
        added.update((h["group"], normalized(line)) for line in h["added"] if has_content(line))
    return removed & added


def new_lines(hunks, content, kept):
    """各 hunk 里新写的、要带代号的行：[(hunk, 改动后的行号, 行)]。content(path) 是改动后的文档全文。"""
    flags = {}
    found = []
    for h in hunks:
        if h["deleted"]:
            continue
        if h["file"] not in flags:
            flags[h["file"]] = needs_code(content(h["file"]) or "")
        if flags[h["file"]] is None:
            continue
        for index, line in enumerate(h["added"]):
            if (h["group"], normalized(line)) in kept:
                continue
            if flags[h["file"]].get(h["new_start"] + index, has_content(line)):
                found.append((h, h["new_start"] + index, line))
    return found


def check_commit(hunks, message, config, content, superseded=None):
    """返回 (未带代号的新行 [(文件, 行, 组)]，删改违规 [(文件, 行, 需要的级别, 给出的级别, 组)])。
    superseded(path, line)：merge 时这一行是否已被某一侧取代（merge base 里就有、某一侧删掉了），取代了的不算删改。"""
    kept = kept_lines(hunks)
    fresh = new_lines(hunks, content, kept)
    unmarked = [(h["file"], line.strip(), h["group"]) for h, _, line in fresh if config.code_level(line, h["group"]) is None]
    violations = []
    for h in hunks:
        g = h["group"]
        # 一处改动的出处取新写的带代号行里最低的：一行真实的代号捎带不了同一处别的删改。
        levels = [config.code_level(line, g) for hh, _, line in fresh if hh is h]
        levels = [lv for lv in levels if lv is not None]
        given = max([config.trailer_level(message, g)] + ([min(levels)] if levels else []))
        for line in h["removed"]:
            required = config.code_level(line, g)
            if required is None or (g, normalized(line)) in kept or (superseded and superseded(h["file"], line)):
                continue
            if given < required:
                violations.append((h["file"], line.strip(), required, given, g))
    return unmarked, violations


def commits_in(*revs, base=None):
    """范围里的全部提交及各自的父提交 ({提交: [父提交]}，按 rev-list 的顺序)；base 是这组统一的基点，None 时逐个沿第一父提交找。"""
    listed = git("rev-list", "--parents", *revs).split("\n")
    return {r[0]: r[1:] for r in (line.split() for line in listed if line)}, base


def commits_to_push(stdin):
    """每个被推 ref 一组 (范围里的全部提交, 要检查的提交)：基点按各自的范围算，一个 ref 的范围再大也不牵连别的 ref。"""
    groups = []
    for line in stdin.split("\n"):
        fields = line.split()
        if len(fields) < 4 or ZERO.match(fields[1]):
            continue
        local, remote = fields[1], fields[3]
        # 已在任一远端上的提交（如从目标分支 merge 进来的）不由本次推送负责。
        exclude = [remote] if not ZERO.match(remote) and git("cat-file", "-e", remote + "^{commit}", check=False) is not None else []
        # 远端已有这个分支时，基点就是它的远端 sha：定级用目标分支已发布的规则，不随第一父链走到装闸门之前的旧提交。
        groups.append(commits_in(local, "--not", *exclude, "--remotes", base=exclude[0] if exclude else None))
    return groups


def base_of(sha, checked, cache):
    """沿第一父提交往回，第一个不在检查范围里的提交；到根也没有就是 sha 自己的父提交（根提交为 None）。"""
    path = []
    current = sha
    while True:
        if current in cache:
            base = cache[current]
            break
        parent = git("rev-parse", "-q", "--verify", current + "^1", check=False)
        if parent is None:
            base = None
            break
        parent = parent.strip()
        path.append(current)
        if parent not in checked:
            base = parent
            break
        current = parent
    for c in path:
        cache[c] = base
    return base


DIFF = ["--no-color", "--no-textconv", "--no-ext-diff", "--text", "--inter-hunk-context=0", "-U0",
        "--src-prefix=a/", "--dst-prefix=b/"]


def load_config(base, header):
    text = git("show", f"{base}:{CONFIG_FILE}", check=False) if base else None
    if text is None:
        return None
    try:
        return Config.parse(text)
    except ConfigError as e:
        print(f"团队角色闸门：{base[:7]} 的 {CONFIG_FILE} 有误（{e}），跳过 {header()}。", file=sys.stderr)
        return None


def managed_hunks(config, diff):
    """受管文档的 hunk；跨组改名按旧组整份删除、新组整份新增算：只看新路径会用新组的权重，原样改名更是连 hunk 都没有。"""
    managed = [p for paths, _ in config.groups for p in paths]
    hunks, renames = parse_hunks(diff(managed, "--find-renames"), config)
    cross = {path for old, new in renames if config.group_of(old) != config.group_of(new) for path in (old, new)}
    if cross:
        hunks = [h for h in hunks if h["file"] not in cross]
        hunks += parse_hunks(diff(sorted(cross), "--no-renames"), config)[0]
    return hunks


class Findings:
    def __init__(self):
        self.problems = 0
        self.hints = set()

    def judge(self, change):
        """判定一处改动（见 Change）：base 取配置的提交；diff(paths, 改名选项)；changed(paths) 碰过的文件名；content(path) 改动后的全文。"""
        config = load_config(change.base, change.header)
        if config is None:
            return
        hunks = managed_hunks(config, change.diff)
        unmarked, violations = (check_commit(hunks, change.message, config, change.content, change.superseded)
                                if hunks else ([], []))
        gate_changed = change.changed(GATE_FILES).split()
        trailer_roles = [config.role_of(m) for m in config.trailer_re.findall(change.message)]
        governance = gate_changed and 0 not in trailer_roles
        if not unmarked and not violations and not governance:
            return
        print("\n" + change.header(), file=sys.stderr)
        if governance:
            self.problems += 1
            self.hints.add(f"闸门的配置与脚本确由「{config.roles[0]}」决定时，在提交信息里加一行「{config.trailer}: {config.codes[0]}」。")
            print(f"  {'、'.join(gate_changed)}: 闸门的配置与脚本要由「{config.roles[0]}」定，提交信息里没有它的出处声明", file=sys.stderr)
        for path, _, group in unmarked + [(v[0], v[1], v[4]) for v in violations]:
            self.hints.add(f"在新写的行里（一般在行末，表格写在最后一格里）标上出处代号「〔X〕」，{path} 可用的代号：{config.group_codes(group)}。")
        for path, line, group in unmarked:
            self.problems += 1
            print(f"  {path}: 新写的行没有出处代号", file=sys.stderr)
            print(f"    + {line}", file=sys.stderr)
        for path, line, required, given, group in violations:
            self.problems += 1
            self.hints.add(f"删改确由对应的人决定时，新写的行标上他的代号；纯删除时在提交信息里加一行「{config.trailer}: <代号>」。")
            print(f"  {path}: 删改了「{config.label(required, group)}」所定的内容，这处改动只有「{config.label(given, group)}」的出处",
                  file=sys.stderr)
            print(f"    - {line}", file=sys.stderr)

    def finish(self, fix):
        if self.problems:
            print(f"\n团队角色闸门：{self.problems} 处问题。{fix}", file=sys.stderr)
            for hint in sorted(self.hints):
                print(hint, file=sys.stderr)
        return 1 if self.problems else 0


class Change:
    """一处要判定的改动：已有提交，或暂存区里待提交的。"""

    def __init__(self, **fields):
        self.__dict__.update(fields)


def git_version():
    m = re.search(r"(\d+)\.(\d+)", git("version"))
    return (int(m.group(1)), int(m.group(2))) if m else (0, 0)


def superseded_in(parents):
    """merge 用：冲突段里一侧没改的旧版本行（merge base 里就有、另一侧已改掉）已被那一侧取代，丢掉它不算删改。"""
    found = git("merge-base", "--octopus", *parents, check=False)
    merge_base = found.strip() if found else None
    cache = {}

    def lines_at(rev, path):
        shown = git("show", f"{rev}:{path}", check=False) if rev else None
        return {normalized(line) for line in shown.split("\n")} if shown is not None else set()

    def check(path, line):
        if path not in cache:
            cache[path] = (lines_at(merge_base, path), [lines_at(p, path) for p in parents])
        base, sides = cache[path]
        key = normalized(line)
        return key in base and any(key not in side for side in sides)

    return check


def commit_change(sha, parents, base):
    show = ["-c", "core.quotePath=false", "show", "--format="]
    if len(parents) > 1:
        # merge 只看相对自动合并结果多出来的改动（解冲突时的取舍与手改），两侧各自的提交另外查。
        # conflictStyle 会让冲突段多出 merge base 的版本，固定成默认的写法。
        show = ["-c", "merge.conflictStyle=merge", *show, "--remerge-diff"]
    return Change(
        base=base,
        diff=lambda paths, renames: git(*show, *DIFF, renames, sha, "--", *paths),
        changed=lambda paths: git(*show, "--name-only", "--no-renames", sha, "--", *paths),
        content=lambda path: git("show", f"{sha}:{path}", check=False),
        superseded=superseded_in(parents) if len(parents) > 1 else None,
        message=git("show", "-s", "--format=%B", sha),
        header=lambda: git("show", "-s", "--format=%h %an <%ae> %s", sha).strip(),
    )


def report(groups):
    """groups：[({提交: [父提交]}, 统一的基点或 None)]；同一提交出现在几组里只查一次，基点按它所在的第一组算。"""
    commits, scope = [], {}
    for parents, base in groups:
        for c in parents:
            if c not in scope:
                scope[c] = (parents, base)
                commits.append(c)
    findings = Findings()
    merges = [c for c in commits if len(scope[c][0][c]) > 1]
    if merges and git_version() < (2, 36):
        print(f"团队角色闸门：要检查的提交里有 merge 提交（{merges[0][:7]} 等），检查它们需要 git 2.36 或更新的版本，"
              f"当前是 {'.'.join(map(str, git_version()))}，已拦下。升级 git 后重试。", file=sys.stderr)
        return 1
    bases = {}
    for sha in commits:
        parents, base = scope[sha]
        if base is None:
            base = (base_of(sha, set(parents), bases.setdefault(id(parents), {}))
                    or (git("rev-parse", "-q", "--verify", sha + "^1", check=False) or "").strip())
        findings.judge(commit_change(sha, parents[sha], base))
    return findings.finish("修改报出的提交本身（git commit --amend 或 git rebase -i），追加新提交无效。")


def staged_base():
    """待提交时的 (HEAD, 基点)：HEAD 沿第一父提交往回第一个已在远端上的提交；没有 HEAD 时 (None, None)。"""
    head = (git("rev-parse", "-q", "--verify", "HEAD", check=False) or "").strip()
    if not head:
        return None, None
    checked = set(c for c in git("rev-list", head, "--not", "--remotes").split("\n") if c)
    return head, (head if head not in checked else (base_of(head, checked, {}) or head))


def staged_diff(head):
    return lambda paths, renames: git("-c", "core.quotePath=false", "diff", "--cached", *DIFF, renames, head, "--", *paths)


def author_email():
    ident = git("var", "GIT_AUTHOR_IDENT")
    return re.search(r"<([^>]*)>", ident).group(1).strip().lower()


def report_staged(message_file):
    """commit-msg 模式：检查暂存区相对 HEAD 的改动与正在写的提交信息。正在提交的 merge 不在这里查（拿不到自动合并的结果），推送前那一道查。"""
    if git("rev-parse", "-q", "--verify", "MERGE_HEAD", check=False) is not None:
        return 0
    head, base = staged_base()
    if not head:
        return 0
    # 来源声明要从行首写起，注释行（# 开头）本来就匹配不上，不另外去掉。
    encoding = (git("config", "i18n.commitEncoding", check=False) or "").strip() or "utf-8"
    try:
        with open(message_file, encoding=encoding, errors="replace") as f:
            message = f.read()
    except LookupError:
        with open(message_file, encoding="utf-8", errors="replace") as f:
            message = f.read()
    author = author_email()
    findings = Findings()
    findings.judge(Change(
        base=base,
        diff=staged_diff(head),
        changed=lambda paths: git("-c", "core.quotePath=false", "diff", "--cached", "--name-only", "--no-renames", head, "--", *paths),
        content=lambda path: git("show", f":{path}", check=False),
        superseded=None,
        message=message,
        header=lambda: f"待提交的改动（作者 {author}）",
    ))
    return findings.finish("改好暂存的改动或提交信息后重新提交。用 --amend 时这里只把改动与被改写的提交比，"
                           "改的若是被改写的提交里新写的行，确认出处无误后可以先提交（-n），推送前那一道按整个提交判定。")


def add_code(line, code):
    """在一行里标上代号：表格行标在最后一格里，其余标在行末；行尾的空白（含 Markdown 的硬换行与 CRLF 的 \\r）原样保留。"""
    body = line.rstrip(" \t\r")
    tail = line[len(body):]
    if body.lstrip().startswith("|") and body.endswith("|") and not body.endswith("\\|") and body.count("|") >= 2:
        cell = body[:-1].rstrip(" \t")
        return f"{cell}〔{code}〕 |{tail}"
    return f"{body}〔{code}〕{tail}"


def rewrite_index(path, text):
    """工作树里的文件（按 git 的换行转换等 clean 规则换算后）与暂存区相同时，把 path 在暂存区里的内容换成 text，
    再按暂存区写回工作树；不同（还有没暂存的改动）时什么都不改，返回 False。"""
    entry = git("--literal-pathspecs", "ls-files", "-s", "--", path).split()
    mode, old_blob = entry[0], entry[1]
    if not os.path.isfile(path) or os.path.islink(path) or git("hash-object", "--", path, check=False) != old_blob + "\n":
        return False
    blob = git("hash-object", "-w", "--stdin",
               stdin=text.encode("utf-8", "surrogateescape")).strip()
    git("update-index", "--cacheinfo", f"{mode},{blob},{path}")
    git("checkout-index", "-f", "--", path)
    return True


def mark_staged():
    """pre-commit 模式：给暂存区里新写、没带代号的行补上提交者在名单上的角色代号。补不上的留给 commit-msg 那一道报。"""
    if git("rev-parse", "-q", "--verify", "MERGE_HEAD", check=False) is not None:
        return 0
    head, base = staged_base()
    if not head:
        return 0
    config = load_config(base, lambda: "待提交的改动")
    if config is None:
        return 0
    hunks = managed_hunks(config, staged_diff(head))
    contents = {}

    def content(path):
        if path not in contents:
            raw = git("cat-file", "blob", f":{path}", check=False, raw=True)
            contents[path] = raw.decode("utf-8", "surrogateescape") if raw is not None else None
        return contents[path]

    todo = {}
    for h, number, line in new_lines(hunks, content, kept_lines(hunks)):
        if config.code_level(line, h["group"]) is None:
            todo.setdefault(h["file"], []).append(number)
    if not todo:
        return 0
    if os.path.basename(os.environ.get("GIT_INDEX_FILE", "")).startswith("next-index"):
        print("团队角色闸门：git commit <路径> 提交时没法自动补出处代号，先 git add 这些文档再 git commit。", file=sys.stderr)
        return 0
    author = author_email()
    roster = config.parse_roster(git("show", f":{config.roster}", check=False) or git("show", f"{head}:{config.roster}", check=False) or "")
    if author not in roster:
        print(f"团队角色闸门：{author} 不在 {config.roster} 的名单上，没法自动补出处代号。", file=sys.stderr)
        return 0
    code = config.codes[roster[author]]
    for path, numbers in sorted(todo.items()):
        lines = content(path).split("\n")
        for number in numbers:
            lines[number - 1] = add_code(lines[number - 1], code)
        if rewrite_index(path, "\n".join(lines)):
            print(f"团队角色闸门：{path} 里 {len(numbers)} 行新写的内容补上了出处代号〔{code}〕。", file=sys.stderr)
        else:
            print(f"团队角色闸门：{path} 还有没暂存的改动，没法自动补出处代号。", file=sys.stderr)
    return 0


def mark_existing():
    """给工作树里受管文档已有、没带代号的行按 git blame 的作者在当前名单上的角色补代号；按所在组算最低一级的不补。"""
    try:
        with open(CONFIG_FILE, encoding="utf-8") as f:
            config = Config.parse(f.read())
        with open(config.roster, encoding="utf-8") as f:
            roster = config.parse_roster(f.read())
    except (OSError, ConfigError) as e:
        print(f"团队角色闸门：读不到配置或名单：{e}", file=sys.stderr)
        return 1
    managed = [p for paths, _ in config.groups for p in paths]
    listed = git("-c", "core.quotePath=false", "ls-files", "-z", "--", *managed, raw=True).decode("utf-8", "surrogateescape")
    for path in sorted(p for p in listed.split("\0") if p and config.group_of(p) is not None):
        group = config.group_of(path)
        blame = git("blame", "-w", "--ignore-revs-file=", "--line-porcelain", "--", path, check=False)
        if blame is None:
            continue
        shas = [line[:40] for line in blame.split("\n") if re.match(r"^[0-9a-f]{40} \d+ \d+", line)]
        emails = {}
        known = sorted({s for s in shas if not ZERO.match(s)})
        if known:
            for row in git("log", "--no-walk", "--no-use-mailmap", "--stdin", "--format=%H %ae",
                           stdin=("\n".join(known) + "\n").encode()).split("\n"):
                if " " in row:
                    emails[row[:40]] = row[41:].strip().lower()
        with open(path, "rb") as f:
            text = f.read().decode("utf-8", "surrogateescape")
        lines = text.split("\n")
        flags = needs_code(text)
        if flags is None:
            continue
        count = 0
        for number, sha in enumerate(shas, 1):
            if number > len(lines) or not flags.get(number) or config.code_level(lines[number - 1], group) is not None:
                continue
            role = roster.get(emails.get(sha, ""))
            if role is None or config.level(role, group) == 1:
                continue
            lines[number - 1] = add_code(lines[number - 1], config.codes[role])
            count += 1
        if count:
            with open(path, "wb") as f:
                f.write("\n".join(lines).encode("utf-8", "surrogateescape"))
            print(f"{path}\t{count}")
    return 0


def check_config():
    try:
        with open(CONFIG_FILE, encoding="utf-8") as f:
            config = Config.parse(f.read())
    except OSError as e:
        print(f"团队角色闸门：读不到 {CONFIG_FILE}：{e.strerror}", file=sys.stderr)
        return 1
    except ConfigError as e:
        print(f"团队角色闸门：{CONFIG_FILE} 有误：{e}", file=sys.stderr)
        return 1
    for paths, _ in config.groups:
        for path in paths:
            if not path.endswith("/") and os.path.isdir(path):
                print(f"团队角色闸门：{CONFIG_FILE} 里的 {path} 是目录，目录要以 / 结尾。", file=sys.stderr)
                return 1
            if not os.path.exists(path):
                # 不算错：目录可以先配好、以后再建；但路径写错或文件挪走后这一组什么都不管，要让人看到。
                print(f"注意：{CONFIG_FILE} 里的 {path} 在工作树里不存在，这条路径现在不管任何文件。", file=sys.stderr)
    try:
        with open(config.roster, encoding="utf-8") as f:
            roster = config.parse_roster(f.read())
    except OSError as e:
        print(f"团队角色闸门：读不到名单 {config.roster}：{e.strerror}", file=sys.stderr)
        return 1
    if not roster:
        print(f"团队角色闸门：名单 {config.roster} 里没有一行带反引号邮箱的表格行。", file=sys.stderr)
        return 1
    for email, role in roster.items():
        print(f"{email}\t{config.roles[role]}\t〔{config.codes[role]}〕")
    return 0


def main(args):
    if args == ["--check-config"]:
        return check_config()
    try:
        if args == ["--mark-existing"]:
            return mark_existing()
        if args == ["--pre-commit"]:
            return mark_staged()
        if args[:1] == ["--pre-push"]:
            return report(commits_to_push(sys.stdin.read()))
        if args[:1] == ["--commit-msg"] and len(args) == 2:
            return report_staged(args[1])
        return report([commits_in(*args) if args else commits_in("HEAD", "--not", "--remotes")])
    except subprocess.CalledProcessError as e:
        print(f"团队角色闸门：git 命令失败：{' '.join(e.cmd)}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
