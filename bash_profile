#
# ~/.bash_profile
#

[[ -f ~/.bashrc ]] && . ~/.bashrc

if [ "$(tty)" = "/dev/tty1" ]; then
      fastfetch
      export XDG_SESSION_TYPE=wayland
      export XDG_CURRENT_DESKTOP=mango
      read -p "Start_MangoWm_Kolombur? [y]es or [n]o: " -n 1 -r
      echo
      if [[ $REPLY =~ ^[Yy]$ ]]; then
      exec dbus-run-session mango
   fi
fi
