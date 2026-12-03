'''Export the named Revisit XCTest screenshot attachments from an xcresult.'''
import argparse
import json
from pathlib import Path
import re
import shutil
import subprocess

LANGUAGES = ('en', 'zh-Hans', 'zh-Hant', 'ja')
SCREENS = ('01-today', '02-card', '03-inbox', '04-share', '05-milestone')
PAYWALL = 'paid-01-paywall'
EXPECTED = {f'store-{lang}-{screen}' for lang in LANGUAGES for screen in SCREENS} | {PAYWALL}
NAME = re.compile(r'^(' + '|'.join(map(re.escape, sorted(EXPECTED))) + r')(?=[_.]|$)')


def copy_named(folder):
    manifest = folder / 'manifest.json'
    root = folder.resolve()
    entries = json.loads(manifest.read_text(encoding='utf-8'))
    for test in entries:
        for attachment in test.get('attachments', []):
            match = NAME.match(attachment.get('suggestedHumanReadableName', ''))
            if not match:
                continue
            source = (folder / attachment['exportedFileName']).resolve()
            if not source.is_relative_to(root) or source.suffix.lower() != '.png' or not source.is_file():
                continue
            target = folder / (match[1] + '.png')
            if source != target.resolve():
                shutil.copy2(source, target)
    return {name for name in EXPECTED if (folder / (name + '.png')).is_file()}


def main():
    cli = argparse.ArgumentParser(description=__doc__)
    cli.add_argument('result', type=Path)
    cli.add_argument('output', type=Path)
    args = cli.parse_args()
    args.output.mkdir(parents=True, exist_ok=True)
    subprocess.run(['xcrun', 'xcresulttool', 'export', 'attachments', '--path', str(args.result),
                    '--output-path', str(args.output)], check=True)
    found = copy_named(args.output)
    missing = EXPECTED - found
    if missing:
        cli.exit(1, '缺截图：' + ', '.join(sorted(missing)) + '\n')
    print(f'已导出 {len(found)} 张命名截图。')


if __name__ == '__main__':
    main()
