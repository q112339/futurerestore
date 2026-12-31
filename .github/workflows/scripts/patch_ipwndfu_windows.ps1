# Patch upstream ipwndfu source for a native Windows build.
# Applied by .github/workflows/ipwndfu.yml before PyInstaller runs.
# Root causes:
#   * libusbfinder is macOS-only -> libusb1_path() returns None on Windows,
#     so pyusb never loads the bundled libusb-1.0.dll.
#   * vendored pyusb used WinDLL (stdcall) for a cdecl libusb DLL.
#   * checkm8 aborted on first timing failure; -p had no diagnostics/retry.
$ErrorActionPreference = 'Stop'
$src = 'ipwndfu_src'
$nl = "`n"

function Read-Text([string]$p) {
    return ([IO.File]::ReadAllText($p) -replace "`r`n", "`n")
}
function Write-Text([string]$p, [string]$t) {
    [IO.File]::WriteAllText($p, $t, (New-Object System.Text.UTF8Encoding($false)))
}
function Replace-Once([string]$text, [string]$old, [string]$new, [string]$label) {
    if ($text.IndexOf($old, [StringComparison]::Ordinal) -lt 0) {
        throw "patch failed: $label (pattern not found)"
    }
    return $text.Replace($old, $new)
}

# ---- 1. dfu.py: locate bundled DLL on Windows, add diagnostics ----
$dfu = @'
import sys, time, os
import usb # pyusb: use 'pip install pyusb' to install this module
import usb.backend.libusb1
import libusbfinder

MAX_PACKET_SIZE = 0x800

def _libusb_dll_path():
    # libusb-1.0.dll is bundled next to ipwndfu.exe (PyInstaller onedir).
    if getattr(sys, 'frozen', False):
        base = os.path.dirname(sys.executable)
    else:
        base = os.path.dirname(os.path.abspath(__file__))
    p = os.path.join(base, 'libusb-1.0.dll')
    return p if os.path.isfile(p) else None

def _find_libusb(candidate):
    p = libusbfinder.libusb1_path()
    if p:
        return p
    if sys.platform == 'win32':
        return _libusb_dll_path()
    return None

def print_diagnostics():
    p = _find_libusb('libusb-1.0')
    backend = usb.backend.libusb1.get_backend(find_library=_find_libusb)
    print '--- ipwndfu diagnostics ---'
    print 'Python:          %s' % sys.version.replace('\n', ' ')
    print 'Platform:        %s' % sys.platform
    print 'Frozen (exe):    %s' % bool(getattr(sys, 'frozen', False))
    print 'CWD:             %s' % os.getcwd()
    print 'libusb DLL:      %s' % (p if p else 'NOT FOUND')
    print 'bin dir:         %s' % os.path.join(os.getcwd(), 'bin')
    print 'libusb1 backend: %s' % ('OK' if backend is not None else 'UNAVAILABLE')
    print '---------------------------'
    return backend is not None

def acquire_device(timeout=5.0, match=None, fatal=True):
  backend = usb.backend.libusb1.get_backend(find_library=_find_libusb)
  if backend is None:
      print_diagnostics()
      print 'ERROR: libusb 1.0 backend could not be loaded.'
      if sys.platform == 'win32':
          print 'HINT: install WinUSB/libusbK for the Apple DFU device (VID 05AC / PID 1227) with Zadig.'
          print 'HINT: libusb-1.0.dll must be next to ipwndfu.exe and match its bitness (32-bit).'
      sys.exit(1)
  start = time.time()
  once = False
  while not once or time.time() - start < timeout:
      once = True
      for device in usb.core.find(find_all=True, idVendor=0x5AC, idProduct=0x1227, backend=backend):
          if match is not None and match not in device.serial_number:
              continue
          return device
      time.sleep(0.001)
  if fatal:
      print 'ERROR: No Apple device in DFU Mode 0x1227 detected after %0.2f second timeout. Exiting.' % timeout
      sys.exit(1)
  return None

def release_device(device):
    usb.util.dispose_resources(device)

def reset_counters(device):
    assert device.ctrl_transfer(0x21, 4, 0, 0, 0, 1000) == 0

def usb_reset(device):
    try:
        device.reset()
    except usb.core.USBError:
        pass

def send_data(device, data):
    index = 0
    while index < len(data):
        amount = min(len(data) - index, MAX_PACKET_SIZE)
        assert device.ctrl_transfer(0x21, 1, 0, 0, data[index:index + amount], 5000) == amount
        index += amount

def get_data(device, amount):
    data = str()
    while amount > 0:
        part = min(amount, MAX_PACKET_SIZE)
        ret = device.ctrl_transfer(0xA1, 2, 0, 0, part, 5000)
        assert len(ret) == part
        data += ret.tostring()
        amount -= part
    return data

def request_image_validation(device):
    assert device.ctrl_transfer(0x21, 1, 0, 0, '', 1000) == 0
    device.ctrl_transfer(0xA1, 3, 0, 0, 6, 1000)
    device.ctrl_transfer(0xA1, 3, 0, 0, 6, 1000)
    device.ctrl_transfer(0xA1, 3, 0, 0, 6, 1000)
    usb_reset(device)
'@ + $nl
Write-Text "$src\dfu.py" $dfu

# ---- 2. vendored pyusb: libusb is cdecl, not stdcall ----
$lib = Read-Text "$src\usb\backend\libusb1.py"
$lib = Replace-Once $lib '        win_cls = WinDLL' '        win_cls = CDLL' 'libusb1 win_cls'
Write-Text "$src\usb\backend\libusb1.py" $lib

# ---- 3. checkm8.py: payload/config diagnostics + status for retry ----
$cm = Read-Text "$src\checkm8.py"
$cm = Replace-Once $cm "  with open('bin/%s.bin' % name, 'rb') as f:" ("  print 'checkm8 payload: bin/%s.bin' % name" + $nl + "  with open('bin/%s.bin' % name, 'rb') as f:") 'payload path log'

$old = "    if 'SRTG:[%s]' % config.version in serial_number:" + $nl + "      return payload(config.cpid), config"
$new = "    if 'SRTG:[%s]' % config.version in serial_number:" + $nl + "      arch = 'armv7' if config.cpid in (0x8947, 0x8950, 0x8955, 0x8002, 0x8004) else 'arm64'" + $nl + "      print 'checkm8 config: SecureROM %s, CPID 0x%x, %s payload' % (config.version, config.cpid, arch)" + $nl + "      return payload(config.cpid), config"
$cm = Replace-Once $cm $old $new 'exploit_config diagnostics'

$old = "    print 'Device is already in pwned DFU Mode. Not executing exploit.'" + $nl + "    return" + $nl + "  payload, config = exploit_config(device.serial_number)"
$new = "    print 'Device is already in pwned DFU Mode. Not executing exploit.'" + $nl + "    return True" + $nl + "  payload, config = exploit_config(device.serial_number)"
$cm = Replace-Once $cm $old $new 'already pwned returns True'

$old = "  if 'PWND:[checkm8]' not in device.serial_number:" + $nl + "    print 'ERROR: Exploit failed. Device did not enter pwned DFU Mode.'" + $nl + "    sys.exit(1)" + $nl + "  print 'Device is now in pwned DFU Mode.'" + $nl + "  print '(%0.2f seconds)' % (time.time() - start)" + $nl + "  dfu.release_device(device)"
$new = "  if 'PWND:[checkm8]' not in device.serial_number:" + $nl + "    print 'ERROR: Exploit failed. Device did not enter pwned DFU Mode.'" + $nl + "    dfu.release_device(device)" + $nl + "    return False" + $nl + "  print 'Device is now in pwned DFU Mode.'" + $nl + "  print '(%0.2f seconds)' % (time.time() - start)" + $nl + "  dfu.release_device(device)" + $nl + "  return True"
$cm = Replace-Once $cm $old $new 'exploit returns status'
Write-Text "$src\checkm8.py" $cm

# ---- 4. ipwndfu main: --diag, -p preflight, 3x checkm8 retry ----
$main = Read-Text "$src\ipwndfu"
$main = Replace-Once $main "advanced = ['demote', 'boot'" "advanced = ['diag', 'demote', 'boot'" 'diag option'
$cnt = ([regex]::Matches($main, 'checkm8\.exploit\(\)')).Count
if ($cnt -ne 9) { throw "expected 9 checkm8.exploit() call sites, found $cnt" }
$main = $main.Replace('checkm8.exploit()', 'run_checkm8()')

$fn = @'
def run_checkm8():
    # checkm8 is timing sensitive; retry the full exploit up to 3 times.
    for attempt in range(1, 4):
        try:
            if checkm8.exploit():
                return
        except SystemExit:
            pass
        print 'checkm8 attempt %d/3 failed.' % attempt
        if attempt < 3:
            print 'Re-enter SecureROM DFU Mode (hold buttons); retrying in 2 seconds...'
            time.sleep(2)
    print 'ERROR: checkm8 failed after 3 attempts.'
    print 'Make sure the device is in SecureROM DFU Mode (not LLB/iBSS DFU) and the WinUSB/libusbK driver is installed via Zadig.'
    sys.exit(1)

'@ + $nl
$main = Replace-Once $main 'def print_help():' ($fn + 'def print_help():') 'run_checkm8 helper'

$old = "        if opt == '-p':" + $nl + "            device = dfu.acquire_device()"
$new = "        if opt == '--diag':" + $nl + "            sys.exit(0 if dfu.print_diagnostics() else 1)" + $nl + $nl + "        if opt == '-p':" + $nl + "            dfu.print_diagnostics()" + $nl + "            device = dfu.acquire_device()"
$main = Replace-Once $main $old $new '-p preflight and --diag'
Write-Text "$src\ipwndfu" $main

# ---- 5. Windows usage notes shipped in the package ----
$notes = @'
ipwndfu for Windows - notes
===========================

1. DRIVER (required, one time)
   Windows must NOT use the Apple/iTunes DFU driver for libusb access.
   - Put the device in DFU Mode, connect via USB.
   - Run Zadig (https://zadig.akeo.ie/), enable Options > List All Devices.
   - Select "Apple Mobile Device [DFU Mode]" (VID 05AC, PID 1227).
   - Choose WinUSB or libusbK and click "Replace Driver".
   - Do not run this inside a virtual machine (upstream limitation).

2. DFU MODE (required for checkm8)
   The device must be in *SecureROM DFU Mode*, not LLB/iBSS DFU Mode.
   If you see "CPID is compatible, but serial number string does not match",
   power off and re-enter DFU with the button combo. Odysseus/custom-IPSW
   flows often leave the device in iBSS DFU, which checkm8 cannot exploit.

3. A6 / A6X SUPPORT
   checkm8 is a permanent SecureROM (bootrom) hardware bug; compiling this
   tool cannot add or remove it. ipwndfu implements per-SoC exploit configs:
   supported: S5L8947X(A5X), S5L8950X(A6), S5L8955X(A6X), S5L8960X(A7),
              T8002, T8004, T8010(A10), T8011(A10X), T8015(A11).
   A8/A9 families (T7000/T7001/S8000/S8001/S8003) are listed as "future"
   upstream and are NOT implemented, although the hardware bug exists.
   A6 uses the armv7 payload (bin/checkm8_armv7.bin) with SecureROM
   iBoot-1145.3 / iBoot-1145.3.3 and needs the button combo to enter DFU.

4. COMMANDS
   ipwndfu.exe --diag        print Python/CWD/DLL/backend/payload diagnostics
                            (must show "libusb1 backend: OK")
   ipwndfu.exe -p            exploit into pwned DFU, retries up to 3 times
   ipwndfu.exe --dump-rom    dump SecureROM once pwned
   The bundled libusb-1.0.dll is 32-bit, matching the Python 2.7 build.
   Keep it in the same folder as ipwndfu.exe, together with the bin/ folder.
'@ + $nl
Write-Text "$src\WINDOWS-NOTES.txt" $notes

Write-Host 'Windows patches applied successfully.'
Get-Item "$src\WINDOWS-NOTES.txt" | Select-Object Name, Length
