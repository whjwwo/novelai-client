#!/usr/bin/env python3
"""版本号单源校验：pubspec version 与 update_check.dart defaultValue 必须一致，
不一致 CI 失败（0.8.52 更新不弹翻车后立规）。在 build_app 或仓库根均可跑。
支持 Beta 命名 x.y.z-beta.N（pubspec 的 +构建号不参与比对）。"""
import pathlib, re, sys
root = pathlib.Path.cwd()
for cand in (root, root.parent):
    if (cand / 'pubspec.yaml').exists() and (cand / 'lib/update_check.dart').exists():
        root = cand; break
VER = r'([0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)'
pub = re.search(r'(?m)^version:\s*' + VER, (root/'pubspec.yaml').read_text()).group(1)
m = re.search(r"defaultValue:\s*'" + VER + r"'", (root/'lib/update_check.dart').read_text())
code = m.group(1) if m else None
print(f'pubspec={pub} kAppVersion default={code}')
sys.exit(0 if pub == code else 1)
