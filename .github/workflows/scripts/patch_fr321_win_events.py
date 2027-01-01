# Patch Build_321 futurerestore.cpp for unreliable libusb hotplug events on Windows.
# WinUSB/libusbK often fail to deliver IRECV_DEVICE_REMOVE/ADD notifications, so
# the iBSS boot handoff timed out with "Device did not disconnect" even when the
# device had actually rebooted. Actively probe the device mode before failing.
p = 'fr321/src/futurerestore.cpp'
s = open(p, encoding='utf-8').read()

old = '''        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);

        retassure(((_client->mode == MODE_UNKNOWN) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not disconnect. Possibly invalid iBSS. Reset device and try again");'''
new = '''        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);

        if (_client->mode != MODE_UNKNOWN) {
            // Windows libusb hotplug event may be lost; probe the actual device mode.
            mutex_unlock(&_client->device_event_mutex);
            int probedMode = getDeviceMode(true);
            info("iBSS disconnect event not delivered; active device probe result=%d\n", probedMode);
            mutex_lock(&_client->device_event_mutex);
        }
        retassure(((_client->mode == MODE_UNKNOWN) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not disconnect. Possibly invalid iBSS. Make sure the device is in pwnDFU (checkm8) with Zadig WinUSB/libusbK driver; reset and try again");'''
assert old in s, 'iBSS disconnect block not found'
s = s.replace(old, new, 1)

old2 = '''        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);
        retassure(((_client->mode == MODE_DFU) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not reconnect. Possibly invalid iBSS. Reset device and try again");'''
new2 = '''        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);
        if (_client->mode != MODE_DFU) {
            mutex_unlock(&_client->device_event_mutex);
            getDeviceMode(true);
            mutex_lock(&_client->device_event_mutex);
        }
        retassure(((_client->mode == MODE_DFU) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not reconnect. Possibly invalid iBSS. Reset device and try again");'''
assert old2 in s, 'iBSS reconnect block not found'
s = s.replace(old2, new2, 1)

open(p, 'w', encoding='utf-8').write(s)
print('patched iBSS Windows event probing')
