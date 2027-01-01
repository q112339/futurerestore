# Patch futurerestore v2.0.0 (Build_321) for Windows:
# 1) auto-detect pwned DFU (kDFU via kloader+pwnediBSS OR checkm8) from USB serial;
# 2) port the tolerant classic-engine boot flow: Windows WinUSB/libusbK drops
#    libusb hotplug events, so probe instead of hard-failing on disconnect/reconnect,
#    and retry dfu_client_new / recovery_client_new like ClassicRestore does;
# 3) idevicerestore's recovery_enter_restore() waits 30s on the same hotplug event
#    before 'bootx'; tolerate its timeout and let restore_device() reconnect via usbmuxd;
# 4) the restore-mode wait (180s) uses the same hotplug event; probe and continue;
# 5) restore_open_with_timeout() polls usbmuxd for the restored service (Windows
#    reports the restore-mode PID as RECOVERY in libirecovery, and the service only
#    appears a few seconds after bootx -> poll like the classic engine).
use strict;
use warnings;

my $p = 'fr321/src/futurerestore.cpp';
open my $in, '<:raw', $p or die "cannot read $p: $!";
local $/;
my $s = <$in>;
close $in;

sub replace_once {
    my ($sref, $old, $new, $label) = @_;
    my $i = index($$sref, $old);
    die "patch failed: $label (pattern not found)\n" if $i < 0;
    substr($$sref, $i, length($old), $new);
}

# ---- 1. auto-detect kDFU / checkm8 from USB serial ----
my $old0 = <<'OLD0';
    getDeviceMode(false);
    info("Found device in %s mode\n", _client->mode->string);
OLD0
chomp $old0;
my $new0 = <<'NEW0';
    getDeviceMode(false);
    info("Found device in %s mode\n", _client->mode->string);

#ifdef HAVE_LIBIPATCHER
    // Auto-detect pwned DFU from the USB serial string: works for both
    // kDFU (kloader + pwnediBSS) and checkm8 (ipwndfu), no manual mode flag.
    const char *pwnSerial = NULL;
    irecv_client_t pwnProbe = NULL;
    if (_client->mode == MODE_DFU) {
        if (_client->dfu && _client->dfu->client) {
            const struct irecv_device_info *pwnInfo = irecv_get_device_info(_client->dfu->client);
            if (pwnInfo && pwnInfo->serial_string) pwnSerial = pwnInfo->serial_string;
        }
        if (!pwnSerial && irecv_open_with_ecid(&pwnProbe, 0) == IRECV_E_SUCCESS && pwnProbe) {
            const struct irecv_device_info *pwnInfo = irecv_get_device_info(pwnProbe);
            if (pwnInfo && pwnInfo->serial_string) pwnSerial = pwnInfo->serial_string;
        }
        if (pwnSerial && strstr(pwnSerial, "PWND:")) {
            _isPwnDfu = true;
            _enterPwnRecoveryRequested = true;
            info("[AUTO] pwned DFU detected (%s): %s\n",
                 strstr(pwnSerial, "checkm8") ? "checkm8" : "kDFU/Odysseus", pwnSerial);
        } else {
            info("[AUTO] plain DFU detected%s; device is NOT pwned yet (enter kDFU via kloader+pwnediBSS or checkm8 via ipwndfu first)\n",
                 pwnSerial ? "" : " (serial unavailable)");
        }
        if (pwnProbe) irecv_close(pwnProbe);
    }
#endif
NEW0
chomp $new0;
replace_once(\$s, $old0, $new0, 'auto-detect pwned DFU');

# ---- 2. iBSS handoff: tolerant Windows flow (classic engine behaviour) ----
my $old1 = <<'OLD1';
        info("Booting iBSS, waiting for device to disconnect...\n");
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);

        retassure(((_client->mode == MODE_UNKNOWN) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not disconnect. Possibly invalid iBSS. Reset device and try again");
        info("Booting iBSS, waiting for device to reconnect...\n");
    }
    bool dfu = false;
    if ((_client->device->chip_id >= 0x7000 && _client->device->chip_id <= 0x8004) ||
        (_client->device->chip_id >= 0x8900 && _client->device->chip_id <= 0x8965)) {
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);
        retassure(((_client->mode == MODE_DFU) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not reconnect. Possibly invalid iBSS. Reset device and try again");
        if (_client->build_major > 8) {
            mutex_unlock(&_client->device_event_mutex);
            getDeviceMode(true);
            retassure(((dfu_client_new(_client) == IRECV_E_SUCCESS) || (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Failed to connect to device in DFU Mode!");
OLD1
chomp $old1;
my $new1 = <<'NEW1';
        info("Booting iBSS, waiting for device to disconnect...\n");
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 2000);
        if (_client->mode != MODE_UNKNOWN) {
            // Windows WinUSB/libusbK may drop hotplug events; probe and carry on
            // (classic 32-bit engine sends iBSS then iBEC without waiting).
            mutex_unlock(&_client->device_event_mutex);
            int probedMode = getDeviceMode(true);
            info("iBSS disconnect event not delivered; active device probe result=%d (continuing)\n", probedMode);
            mutex_lock(&_client->device_event_mutex);
        }
        info("Booting iBSS, waiting for device to reconnect...\n");
    }
    bool dfu = false;
    if ((_client->device->chip_id >= 0x7000 && _client->device->chip_id <= 0x8004) ||
        (_client->device->chip_id >= 0x8900 && _client->device->chip_id <= 0x8965)) {
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 2000);
        if (_client->mode != MODE_DFU) {
            mutex_unlock(&_client->device_event_mutex);
            getDeviceMode(true);
            mutex_lock(&_client->device_event_mutex);
        }
        if (_client->build_major > 8) {
            mutex_unlock(&_client->device_event_mutex);
            // Retry connection instead of hard-failing on a missed hotplug event.
            int dres = -1;
            for (int dtry = 0; dtry < 20; dtry++) {
                getDeviceMode(true);
                dres = dfu_client_new(_client);
                if (dres == IRECV_E_SUCCESS) break;
                sleep(1);
            }
            retassure((dres == IRECV_E_SUCCESS), "Failed to connect to device in DFU Mode!");
NEW1
chomp $new1;
replace_once(\$s, $old1, $new1, 'iBSS tolerant handoff');

# ---- 3. iBEC handoff: same tolerant flow ----
my $old2 = <<'OLD2';
            info("Booting iBEC, waiting for device to disconnect...\n");
            cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);

#if __aarch64__
            retassure(((_client->mode == MODE_UNKNOWN) || (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Device did not disconnect. Possibly invalid iBEC. If you're using a USB-C to Lightning cable, switch to USB-A to Lightning (see issue #67)");
#else
            retassure(((_client->mode == MODE_UNKNOWN) || (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Device did not disconnect. Possibly invalid iBEC. Reset device and try again");
#endif
            info("Booting iBEC, waiting for device to reconnect...\n");
            cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);
#if __aarch64__
            retassure(((_client->mode == MODE_RECOVERY) || (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Device did not reconnect. Possibly invalid iBEC. If you're using a USB-C to Lightning cable, switch to USB-A to Lightning (see issue #67)");
#else
            retassure(((_client->mode == MODE_RECOVERY) || (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Device did not reconnect. Possibly invalid iBEC. Reset device and try again");
#endif
            mutex_unlock(&_client->device_event_mutex);
            getDeviceMode(true);
            retassure(((recovery_client_new(_client) == IRECV_E_SUCCESS) ||
                       (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Failed to connect to device in Recovery Mode!");
OLD2
chomp $old2;
my $new2 = <<'NEW2';
            info("Booting iBEC, waiting for device to disconnect...\n");
            cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 2000);
            if (_client->mode != MODE_UNKNOWN) {
                mutex_unlock(&_client->device_event_mutex);
                int probedMode = getDeviceMode(true);
                info("iBEC disconnect event not delivered; active device probe result=%d (continuing)\n", probedMode);
                mutex_lock(&_client->device_event_mutex);
            }
            info("Booting iBEC, waiting for device to reconnect...\n");
            cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 2000);
            if (_client->mode != MODE_RECOVERY) {
                mutex_unlock(&_client->device_event_mutex);
                getDeviceMode(true);
                mutex_lock(&_client->device_event_mutex);
            }
            mutex_unlock(&_client->device_event_mutex);
            int rres = -1;
            for (int rtry = 0; rtry < 20; rtry++) {
                getDeviceMode(true);
                rres = recovery_client_new(_client);
                if (rres == IRECV_E_SUCCESS) break;
                sleep(1);
            }
            retassure((rres == IRECV_E_SUCCESS), "Failed to connect to device in Recovery Mode!");
NEW2
chomp $new2;
replace_once(\$s, $old2, $new2, 'iBEC tolerant handoff');

# ---- 4. recovery_enter_restore timeout on Windows event loss ----
my $old3 = <<'OLD3';
        retassure(!recovery_enter_restore(client, build_identity), "ERROR: Unable to place device into restore mode\n");
OLD3
chomp $old3;
my $new3 = <<'NEW3';
        int rr = recovery_enter_restore(client, build_identity);
        if (rr != 0) {
            // Windows libusb hotplug event may be lost after 'bootx'; restore_device()
            // below reconnects via usbmuxd, so continue instead of aborting here.
            info("[WARN] recovery_enter_restore returned %d; continuing to restore_device\n", rr);
        }
NEW3
chomp $new3;
replace_once(\$s, $old3, $new3, 'recovery_enter_restore tolerant');

# ---- 5. restore-mode wait: probe instead of hard-failing on hotplug event loss ----
my $old4 = <<'OLD4';
    mutex_lock(&client->device_event_mutex);
    debug("Waiting for device to enter restore mode...\n");
    cond_wait_timeout(&client->device_event_cond, &client->device_event_mutex, 180000);
    retassure((client->mode == MODE_RESTORE || (mutex_unlock(&client->device_event_mutex), 0)),
              "Unable to place device into restore mode");
    mutex_unlock(&client->device_event_mutex);
OLD4
chomp $old4;
my $new4 = <<'NEW4';
    mutex_lock(&client->device_event_mutex);
    debug("Waiting for device to enter restore mode...\n");
    cond_wait_timeout(&client->device_event_cond, &client->device_event_mutex, 2000);
    if (client->mode != MODE_RESTORE) {
        // Windows: libusb hotplug events are unreliable and libirecovery reports the
        // restore-mode PID as RECOVERY, so don't block 180s here. restore_device()
        // now polls usbmuxd for the restored service instead.
        mutex_unlock(&client->device_event_mutex);
        int probedMode = getDeviceMode(true);
        info("Restore-mode event not delivered; active device probe result=%d (continuing to restore_device, polling usbmuxd)\n", probedMode);
        mutex_lock(&client->device_event_mutex);
    }
    mutex_unlock(&client->device_event_mutex);
NEW4
chomp $new4;
replace_once(\$s, $old4, $new4, 'restore-mode tolerant wait');

# ---- 6. restore_open_with_timeout: poll usbmuxd for the restored service ----
# After 'bootx' the device re-enumerates as the restore-mode PID (which
# libirecovery reports as RECOVERY) and only shows up in usbmuxd a few seconds
# later. The classic engine looped "Waiting for device..." on usbmuxd; newer
# idevicerestore (which we build from the submodule) tries once and fails with
# "Unable to connect to device in restore mode". Poll up to 180s instead.
my $rp = 'fr321/external/idevicerestore/src/restore.c';
open my $rin, '<:raw', $rp or die "cannot read $rp: $!";
my $r = <$rin>;
close $rin;

my $rpat = qr/if \(!restore_is_current_device\(client, client->udid\)\) \{\s*error\("ERROR: Unable to connect to device in restore mode\\n"\);\s*return -1;\s*\}/;
my $rcount = () = ($r =~ /$rpat/g);
if ($rcount != 1) { die "patch failed: restore_open_with_timeout block (found $rcount)\n"; }
my $rnew = "\tif (!restore_is_current_device(client, client->udid)) {\n"
         . "\t\t// Windows: restore-mode hotplug events are unreliable; the restored\n"
         . "\t\t// service appears in usbmuxd some seconds after 'bootx'. Poll like the\n"
         . "\t\t// classic engine (\"Waiting for device...\") instead of failing once.\n"
         . "\t\tint restore_wait = 0;\n"
         . "\t\twhile (restore_wait < 180 && !restore_is_current_device(client, client->udid)) {\n"
         . "\t\t\tif ((restore_wait % 5) == 0) {\n"
         . "\t\t\t\tinfo(\"Waiting for device to enter restore mode...\\n\");\n"
         . "\t\t\t}\n"
         . "\t\t\tsleep(1);\n"
         . "\t\t\trestore_wait++;\n"
         . "\t\t}\n"
         . "\t\tif (!restore_is_current_device(client, client->udid)) {\n"
         . "\t\t\terror(\"ERROR: Unable to connect to device in restore mode\\n\");\n"
         . "\t\t\treturn -1;\n"
         . "\t\t}\n"
         . "\t}";
$r =~ s/$rpat/$rnew/;
open my $rout, '>:raw', $rp or die "cannot write $rp: $!";
print $rout $r;
close $rout;
print "patched idevicerestore restore_open_with_timeout (usbmuxd poll)\n";

open my $out, '>:raw', $p or die "cannot write $p: $!";
print $out $s;
close $out;
print "patched v2.0.0 Windows tolerant boot flow\n";
