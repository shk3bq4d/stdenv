#!/bin/sh
# Apply a new dpi to every running urxvt.
# usage: urxvt-dpi DPI      fonts from X resources / ~/.Xresources
#        urxvt-dpi -l DPI   each window's live font (needs the "dpi" extension)
live=
[ "$1" = -l ] && { live=1; shift; }
dpi=${1:?usage: urxvt-dpi [-l] DPI}

if [ -n "$live" ]; then
seq=$(printf '\033]777;dpi;%s\007' "$dpi")
else

# resources loaded in the X server, else ~/.Xresources run through cpp
# (URxvt.font, URxvt*font, and wildcard *font / .font all count)
res=$(xrdb -query | grep -i '^\(u\?rxvt\)\?[.*]') ||
res=$(xrdb -n "$HOME/.Xresources" | grep -i '^\(u\?rxvt\)\?[.*]')

seq=$(printf '%s\n' "$res" | awk -v dpi="$dpi" '
    BEGIN { code["font"] = 710; code["boldFont"] = 711
            code["italicFont"] = 712; code["boldItalicFont"] = 713 }
    {
        i = index($0, ":"); name = substr($0, 1, i - 1); val = substr($0, i + 1)
        # URxvt-specific entries beat wildcard ones like *font
        prio = (name ~ /^[.*]/) ? 1 : 2
        sub(/^[^.*]*[.*]/, "", name); gsub(/[ \t]+$/, "", name)
        if (!(name in code) || pri[name] > prio) next
        gsub(/\\ /, " ", val)   # "\ " escapes as left by xrdb -n
        n = split(val, f, ","); out = ""
        for (j = 1; j <= n; j++) {
            gsub(/^[ \t]+|[ \t]+$/, "", f[j])
            if (f[j] == "") continue
            if (f[j] ~ /xft:/) { gsub(/:dpi=[0-9.]+/, "", f[j]); f[j] = f[j] ":dpi=" dpi }
            out = out (out == "" ? "" : ",") f[j]
        }
        if (out != "") { pri[name] = prio; seq[name] = out }
    }
    END { for (n in seq) printf "\033]%d;%s\007", code[n], seq[n] }')
[ -n "$seq" ] || { echo "urxvt-dpi: no URxvt font resource found" >&2; exit 1; }
fi

pids=$(pgrep -d, -u "$(id -u)" -x 'urxvtd?|rxvt-unicode|rxvt') || exit 0
ps -o tty=,stat= --ppid "$pids" |
awk '$1 ~ /^pts\// && $2 ~ /s/ { print $1 }' | sort -u |
while read -r tty; do
    printf '%s' "$seq" > "/dev/$tty"
done
