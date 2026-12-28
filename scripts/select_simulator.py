import json, subprocess
devices = json.loads(subprocess.check_output(['xcrun', 'simctl', 'list', 'devices', 'available', '-j']))['devices']
phones = [d for runtime, items in devices.items() if 'iOS' in runtime for d in items if d.get('isAvailable') and 'iPhone' in d['name']]
if not phones:
    raise SystemExit('No iPhone simulator available')
phones.sort(key=lambda d: ('iPhone 17 Pro' not in d['name'], 'iPhone 16' not in d['name'], d['name']))
print('SIMULATOR_ID=' + phones[0]['udid'])
