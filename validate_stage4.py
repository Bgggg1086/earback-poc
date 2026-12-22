# -*- coding: utf-8 -*-
"""阶段四静态校验：无本机 Swift 编译器时尽量提前发现 Codemagic 编译失败点。
检查：括号配对（字符串/注释感知）、pbxproj 四区注册、类型定义、selector 定义、残留旧接口。
"""
import os, re, sys

ROOT = os.path.dirname(os.path.abspath(__file__))
PBX = os.path.join(ROOT, "EarbackPOC.xcodeproj", "project.pbxproj")
errors = []
warns = []

SWIFTS = [
    "AppDelegate.swift", "SceneDelegate.swift", "ViewController.swift",
    "RemoteIOEngine.swift", "MusicAPI.swift", "MediaStore.swift", "AudioTools.swift",
    "PlayerViewController.swift", "HomeViewController.swift", "SearchViewController.swift",
    "ProfileViewController.swift", "RecordingKit.swift", "ScoreEngine.swift",
    "SelectedStore.swift", "LibraryViewController.swift", "TakeEditorViewController.swift",
]


def check_brackets(path):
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
        nxt = s[i + 1] if i + 1 < n else ''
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


# 1. 文件存在 + 括号
for f in SWIFTS:
    p = os.path.join(ROOT, f)
    if not os.path.exists(p):
        errors.append(f"缺少文件: {f}")
    else:
        check_brackets(p)

# 2. pbxproj 注册
pbx = open(PBX, encoding="utf-8").read()
for f in SWIFTS:
    n_build = len(re.findall(re.escape(f) + r' in Sources', pbx))
    n_ref = len(re.findall(re.escape(f) + r' \*/ = \{isa = PBXFileReference', pbx))
    n_group = len(re.findall(r'/\* ' + re.escape(f) + r' \*/,', pbx))
    if n_build < 1:
        errors.append(f"pbxproj: {f} 未在 Sources 注册")
    if n_ref < 1:
        errors.append(f"pbxproj: {f} 未定义 PBXFileReference")
    if n_group < 1:
        errors.append(f"pbxproj: {f} 未在 PBXGroup children 中")

# 3. 关键类型
all_swift = "\n".join(open(os.path.join(ROOT, f), encoding="utf-8").read()
                      for f in SWIFTS if os.path.exists(os.path.join(ROOT, f)))
for typ in ["struct SongSources", "enum AccIndex", "final class MediaStore", "final class FileDownloader",
            "enum AudioIO", "final class TakeMixPlayer", "final class TakeEditorViewController",
            "final class LineEditorCell", "final class RecGroupCell", "final class VocalRecorder",
            "enum RecordingStore", "struct TakeMeta", "final class ScoreEngine",
            "final class SelectedSongsViewController", "final class RecordedSongsViewController",
            "final class TakeListViewController", "final class PlayerViewController"]:
    if typ not in all_swift:
        errors.append(f"缺少类型定义: {typ}")

# 4. 旧接口不得残留
for bad in ["PlayResult", "api.play(song:", "currentInfo", "handle(info)"]:
    if bad in all_swift:
        errors.append(f"残留旧接口引用: {bad}")

# 5. selector 必须有对应 @objc 方法（按文件检查）
for f in SWIFTS:
    p = os.path.join(ROOT, f)
    if not os.path.exists(p):
        continue
    s = open(p, encoding="utf-8").read()
    sels = set(re.findall(r'#selector\(([A-Za-z0-9_]+)\)', s))
    for sel in sels:
        if not re.search(r'@objc\s+(?:private\s+)?func\s+' + re.escape(sel) + r'\s*\(', s):
            errors.append(f"{f}: #selector({sel}) 找不到 @objc func {sel}")

# 6. 关键调用点存在
for ref in ["MediaStore.shared.prepare(", "MediaStore.shared.stats()", "MediaStore.shared.clearAll()",
            "TakeEditorViewController(meta:", "RecordingStore.sliceIntoSegments(", "RecordingStore.assembleWorkVocal(",
            "AudioIO.exportMix(", "AudioIO.convertTo48kCAF(", "ServerConfig.migrateIfNeeded()",
            "AccIndex.loadFromDisk()", "AccIndex.mergeOne("]:
    if ref not in all_swift:
        errors.append(f"关键调用缺失: {ref}")

# 7. 重复类/结构体名
names = re.findall(r'(?:final\s+)?(?:class|struct|enum)\s+([A-Za-z_][A-Za-z0-9_]*)', all_swift)
seen = {}
for n in names:
    seen[n] = seen.get(n, 0) + 1
dup = [k for k, v in seen.items() if v > 1]
if dup:
    warns.append(f"重名类型（可能冲突）: {dup}")

# 8. pbxproj ID 唯一性
ids = re.findall(r'\bA0[0-9A-Fa-f]{22}\b', pbx)
dups = {i for i in ids if ids.count(i) > 1}
# 每个 ID 在定义和引用中各出现，属正常；只提示真正重复定义
defs = re.findall(r'^\s*(A0[0-9A-Fa-f]{22})\b.*isa = PBX(BuildFile|FileReference)', pbx, re.M)
dids = [d[0] for d in defs]
dupd = {i for i in dids if dids.count(i) > 1}
if dupd:
    errors.append(f"pbxproj 重复定义 ID: {sorted(dupd)}")

print("=" * 60)
print("阶段四静态校验结果")
print("=" * 60)
if errors:
    print(f"\n[错误 {len(errors)}]")
    for e in errors:
        print("  ✗", e)
else:
    print("\n✓ 无致命错误")
if warns:
    print(f"\n[警告 {len(warns)}]")
    for w in warns:
        print("  !", w)
print(f"\nSwift 文件: {len(SWIFTS)} · pbxproj: {len(pbx)} 字节")
sys.exit(1 if errors else 0)
