#!/bin/bash
# Runs over SSH inside a freshly installed test VM (as the test user, with passwordless sudo).
# Exit code 0 = the installation produced the system we expect, from the answers of tools/vm.py.
set -u
failed=0

# The budget of lightness: the first green run with the agent tools (9. 11. 2026) plus 15 %. Before them (15. 10.)
# it was 266 packages, 696 MB and 258 MB: chromium and build-essential are most of the difference. With the
# screen reader tools (19. 11.) the VM had 597 packages; only that budget moved, to 597 plus 15 %.
MAX_PACKAGES=687   # 597
MAX_DISK_MB=2085   # 1813
MAX_MEMORY_MB=313  # 272

check() {  # check "<description>" <command...>
  local name=$1 output
  shift
  # This script arrives on stdin; a command that read from it would swallow the remaining checks.
  if output=$("$@" 2>&1 < /dev/null); then
    printf 'ok    %s\n' "$name"
  else
    printf 'FAIL  %s\n' "$name"
    [[ -n $output ]] && sed 's/^/        /' <<< "$output"
    failed=1
  fi
}

not() { ! "$@"; }

no_failed_units() {
  local units
  units=$(systemctl --failed --no-legend --plain)
  [[ -z $units ]] || { echo "$units"; return 1; }
}

all_units() {  # all_units is-active|is-enabled <unit...>: systemctl alone is content when one of them is
  local state=$1 unit
  shift
  for unit; do
    systemctl "$state" --quiet "$unit" || { echo "$unit: $(systemctl "$state" "$unit")"; return 1; }
  done
}

swap_is_zram() {
  local devices
  devices=$(tail -n +2 /proc/swaps | cut -d' ' -f1)
  [[ $devices == /dev/zram0 ]] || { echo "swap on: ${devices:-nothing}"; return 1; }
}

bios_boot_only_without_uefi() {  # the 1 MB partition GRUB needs on GPT with an old BIOS, and only there
  local found=no disk
  # the disk the system is on (through LUKS or LVM too), not any other disk
  disk=$(lsblk -nrspo NAME,TYPE "$(findmnt -nvo SOURCE /)" | awk '$2 == "disk" { print $1; exit }')
  [[ -n $disk ]] || { echo 'no disk under /'; return 1; }
  lsblk -rno PARTTYPE "$disk" | grep -qix 21686148-6449-6e6f-744e-656564454649 && found=yes
  if [[ -d /sys/firmware/efi ]]; then [[ $found == no ]]; else [[ $found == yes ]]; fi
}

bios_finds_the_disk() {  # some old BIOSes (HP 620) start only a disk with an active MBR entry, on GPT too
  local disk
  disk=$(lsblk -nrspo NAME,TYPE "$(findmnt -nvo SOURCE /)" | awk '$2 == "disk" { print $1; exit }')
  [[ -d /sys/firmware/efi ]] || [[ $(sudo dd if="$disk" bs=1 skip=446 count=1 status=none | base64) == gA== ]]
}

root_locked() { [[ $(sudo passwd -S root | cut -d' ' -f2) == L ]]; }

wifi_from_installer() {
  local file=/var/lib/iwd/TestNet.psk
  [[ $(sudo stat -c %a "$file") == 600 ]] || { echo "$file: $(sudo stat -c %a "$file" 2>&1)"; return 1; }
  sudo grep -qx 'Passphrase=test-password' "$file" || { echo "$file does not hold the password"; return 1; }
  sudo iwctl known-networks list | grep -q TestNet || { echo 'iwd does not know the network'; return 1; }
}

tailscale_waits() {  # no key was given: logged out, and the unit that would use a key was skipped, not failed
  tailscale status 2>&1 | grep -q 'Logged out' || { tailscale status; return 1; }
  systemctl is-enabled --quiet karchi-tailscale-up || { echo 'karchi-tailscale-up is not enabled'; return 1; }
  [[ $(systemctl show -p ConditionResult --value karchi-tailscale-up) == no ]] || { echo 'the unit ran without a key'; return 1; }
  sudo test ! -e /etc/karchi/tailscale-authkey
}

lid_and_sleep() {
  local property value
  for property in HandleLidSwitch HandleLidSwitchExternalPower HandleLidSwitchDocked; do
    value=$(busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager "$property")
    [[ $value == 's "ignore"' ]] || { echo "$property is $value"; return 1; }
  done
  value=$(busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanSuspend)
  [[ $value != 's "yes"' ]] || { echo 'the machine could suspend'; return 1; }
}

display_off() {  # as laptop-server says, as the console says (0 = not blanked), and as the video driver says
  [[ $(laptop-server display status) == off ]] || { echo "laptop-server display status: $(laptop-server display status)"; return 1; }
  [[ $(sudo sh -c 'setterm --term linux --blank < /dev/tty0') != 0 ]] || { echo 'the console is not blanked'; return 1; }
  # The console can count as blanked over an output that something has turned on again behind its back.
  sudo grep -q 'active=1' /sys/kernel/debug/dri/0/state && { echo 'the video output is on'; return 1; }
  return 0
}

login_summary() {  # libdrm makes fastfetch's default graphics probe wake an otherwise blanked console
  bash -lic true 2> /dev/null | grep -q 'OS' || return 1
  display_off || return 1
  fastfetch > /dev/null || return 1
  display_off
}

keyboard() {  # what is set, and what the console really has: Y and Z as on QWERTY, the top row Slovak
  local keys
  grep -qx 'XKBLAYOUT="sk"' /etc/default/keyboard && grep -qx 'XKBVARIANT="qwerty"' /etc/default/keyboard \
    || { grep ^XKB /etc/default/keyboard; return 1; }
  grep -qx 'CODESET="Lat2"' /etc/default/console-setup || { grep ^CODESET /etc/default/console-setup; return 1; }
  keys=$(sudo dumpkeys)
  grep -Eq '^keycode +21 = \+?y ' <<< "$keys" && grep -Eq '^keycode +44 = \+?z ' <<< "$keys" \
    && grep -Eiq '^keycode +3 = \+?(lcaron|U\+013e) ' <<< "$keys" || { grep -E '^keycode +(3|21|44) =' <<< "$keys" | cut -c1-60; return 1; }
}

apt_sources() {  # nothing of the installation medium is left, and the network sources answer
  local left
  left=$(grep -rhE '^deb (cdrom|.*file:)' /etc/apt/sources.list /etc/apt/sources.list.d 2> /dev/null)
  [[ -z $left ]] || { echo "$left"; return 1; }
  not mountpoint -q /media/karchi || { echo '/media/karchi is still mounted'; return 1; }
  sudo apt-get -q update 2>&1 | grep -E '^(E|W|Err):' && return 1
  apt-cache policy tailscale | grep -q 'pkgs.tailscale.com' || { echo 'no Tailscale repository'; return 1; }
}

reboot_on_trial() {  # GRUB keeps the kernel that works and can start a new one once (reboot-when-idle)
  local entry
  grep -qw 'panic=10' /proc/cmdline || { cat /proc/cmdline; return 1; }
  entry=$(sudo grub-editenv list | sed -n 's/^saved_entry=//p')
  [[ $entry == *"gnulinux-$(uname -r)-advanced-"* ]] || { echo "saved_entry=$entry"; return 1; }
  [[ $(systemctl show -p Result --value reboot-when-idle-trial) == success ]] || { systemctl status reboot-when-idle-trial | tail -5; return 1; }
  sudo reboot-when-idle status | grep -q '^nothing is working now' || { sudo reboot-when-idle status; return 1; }
}

automatic_updates() {  # unattended-upgrades every day, without its own reboot
  local lists upgrade reboot
  eval "$(apt-config shell lists APT::Periodic::Update-Package-Lists upgrade APT::Periodic::Unattended-Upgrade \
    reboot Unattended-Upgrade::Automatic-Reboot)"
  [[ $lists == 1 && $upgrade == 1 && $reboot == false ]] || { echo "lists=$lists upgrade=$upgrade reboot=$reboot"; return 1; }
}

battery_limit_ready() {  # the VM has no battery: the service ran and found nothing to do
  [[ $(systemctl show -p Result --value laptop-server-battery) == success && -z $(laptop-server battery) ]]
}

speech_waits() {  # espeakup is there, off, and does not speak even when something starts it; the greeting has its logo
  command -v espeakup > /dev/null || { echo 'no espeakup'; return 1; }
  not systemctl is-enabled --quiet espeakup || { echo 'espeakup starts with the system'; return 1; }
  sudo systemctl start espeakup
  not systemctl is-active --quiet espeakup || { echo 'espeakup runs without /etc/karchi/screen-reader'; return 1; }
}

speech_on_request() {  # as the README says to turn it on, and off again; a VM without a sound card cannot be heard
  local with without
  without=$(bash -lic true 2> /dev/null | wc -l)
  sudo mkdir -p /etc/karchi && sudo touch /etc/karchi/screen-reader && sudo systemctl enable --quiet espeakup || return 1
  with=$(bash -lic true 2> /dev/null | wc -l)
  sudo modprobe speakup_soft && [[ -e /dev/softsynth ]] || { echo 'no /dev/softsynth'; return 1; }
  sudo rm /etc/karchi/screen-reader && sudo systemctl disable --quiet espeakup && sudo modprobe -r speakup_soft || return 1
  [[ $with -gt 5 && $without -gt $with ]] || { echo "the greeting has $without lines, $with with a screen reader"; return 1; }
}

agent_tools() {  # this script itself is a command over SSH: the shell agents on other machines reach this one with
  local tool missing=
  [[ :$PATH: == *":$HOME/.local/bin:"* ]] || { echo "PATH=$PATH"; return 1; }
  for tool in ffmpeg pdftoppm lua fuser sysctl git rg jq xxd file sqlite3 dig unzip zip rsync bc column tmux make gcc bwrap socat chromium \
      orca Xvfb xauth xdotool speech-dispatcher lxterminal; do
    command -v "$tool" > /dev/null || missing="$missing $tool"
  done
  [[ -x /usr/sbin/smartctl ]] || missing="$missing smartctl"  # in sbin: agents run it with sudo
  [[ -e /usr/include/liburing.h ]] || missing="$missing liburing-dev"  # RocksDB (Tuwunel) builds against it
  [[ -z $missing ]] || { echo "missing:$missing"; return 1; }
  python3 -m venv --without-pip /tmp/venv-check && rm -rf /tmp/venv-check
}

earlyoom_rules() {
  systemctl is-active --quiet earlyoom || { systemctl status earlyoom | tail -5; return 1; }
  ps -o args= -C earlyoom | grep -q -- '--prefer ^(chromium|' || { ps -o args= -C earlyoom; return 1; }
  ps -o args= -C earlyoom | grep -q -- '--ignore ^(t3' || { ps -o args= -C earlyoom; return 1; }
}

budget() {
  [[ $packages -le $MAX_PACKAGES && $disk -le $MAX_DISK_MB && $memory -le $MAX_MEMORY_MB ]] \
    || { echo "allowed: $MAX_PACKAGES packages, $MAX_DISK_MB MB on disk, $MAX_MEMORY_MB MB of memory"; return 1; }
}

timeout 120 systemctl is-system-running --wait > /dev/null
packages=$(dpkg-query -f '.\n' -W | wc -l)
disk=$(($(sudo btrfs filesystem usage -b / | sed -n 's/^ *Used:[^0-9]*\([0-9]*\).*/\1/p') / 1024 / 1024))
memory=$(free -m | awk '/^Mem:/ { print $3 }')

check 'the system is up, no failed service' no_failed_units
check 'the root is btrfs' grep -q ' / btrfs .*subvol=/@rootfs' /proc/mounts
check 'the EFI partition is mounted' mountpoint -q /boot/efi
check 'a BIOS boot partition only when started without UEFI' bios_boot_only_without_uefi
check 'an old BIOS sees the disk as bootable (active MBR entry)' bios_finds_the_disk
check 'swap is compressed memory, no partition' swap_is_zram
check 'name of the machine (the default of the installer)' test "$(hostname)" = karchi-server
check 'time zone from our question' test "$(readlink -f /etc/localtime)" = /usr/share/zoneinfo/Europe/Prague
check 'root is locked, the user has sudo' root_locked
check 'services run' all_units is-active systemd-networkd systemd-resolved systemd-timesyncd iwd tailscaled keyd
check 'services start with the system' all_units is-enabled systemd-networkd systemd-resolved systemd-timesyncd iwd tailscaled keyd karchi-tailscale-up laptop-server-display-off laptop-server-battery reboot-when-idle.timer reboot-when-idle-boot reboot-when-idle-trial
check 'the start does not wait for a cable' not systemctl is-enabled --quiet systemd-networkd-wait-online
check 'the lid does nothing, the machine never sleeps' lid_and_sleep
check 'Wi-Fi network from the installer is known to iwd' wifi_from_installer
check 'Tailscale waits for a login' tailscale_waits
check 'fastfetch greets at login and leaves the display off, also when run by hand' login_summary
check 'the display went off after the start' display_off
check 'speech on the console is installed and silent' speech_waits
check 'one command makes the console speak and takes the logo away' speech_on_request
check 'the console keyboard is Slovak QWERTY, the font has its letters' keyboard
check 'the boot menu does not wait' sudo grep -q '^ *set timeout=0' /boot/grub/grub.cfg
check 'GRUB keeps the kernel that works, a new one starts on trial' reboot_on_trial
check 'security updates install themselves, without their own reboot' automatic_updates
check 'the battery service ran (no battery in a VM)' battery_limit_ready
check 'names resolve through systemd-resolved' getent hosts deb.debian.org
check 'packages come from the network: Debian and Tailscale answer' apt_sources
check 'agents find their tools in a command over SSH' agent_tools
check 'Claude Code reads the description of this machine' grep -q 'KarchiOS Headless agent box' /etc/claude-code/CLAUDE.md
check 'earlyoom ends a browser or VM first, never an agent' earlyoom_rules
check '/tmp is on the disk, not in memory' not test "$(findmnt -no FSTYPE /tmp)" = tmpfs
check '/tmp forgets what is 3 days old' eval 'systemd-tmpfiles --cat-config 2>/dev/null | grep -qx "q /tmp 1777 root root 3d"'
check "the user's services run without a login" test -e "/var/lib/systemd/linger/$USER"
check 'karchi-doctor finds nothing broken' karchi-doctor
check "light: $packages packages, $disk MB on disk, $memory MB of memory" budget
printf '      started in: %s\n' "$(systemd-analyze | sed -n '1s/.*= //p')"
exit $failed
