# This machine: a KarchiOS Headless agent box

Debian 13 on a laptop without a desktop, display or sound, reached over Tailscale SSH. Agents work here for hours
unattended, several at a time, next to long-running services. `karchi-doctor` says what is wrong with it.

## Tools
- Every shell has them, a command over SSH (`ssh <box> '<command>'`) too: git, rg, jq, xxd, file, sqlite3, dig,
  unzip, zip, rsync, bc, column, tmux, make, gcc, ffmpeg, pdftoppm, fuser, lua, chromium, python3 with venv, PIL, yaml,
  pypdf, numpy and openpyxl, and what users install into
  `~/.local/bin`, `~/.bun/bin`, `~/.cargo/bin`, `~/go/bin` or mise (`/usr/lib/karchi/agent-path`).
- Disk health: `sudo smartctl -H -A /dev/<disk>` (smartmontools; `smartd` watches the disks and logs to the journal).
- Screen reader checks: Orca runs without a display or sound in its own Xvfb (orca, speech-dispatcher, xvfb,
  xdotool, lxterminal); `citacka` from the karchi-skills repository turns what it says into a text transcript.
- A tool that is missing and other agents will need too belongs in the `Depends` of karchi-headless
  (github.com/Gooder24/karchi-os-headless-debian, `pkg/control`), not only in this machine's `apt install`.
- Web pages and UIs: `chromium --headless=new --window-size=1366,768 --screenshot=<file.png> <url>`, or Playwright
  with `executablePath: '/usr/bin/chromium'`; no browser download is needed. Close every browser you start.
- YouTube: when `systemctl is-active karchi-youtube-closed` says active, the owner limits their own YouTube and this machine
  refuses its video servers, so that it is no way around. Transcripts, titles and search work (`yt-dlp --skip-download`);
  a reset connection to googlevideo.com is that lock, not a fault: do not look for a way past it, say so instead.

## Sharing the machine
- Before a heavy job (a VM, an ISO or a large build, several browsers) look at `free -h` and `uptime`. With less
  than 2 GB available, or a load above `nproc`, wait or make the job smaller.
  A job that writes gigabytes (an ISO, a VM disk, a model) also looks at `df -h /` first: `karchi-doctor` says FAIL
  below 5 GB free, and a full disk stops T3's database and every agent.
- When memory runs out, earlyoom ends the largest browser, VM or compiler first and never the agents, T3, SSH or
  Tailscale. "Killed" with no other error means memory ran out, not a bug in the code.
- /tmp is on the disk and forgets what nobody touched for 3 days; keep what must last longer under your home.
- A long job outside an agent turn: `reboot-when-idle hold <command>` keeps the nightly update reboot away while it
  runs. Agent turns and their background commands already count.
- A server you start listens on 127.0.0.1 or the Tailscale address, on a free port (`ss -ltn`). Stop it when you
  are done, unless it is meant to stay: then it is a `systemctl --user` unit (lingering is on).
