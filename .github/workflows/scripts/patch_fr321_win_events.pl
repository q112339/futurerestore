# Patch Build_321 futurerestore.cpp for unreliable libusb hotplug events on Windows.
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
                  "Device did not disconnect. Possibly invalid iBSS. Make sure the device is in pwnDFU (checkm8) with Zadig WinUSB/libusbK driver; reset and try again");
NEW
chomp $new;
replace_once(\$s, $old, $new, 'iBSS disconnect');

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
print "patched iBSS Windows event probing\n";
