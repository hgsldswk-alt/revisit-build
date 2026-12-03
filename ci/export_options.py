'''Render the app, widget and share extension profile names from environment overrides.'''
import os
from pathlib import Path
import plistlib
import sys

data = plistlib.loads(Path(__file__).with_name('ExportOptions.plist').read_bytes())
data['teamID'] = os.environ['TEAM_ID']
app = os.environ.get('APP_ID', 'com.hgsldswk.revisit')
data['provisioningProfiles'] = {
    app: os.environ.get('APP_PROFILE', 'Revisit AppStore'),
    app + '.widget': os.environ.get('WIDGET_PROFILE', 'Revisit Widget AppStore'),
    app + '.share': os.environ.get('SHARE_PROFILE', 'Revisit Share AppStore'),
}
data['provisioningProfiles'][app + '.share'] = os.environ.get(
    'EXT_SHARE_PROFILE', data['provisioningProfiles'][app + '.share'])
sys.stdout.buffer.write(plistlib.dumps(data))
