# Patch futurerestore v2.0.0 (Build_321) for Windows:
# 1) auto-detect pwned DFU mode (kDFU via kloader+pwnediBSS OR checkm8 via ipwndfu)
#    from the USB serial string, so no exploit-specific flag is required;
#    probe both the existing client and a fresh irecv handle (Windows libusb
#    sometimes leaves serial_string empty on the idevicerestore handle);
# 2) Windows WinUSB/libusbK can drop libusb hotplug events -> actively probe the
#    device mode before failing the iBSS boot handoff.
# MSYS2 CLANG64 has perl (base-devel) but no python3, so use perl here.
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

# ---- 2. iBSS disconnect: probe actual device mode on Windows event loss ----
my $old = <<'OLD';
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);

        retassure(((_client->mode == MODE_UNKNOWN) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not disconnect. Possibly invalid iBSS. Reset device and try again");
OLD
chomp $old;
my $new = <<'NEW';
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);

        if (_client->mode != MODE_UNKNOWN) {
            // Windows libusb hotplug event may be lost; probe the actual device mode.
            mutex_unlock(&_client->device_event_mutex);
            int probedMode = getDeviceMode(true);
            info("iBSS disconnect event not delivered; active device probe result=%d\n", probedMode);
            mutex_lock(&_client->device_event_mutex);
        }
        retassure(((_client->mode == MODE_UNKNOWN) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not disconnect. Possibly invalid iBSS. Make sure the device is in pwned DFU (kDFU or checkm8); reset and try again");
NEW
chomp $new;
replace_once(\$s, $old, $new, 'iBSS disconnect');

# ---- 3. iBSS reconnect: same fallback ----
my $old2 = <<'OLD2';
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);
        retassure(((_client->mode == MODE_DFU) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not reconnect. Possibly invalid iBSS. Reset device and try again");
OLD2
chomp $old2;
my $new2 = <<'NEW2';
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);
        if (_client->mode != MODE_DFU) {
            mutex_unlock(&_client->device_event_mutex);
            getDeviceMode(true);
            mutex_lock(&_client->device_event_mutex);
        }
        retassure(((_client->mode == MODE_DFU) || (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Device did not reconnect. Possibly invalid iBSS. Reset device and try again");
NEW2
chomp $new2;
replace_once(\$s, $old2, $new2, 'iBSS reconnect');

open my $out, '>:raw', $p or die "cannot write $p: $!";
print $out $s;
close $out;
print "patched v2.0.0 Windows auto-detect + event probing\n";
