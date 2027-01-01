# Patch futurerestore v2.0.0: Windows-tolerant 64-bit pwnDFU paths ONLY.
#
# Scope guard: every pattern below lives inside the `if (_client->image4supported)`
# block (64-bit devices) or the A10/A11 chip branch. The 32-bit (non-Image4)
# boot/handoff code is NOT touched here — it was already made tolerant by
# patch_fr321_win_events.pl and is verified working on real hardware.
#
# What this fixes for 64-bit on Windows (libusb hotplug events are unreliable):
#   1) A10/A11 branch: hard retassure on MODE_RECOVERY after iBSS boot -> probe first.
#   2) Nonce-hax path: iBEC disconnect/reconnect waits -> 2s + probe + continue.
#   3) Single-attempt dfu_client_new / recovery_client_new -> 10x1s retry.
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

# ---- 1. A10/A11 branch: probe instead of hard-failing on hotplug event loss ----
my $old1 = <<'OLD1';
        dfu = true;
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);
#if __aarch64__
OLD1
chomp $old1;
my $new1 = <<'NEW1';
        dfu = true;
        cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 2000);
        if (_client->mode != MODE_RECOVERY) {
            // Windows libusb hotplug events may be lost; probe the actual mode.
            mutex_unlock(&_client->device_event_mutex);
            getDeviceMode(true);
            mutex_lock(&_client->device_event_mutex);
        }
#if __aarch64__
NEW1
chomp $new1;
replace_once(\$s, $old1, $new1, 'A10/A11 reconnect probe');

# ---- 2. nonce-hax path: tolerant iBEC disconnect/reconnect + retry recovery ----
my $old2 = <<'OLD2';
            irecv_usb_control_transfer(_client->dfu->client, 0x21, 1, 0, 0, nullptr, 0, 5000);

            info("Booting iBEC, waiting for device to disconnect...\n");
            cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);
            retassure(((_client->mode == MODE_UNKNOWN) || (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Device did not disconnect. Possibly invalid iBEC. Reset device and try again");
            info("Booting iBEC, waiting for device to reconnect...\n");
            cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 10000);
            retassure(((_client->mode == MODE_RECOVERY) || (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Device did not reconnect. Possibly invalid iBEC. Reset device and try again");
            mutex_unlock(&_client->device_event_mutex);
            getDeviceMode(true);
            retassure(((recovery_client_new(_client) == IRECV_E_SUCCESS) ||
                       (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Failed to connect to device in Recovery Mode after ApNonce hax!");
OLD2
chomp $old2;
my $new2 = <<'NEW2';
            irecv_usb_control_transfer(_client->dfu->client, 0x21, 1, 0, 0, nullptr, 0, 5000);

            info("Booting iBEC, waiting for device to disconnect...\n");
            cond_wait_timeout(&_client->device_event_cond, &_client->device_event_mutex, 2000);
            if (_client->mode != MODE_UNKNOWN) {
                // Windows libusb hotplug events may be lost; probe and carry on.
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
            for (int rtry = 0; rtry < 10; rtry++) {
                getDeviceMode(true);
                rres = recovery_client_new(_client);
                if (rres == IRECV_E_SUCCESS) break;
                sleep(1);
            }
            retassure((rres == IRECV_E_SUCCESS),
                      "Failed to connect to device in Recovery Mode after ApNonce hax!");
NEW2
chomp $new2;
replace_once(\$s, $old2, $new2, 'nonce-hax tolerant iBEC handoff');

# ---- 3. dfu_client_new single attempts (image4supported block only) -> retry ----
my $old3 = <<'OLD3';
            getDeviceMode(true);
            retassure(((dfu_client_new(_client) == IRECV_E_SUCCESS) || (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Failed to connect to device in Recovery Mode!");
OLD3
chomp $old3;
my $new3 = <<'NEW3';
            int dres = -1;
            for (int dtry = 0; dtry < 10; dtry++) {
                getDeviceMode(true);
                dres = dfu_client_new(_client);
                if (dres == IRECV_E_SUCCESS) break;
                sleep(1);
            }
            retassure((dres == IRECV_E_SUCCESS),
                      "Failed to connect to device in Recovery Mode!");
NEW3
chomp $new3;
my $cnt3 = () = ($s =~ /\Q$old3\E/g);
if ($cnt3 != 2) { die "patch failed: dfu_client_new retry (found $cnt3, expected 2)\n"; }
$s =~ s/\Q$old3\E/$new3/g;

# ---- 4. recovery_client_new retries (image4supported block only) ----
# 4a. pre-hax connect (one occurrence, 8-space indent)
my $old4 = <<'OLD4';
        getDeviceMode(true);
        retassure(((recovery_client_new(_client) == IRECV_E_SUCCESS) ||
                   (mutex_unlock(&_client->device_event_mutex), 0)),
                  "Failed to connect to device in Recovery Mode!");
OLD4
chomp $old4;
my $new4 = <<'NEW4';
        int rres = -1;
        for (int rtry = 0; rtry < 10; rtry++) {
            getDeviceMode(true);
            rres = recovery_client_new(_client);
            if (rres == IRECV_E_SUCCESS) break;
            sleep(1);
        }
        retassure((rres == IRECV_E_SUCCESS),
                  "Failed to connect to device in Recovery Mode!");
NEW4
chomp $new4;
replace_once(\$s, $old4, $new4, 'pre-hax recovery connect retry');

# 4b. remaining "after ApNonce hax" connect (non-hax path; the hax path was
#     already rewritten by step 2 above, so exactly 1 occurrence remains)
my $old5 = <<'OLD5';
            retassure(((recovery_client_new(_client) == IRECV_E_SUCCESS) ||
                       (mutex_unlock(&_client->device_event_mutex), 0)),
                      "Failed to connect to device in Recovery Mode after ApNonce hax!");
OLD5
chomp $old5;
my $new5 = <<'NEW5';
            int rres2 = -1;
            for (int rtry2 = 0; rtry2 < 10; rtry2++) {
                getDeviceMode(true);
                rres2 = recovery_client_new(_client);
                if (rres2 == IRECV_E_SUCCESS) break;
                sleep(1);
            }
            retassure((rres2 == IRECV_E_SUCCESS),
                      "Failed to connect to device in Recovery Mode after ApNonce hax!");
NEW5
chomp $new5;
my $cnt5 = () = ($s =~ /\Q$old5\E/g);
if ($cnt5 != 1) { die "patch failed: post-hax recovery retry (found $cnt5, expected 1)\n"; }
$s =~ s/\Q$old5\E/$new5/g;

open my $out, '>:raw', $p or die "cannot write $p: $!";
print $out $s;
close $out;
print "patched 64-bit Windows tolerant paths (A10/A11 probe, nonce-hax waits, client retries)\n";
