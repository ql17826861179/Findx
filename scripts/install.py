#!/usr/bin/env python3
"""Install one signed Findx.app at a fixed path; stage and rollback only in /tmp."""
from datetime import datetime
from pathlib import Path
import os, plistlib, shutil, subprocess, tempfile

ROOT = Path(__file__).resolve().parent.parent
TARGET = Path('/Applications/Findx.app')
BUNDLE_ID = 'com.levyqian.Findx'

def run(*args):
    return subprocess.run(args, check=True, text=True, capture_output=True).stdout.strip()

def identity(app):
    with (app / 'Contents/Info.plist').open('rb') as stream:
        return plistlib.load(stream).get('CFBundleIdentifier')

def install():
    if TARGET.exists():
        if identity(TARGET) != BUNDLE_ID:
            raise SystemExit('目标路径的 Bundle ID 不匹配，未作任何替换。')
        run('/usr/bin/codesign', '--verify', '--deep', '--strict', str(TARGET))
        processes = subprocess.run(['/usr/bin/pgrep', '-f', '^/Applications/Findx.app/Contents/MacOS/Findx'], capture_output=True, text=True)
        if processes.returncode == 0:
            raise SystemExit('Findx 正在运行，请先等待文件任务完成并正常退出，再原位更新。')
    binary = ROOT / '.build/out/Products/Release/Findx'
    if not binary.is_file():
        raise SystemExit('请先运行 scripts/build.sh。')
    with tempfile.TemporaryDirectory(prefix='Findx-install-') as temp:
        work = Path(temp)
        staged = work / 'Findx.app'
        contents = staged / 'Contents'
        resources = contents / 'Resources'
        helpers = contents / 'Helpers'
        (contents / 'MacOS').mkdir(parents=True)
        resources.mkdir(); helpers.mkdir()
        shutil.copy2(binary, contents / 'MacOS/Findx')
        for file in (ROOT / '.build/icon-catalog').iterdir():
            if file.is_file(): shutil.copy2(file, resources / file.name)
        for helper in ('rclone', '7zz'):
            origin = Path('/opt/homebrew/bin') / helper
            if not origin.exists(): raise SystemExit(f'缺少传输／归档引擎：{helper}')
            if helper == '7zz': origin = Path('/opt/homebrew/Cellar/sevenzip/26.06_1/libexec/7zz')
            shutil.copy2(origin.resolve(), helpers / helper)
            run('/usr/bin/codesign', '--force', '--sign', '-', str(helpers / helper))
        for doc in ('QSPACE-RESEARCH.md', 'USER-GUIDE.md', 'PERFORMANCE.md', 'THIRD-PARTY-NOTICES.md'):
            source = ROOT / 'docs' / doc
            if source.exists(): shutil.copy2(source, resources / doc)
        sdef = ROOT / 'Resources/Findx.sdef'
        if sdef.exists(): shutil.copy2(sdef, resources / 'Findx.sdef')
        for source_name, destination_name in [('License.txt', '7zip-License.txt'), ('copying.txt', '7zip-LGPL.txt')]:
            source = Path('/opt/homebrew/Cellar/sevenzip/26.06_1') / source_name
            shutil.copy2(source, resources / destination_name)
        for package, source_name, destination_name in [('swift-markdown', 'LICENSE.txt', 'SwiftMarkdown-License.txt'), ('swift-markdown', 'NOTICE.txt', 'SwiftMarkdown-Notice.txt'), ('swift-cmark', 'COPYING', 'cmark-License.txt')]:
            shutil.copy2(ROOT / '.build/checkouts' / package / source_name, resources / destination_name)
        info = {
            'CFBundleName': 'Findx', 'CFBundleDisplayName': 'Findx',
            'CFBundleIdentifier': BUNDLE_ID, 'CFBundleExecutable': 'Findx',
            'CFBundlePackageType': 'APPL', 'CFBundleShortVersionString': '1.0',
            'CFBundleVersion': datetime.now().strftime('%Y%m%d%H%M%S'), 'LSMinimumSystemVersion': '26.0',
            'NSHighResolutionCapable': True, 'NSPrincipalClass': 'NSApplication',
            'NSHumanReadableCopyright': '© 2026 Findx. Original application and icon.',
            'NSLocalNetworkUsageDescription': 'Findx 需要连接您选择的局域网文件服务器。',
            'NSDesktopFolderUsageDescription': '浏览和管理您在 Findx 中选择的桌面文件。',
            'NSDocumentsFolderUsageDescription': '浏览和管理您在 Findx 中选择的文稿文件。',
            'NSDownloadsFolderUsageDescription': '浏览和管理您在 Findx 中选择的下载文件。',
            'NSRemovableVolumesUsageDescription': '浏览和管理您在 Findx 中选择的移动磁盘文件。',
            'NSNetworkVolumesUsageDescription': '浏览和管理您在 Findx 中选择的网络磁盘文件。',
            'CFBundleIconFile': 'Findx', 'CFBundleIconName': 'Findx',
            'NSAppleScriptEnabled': True,
            'OSAScriptingDefinition': 'Findx.sdef',
            'NSServices': [
                {'NSMenuItem': {'default': title}, 'NSMessage': 'findxFiles', 'NSPortName': 'Findx',
                 'NSUserData': action, 'NSSendTypes': ['public.file-url', 'NSFilenamesPboardType']}
                for action, title in [
                    ('open', '在 Findx 中打开'),
                    ('stash', '添加到 Findx 暂存架'),
                    ('hash', '使用 Findx 比较哈希值'),
                    ('rename', '使用 Findx 批量重命名'),
                    ('archive', '使用 Findx 压缩与归档')
                ]
            ],
            'CFBundleURLTypes': [{'CFBundleURLName': BUNDLE_ID, 'CFBundleURLSchemes': ['findx']}],
            'CFBundleDocumentTypes': [{'CFBundleTypeName': 'Folder', 'CFBundleTypeRole': 'Viewer', 'LSHandlerRank': 'Alternate', 'LSItemContentTypes': ['public.folder']}],
            'UTExportedTypeDeclarations': [{
                'UTTypeIdentifier': 'com.levyqian.findx.pane-tab',
                'UTTypeDescription': 'Findx Pane Tab',
                'UTTypeConformsTo': ['public.data'],
                'UTTypeTagSpecification': {}
            }]
        }
        with (contents / 'Info.plist').open('wb') as stream:
            plistlib.dump(info, stream)
        (contents / 'PkgInfo').write_bytes(b'APPL????')
        run('/usr/bin/codesign', '--force', '--sign', '-', '--identifier', BUNDLE_ID, str(staged))
        run('/usr/bin/codesign', '--verify', '--deep', '--strict', str(staged))
        if identity(staged) != BUNDLE_ID: raise SystemExit('暂存应用标识校验失败。')
        # Retain the existing app only for rollback within this temporary transaction.
        previous = work / 'previous'
        had_previous = TARGET.exists()
        if had_previous: shutil.move(TARGET, previous)
        try:
            shutil.move(staged, TARGET)
            run('/usr/bin/codesign', '--verify', '--deep', '--strict', str(TARGET))
        except BaseException:
            if TARGET.exists(): shutil.rmtree(TARGET)
            if had_previous: shutil.move(previous, TARGET)
            raise
    os.utime(TARGET, None)
    run('/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister', '-f', str(TARGET))
    print(f'已安装：{TARGET}\nBundle ID：{BUNDLE_ID}\n签名校验通过；临时目录已清理。')

if __name__ == '__main__': install()
