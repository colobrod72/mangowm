#
# ~/.bash_profile
#

[[ -f ~/.bashrc ]] && . ~/.bashrc

if [ "$(tty)" = "/dev/tty1" ]; then
       setfont sun12x22
       fastfetch
       export XDG_SESSION_TYPE=wayland
       export XDG_CURRENT_DESKTOP=mango
       read -p "Start_Sway_Kolombur? [y]es or [n]o: " -n 1 -r
       echo
       if [[ $REPLY =~ ^[Yy]$ ]]; then
       dbus-run-session mango
    fi
fi

if [ "$(tty)" = "/dev/tty2" ]; then
    setfont sun12x22
    export XDG_SESSION_TYPE=wayland
    export XDG_CURRENT_DESKTOP=mango
    fastfetch

    read -p "Start_Crypt? [y]es or [n]o: " -n 1 -r
    echo
    if [[ $REPLY =~ ^[Yy]$ ]]; then
        # открыть, если ещё не открыт
        [ -e /dev/mapper/crypt ] || sudo cryptsetup open /dev/vda4 crypt

        if [ -e /dev/mapper/crypt ]; then
            sudo mkdir -p /mnt/crypt
            mountpoint -q /mnt/crypt || sudo mount /dev/mapper/crypt /mnt/crypt
            echo "Смонтировано в /mnt/crypt"

            # зачистка при любом выходе (в т.ч. после падения mango)
            cleanup() {
                mountpoint -q /mnt/crypt && sudo umount /mnt/crypt
                [ -e /dev/mapper/crypt ] && sudo cryptsetup close crypt
                echo "Контейнер закрыт"
            }
            trap cleanup EXIT

            dbus-run-session mango   # без exec!

            exit   # выходим из сессии — logout на tty2
        else
            echo "Не удалось открыть контейнер"
        fi
    fi
fi
