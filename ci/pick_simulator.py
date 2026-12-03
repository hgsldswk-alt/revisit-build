'''Pick an available iPhone simulator, favoring a Pro Max for App Store captures.'''
import json
import sys

prefer_max = '--promax' in sys.argv
candidates = []
for runtime, devices in json.load(sys.stdin)['devices'].items():
    if 'iOS-' not in runtime:
        continue
    version = tuple(int(part) for part in runtime.rsplit('iOS-', 1)[-1].split('-') if part.isdigit())
    for device in devices:
        name = device.get('name', '')
        if device.get('isAvailable') and name.startswith('iPhone'):
            candidates.append((version, prefer_max and 'Pro Max' in name, name, device['udid']))
if not candidates:
    sys.exit('没有可用的 iPhone 模拟器')
_, _, name, identifier = max(candidates)
print('选用：', name, file=sys.stderr)
print(identifier)
