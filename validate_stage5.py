# -*- coding: utf-8 -*-
"""阶段五静态校验：无本机 Swift 编译器时尽量提前发现 Codemagic 编译失败点。
阶段五改动：歌词居中滚动、前奏准备提示 + 跳过前奏、分享强制 MP3（内置 LAME）。
"""
import os, re, sys, glob

ROOT = os.path.dirname(os.path.abspath(__file__))
PBX = os.path.join(ROOT, "EarbackPOC.xcodeproj", "project.pbxproj")
errors, warns = [], []

SWIFTS = [
    "AppDelegate.swift", "SceneDelegate.swift", "ViewController.swift",
    "RemoteIOEngine.swift", "MusicAPI.swift", "MediaStore.swift", "AudioTools.swift",
    "MP3Encoder.swift", "PlayerViewController.swift", "HomeViewController.swift",
    "SearchViewController.swift", "ProfileViewController.swift", "RecordingKit.swift",
    "ScoreEngine.swift", "SelectedStore.swift", "LibraryViewController.swift",
    "TakeEditorViewController.swift",
    "VocalFX.swift", "PitchEngine.swift", "KeyShifter.swift", "ExportKit.swift", "FaderDrawer.swift",
]

def check_brackets(path):
    s = open(path, encoding="utf-8").read()
    stack, i, n, line = [], 0, len(s), 1
    pairs = {')': '(', ']': '[', '}': '{'}
    in_str = False; in_line_comment = False; in_block = 0
    while i < n:
        c = s[i]; nxt = s[i + 1] if i + 1 < n else ''
        if c == '\n':
            line += 1; in_line_comment = False
        if in_line_comment:
            i += 1; continue
        if in_block > 0:
            if c == '/' and nxt == '*': in_block += 1; i += 2; continue
            if c == '*' and nxt == '/': in_block -= 1; i += 2; continue
            i += 1; continue
        if in_str:
            if c == '\\': i += 2; continue
            if c == '"': in_str = False
            i += 1; continue
        if c == '/' and nxt == '/': in_line_comment = True; i += 2; continue
        if c == '/' and nxt == '*': in_block = 1; i += 2; continue
        if c == '"': in_str = True; i += 1; continue
        if c in '([{': stack.append((c, line))
        elif c in ')]}':
            if not stack or stack[-1][0] != pairs[c]:
                errors.append(f"{os.path.basename(path)}: 第{line}行括号不匹配，遇到 {c}"); return
            stack.pop()
        i += 1
    if stack:
        errors.append(f"{os.path.basename(path)}: 有 {len(stack)} 个未闭合括号，最后在第{stack[-1][1]}行")

# 1. Swift 存在 + 括号
for f in SWIFTS:
    p = os.path.join(ROOT, f)
    if not os.path.exists(p): errors.append(f"缺少文件: {f}")
    else: check_brackets(p)

# 2. LAME 资源存在
for rel in ["lame/config.h", "lame/include/lame.h", "lame/libmp3lame/lame.c",
            "lame/libmp3lame/util.h", "EarbackPOC-Bridging-Header.h"]:
    if not os.path.isfile(os.path.join(ROOT, rel)): errors.append(f"缺少 LAME/桥接文件: {rel}")
cs = sorted(os.path.basename(f) for f in glob.glob(os.path.join(ROOT, "lame/libmp3lame/*.c")))
if len(cs) != 19: errors.append(f"LAME C 源文件数异常: {len(cs)}（应为 19，已排除 mpglib_interface.c）")
if any("mpglib_interface" in c for c in cs): errors.append("不应包含 mpglib_interface.c（解码器用不到）")
config = open(os.path.join(ROOT, "lame/config.h"), encoding="utf-8").read()
if "typedef float ieee754_float32_t;" not in config: errors.append("lame/config.h 缺少 ieee754_float32_t 定义")
if "HAVE_MPGLIB" in config or "DECODE_ON_THE_FLY" in config: errors.append("lame/config.h 不应开启 MPGLIB/DECODE_ON_THE_FLY")

# 3. pbxproj 注册（Swift + C）
pbx = open(PBX, encoding="utf-8").read()
for f in SWIFTS:
    if len(re.findall(re.escape(f) + r' in Sources', pbx)) < 1: errors.append(f"pbxproj: {f} 未在 Sources 注册")
    if len(re.findall(re.escape(f) + r' \*/ = \{isa = PBXFileReference', pbx)) < 1: errors.append(f"pbxproj: {f} 无 PBXFileReference")
    if len(re.findall(r'/\* ' + re.escape(f) + r' \*/,', pbx)) < 1: errors.append(f"pbxproj: {f} 不在 PBXGroup")
for c in cs:
    if f"{c} in Sources" not in pbx: errors.append(f"pbxproj: {c} 未在 Sources 注册")
    if f'lame/libmp3lame/{c}' not in pbx: errors.append(f"pbxproj: {c} 路径引用缺失")
for k in ['SWIFT_OBJC_BRIDGING_HEADER = "EarbackPOC-Bridging-Header.h";',
          '"$(SRCROOT)/lame/include"', '"$(SRCROOT)/lame"', '"HAVE_CONFIG_H=1"']:
    if pbx.count(k) < 2: errors.append(f"pbxproj 构建设置缺失/仅一处: {k}")
if pbx.count("SWIFT_OBJC_BRIDGING_HEADER") != 2: errors.append("SWIFT_OBJC_BRIDGING_HEADER 应同时配置 Debug 与 Release")

# 4. 关键实现
all_swift = "\n".join(open(os.path.join(ROOT, f), encoding="utf-8").read() for f in SWIFTS)
for typ in ["enum MP3Encoder", "final class PlayerViewController", "enum RecordingStore", "final class TakeEditorViewController"]:
    if typ not in all_swift: errors.append(f"缺少类型定义: {typ}")
for ref in ["lame_encode_buffer_ieee_float", "lame_encode_flush", "lame_init_params",
            "MP3Encoder.encode(", "RecordingStore.padLeadingSilence(", "RecordingStore.ensureMP3(",
            "mix.mp3", "跳过前奏", "前奏中", "准备开唱", "skipIntroTapped", "prerollTick",
            "label.convert(CGPoint(x: label.bounds.midX, y: label.bounds.midY), to: stackView)"]:
    if ref not in all_swift: errors.append(f"关键实现缺失: {ref}")
if "if writeM4A" in all_swift: errors.append("exportMix 仍在使用 M4A")
if re.search(r'\.countdown\b', all_swift): errors.append("残留旧 .countdown 状态")
if "countdownTimer" in all_swift or "countdownLeft" in all_swift: errors.append("残留旧倒计时变量")
# 分享路径不得直接分享非 mp3
if "RecordingStore.shareableURL" in all_swift:
    warns.append("仍有 shareableURL 引用（会优先 MP3，但请确认调用点已用 ensureMP3/导出 MP3）")

# 5. selector 对应
for f in SWIFTS:
    s = open(os.path.join(ROOT, f), encoding="utf-8").read()
    for sel in set(re.findall(r'#selector\(([A-Za-z0-9_]+)\)', s)):
        if not re.search(r'@objc\s+(?:private\s+)?func\s+' + re.escape(sel) + r'\s*\(', s):
            errors.append(f"{f}: #selector({sel}) 找不到 @objc func {sel}")

# 6. 重复类型名
names = re.findall(r'(?:final\s+)?(?:class|struct|enum)\s+([A-Za-z_][A-Za-z0-9_]*)', all_swift)
seen = {}
for n in names: seen[n] = seen.get(n, 0) + 1
dup = [k for k, v in seen.items() if v > 1]
if dup: warns.append(f"重名类型（可能冲突）: {dup}")

# 7. pbxproj ID 唯一性（所有自定义前缀 A0/B0）
defs = re.findall(r'^\s*([A-Z][0-9A-Fa-f]{23})\b.*isa = PBX(BuildFile|FileReference)', pbx, re.M)
dids = [d[0] for d in defs]
dupd = sorted({i for i in dids if dids.count(i) > 1})
if dupd: errors.append(f"pbxproj 重复定义 ID: {dupd}")

print("=" * 60)
print("阶段五静态校验结果")
print("=" * 60)
if errors:
    print(f"\n[错误 {len(errors)}]")
    for e in errors: print("  ✗", e)
else:
    print("\n✓ 无致命错误")
if warns:
    print(f"\n[警告 {len(warns)}]")
    for w in warns: print("  !", w)
print(f"\nSwift: {len(SWIFTS)} · LAME C: {len(cs)} · pbxproj: {len(pbx)} 字节")
sys.exit(1 if errors else 0)
