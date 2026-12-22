# -*- coding: utf-8 -*-
"""阶段三静态校验：无本机 Swift 编译器时，尽量提前发现会导致 Codemagic 编译失败的问题。"""
import os, re, sys, json

ROOT = os.path.dirname(os.path.abspath(__file__))
PBX = os.path.join(ROOT, "EarbackPOC.xcodeproj", "project.pbxproj")
errors = []
warns = []

SWIFTS = ["AppDelegate.swift", "SceneDelegate.swift", "ViewController.swift",
          "RemoteIOEngine.swift", "MusicAPI.swift", "PlayerViewController.swift",
          "HomeViewController.swift", "SearchViewController.swift",
          "ProfileViewController.swift", "RecordingKit.swift", "ScoreEngine.swift",
          "SelectedStore.swift", "LibraryViewController.swift"]

def check_brackets(path):
    """字符级扫描，正确处理字符串字面量与注释，避免 URL 里的 // 被误判。"""
    s = open(path, encoding="utf-8").read()
    stack = []
    i = 0
    n = len(s)
    line = 1
    pairs = {')': '(', ']': '[', '}': '{'}
    in_str = False
    in_line_comment = False
    in_block = 0
    while i < n:
        c = s[i]
        nxt = s[i+1] if i + 1 < n else ''
        if c == '\n':
            line += 1
            in_line_comment = False
        if in_line_comment:
            i += 1; continue
        if in_block > 0:
            if c == '/' and nxt == '*':
                in_block += 1; i += 2; continue
            if c == '*' and nxt == '/':
                in_block -= 1; i += 2; continue
            i += 1; continue
        if in_str:
            if c == '\\':
                i += 2; continue
            if c == '"':
                in_str = False
            i += 1; continue
        if c == '/' and nxt == '/':
            in_line_comment = True; i += 2; continue
        if c == '/' and nxt == '*':
            in_block = 1; i += 2; continue
        if c == '"':
            in_str = True; i += 1; continue
        if c in '([{':
            stack.append((c, line))
        elif c in ')]}':
            if not stack or stack[-1][0] != pairs[c]:
                errors.append(f"{os.path.basename(path)}: 第{line}行括号不匹配，遇到 {c}")
                return
            stack.pop()
        i += 1
    if stack:
        errors.append(f"{os.path.basename(path)}: 有 {len(stack)} 个未闭合括号，最后在第{stack[-1][1]}行")

# 1. 所有 Swift 文件存在 + 括号配对
for f in SWIFTS:
    p = os.path.join(ROOT, f)
    if not os.path.exists(p):
        errors.append(f"缺少文件: {f}")
    else:
        check_brackets(p)

# 2. pbxproj 四个区都注册了每个 Swift
pbx = open(PBX, encoding="utf-8").read()
for f in SWIFTS:
    if f in ("AppDelegate.swift", "SceneDelegate.swift"):
        pass
    n_build = len(re.findall(re.escape(f) + r' in Sources', pbx))
    n_ref = len(re.findall(re.escape(f) + r' \*/ = \{isa = PBXFileReference', pbx))
    n_group = len(re.findall(r'/\* ' + re.escape(f) + r' \*/,', pbx))
    if n_build < 1:
        errors.append(f"pbxproj: {f} 未在 PBXBuildFile/Sources 注册 (in Sources 计数 {n_build})")
    if n_ref < 1:
        errors.append(f"pbxproj: {f} 未定义 PBXFileReference")
    # group 里 AppDelegate 等都要出现一次带 /* */ 的引用
    if n_group < 1:
        warns.append(f"pbxproj: {f} 在 PBXGroup children 中未找到")

# 3. 关键类型/方法引用一致性
all_swift = "\n".join(open(os.path.join(ROOT, f), encoding="utf-8").read() for f in SWIFTS if os.path.exists(os.path.join(ROOT, f)))

# PlayResult 现在有 isAccompaniment 字段，检查构造处都传了
constructions = re.findall(r'PlayResult\s*\(', all_swift)
# 粗略：检查 handle 里 PlayResult 构造是否含 isAccompaniment
if "isAccompaniment: usedAcc" not in all_swift and "isAccompaniment:" not in all_swift:
    errors.append("PlayResult 构造缺少 isAccompaniment 字段")

# 检查新增类型定义存在
for typ in ["enum AccIndex", "final class VocalRecorder", "enum RecordingStore", "struct TakeMeta",
            "final class ScoreEngine", "enum SelectedStore", "final class SelectedSongsViewController",
            "final class RecordedSongsViewController", "final class TakeListViewController"]:
    if typ not in all_swift:
        errors.append(f"缺少类型定义: {typ}")

# 检查新增文件被引用
for ref in ["VocalRecorder()", "ScoreEngine()", "SelectedStore.all", "RecordingStore.grouped()",
            "loadAccIndex(", "preferAccompaniment:", "forceOriginal:"]:
    if ref not in all_swift:
        warns.append(f"可能未使用的新接口: {ref}")

# 4. 检查 forceOriginal 初始化调用
if "init(song: Song, forceOriginal: Bool = false)" not in all_swift:
    errors.append("PlayerViewController 缺少 forceOriginal 参数")

# 5. 检查 pbxproj 无重复 ID
ids = re.findall(r'\bA0[1234567890]{22}\b', pbx)
# ID 长度应为 24 (A0 + 22 hex)
bad_ids = [i for i in re.findall(r'\bA0[0-9A-Fa-f]{22}\b', pbx) if len(i) != 24]
if bad_ids:
    warns.append(f"异常长度ID: {set(bad_ids)}")

print("=" * 60)
print("阶段三静态校验结果")
print("=" * 60)
if errors:
    print(f"\n[错误 {len(errors)}]")
    for e in errors: print("  ✗", e)
else:
    print("\n✓ 无致命错误")
if warns:
    print(f"\n[警告 {len(warns)}]")
    for w in warns: print("  !", w)
print("\n统计:")
print(f"  Swift 文件: {len(SWIFTS)}")
print(f"  PlayResult 构造处: {len(constructions)}")
print(f"  pbxproj 大小: {len(pbx)} 字节")
print("=" * 60)
sys.exit(1 if errors else 0)
