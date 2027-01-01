# Patch futurerestore v2.0.0: enable host-decrypted IMG3 restore components for
# pwned (non-Image4) 32-bit restores on iOS < 10.
#
# Upstream only sets client->recovery_custom_component_function when the version
# string starts with "10." (inverted condition vs. its own comment "unless we're
# dealing with iOS 10"). On iOS 8/9 the raw IPSW IMG3 restore components are
# still encrypted (KBAG tags present); the pwned iBEC never booted them, 'bootx'
# failed, the device stayed in recovery mode (USB PID 0x1281) and restore mode
# never appeared. The classic engine always used the decrypted sender
# ("CUSTOM-SENDING", libipatcher::decryptFile3 + firmware keys) and succeeded.
use strict;
use warnings;

my $p = 'fr321/src/futurerestore.cpp';
open my $in, '<:raw', $p or die "cannot read $p: $!";
local $/;
my $s = <$in>;
close $in;

my $old = <<'OLD';
            if (strncmp(client->version, "10.", 3) ==
                0)//if pwnrecovery send all components decrypted, unless we're dealing with iOS 10
                client->recovery_custom_component_function = get_custom_component;
OLD
chomp $old;

my $new = <<'NEW';
            if (strncmp(client->version, "10.", 3) != 0) {
                // pwned restore: decrypt IMG3 restore components on host (same as
                // the classic engine's CUSTOM-SENDING path). Raw encrypted IPSW
                // components never booted on pwned iBEC (stuck in recovery mode);
                // only iOS 10 is excluded, matching the upstream comment.
                info("[pwndfu] sending decrypted IMG3 components (iOS %s)\n", client->version);
                client->recovery_custom_component_function = get_custom_component;
            }
NEW
chomp $new;

my $i = index($s, $old);
die "patch failed: pwned decrypted IMG3 components (pattern not found)\n" if $i < 0;
substr($s, $i, length($old), $new);

open my $out, '>:raw', $p or die "cannot write $p: $!";
print $out $s;
close $out;
print "patched pwned decrypted IMG3 component sender\n";
