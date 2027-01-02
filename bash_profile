#
# ~/.bash_profile
#

[[ -f ~/.bashrc ]] && . ~/.bashrc

if [ "$(tty)" = "/dev/tty1" ]; then
       setfont sun12x22
       fastfetch
       export XDG_SESSION_TYPE=wayland
       export XDG_CURRENT_DESKTOP=mango
       read -p "Start_Mangowm_Kolombur? [y]es or [n]o: " -n 1 -r
       echo
       if [[ $REPLY =~ ^[Yy]$ ]]; then
       dbus-run-session mango
    fi
fi
