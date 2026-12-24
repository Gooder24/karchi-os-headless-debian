# fastfetch at every interactive login, on the console and over SSH. On a machine used with a screen reader it comes
# without the logo, which would be read in front of every line.
case $- in *i*) command -v fastfetch > /dev/null && if [ -e /etc/karchi/screen-reader ]; then fastfetch --logo none; else fastfetch; fi ;; esac
