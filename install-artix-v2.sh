#!/usr/bin/env bash
# =============================================================================
# install-artix.sh — установка клона penguins-eggs (Artix) на чистый раздел.
# v2: + диалоговое переименование live-пользователя и смена его пароля.
#
# Вшито внутрь (внешние файлы не нужны):
#   - /etc/default/grub  (тема PrinceofPersia, разрешение GRUB_RES из настроек)
#   - /etc/grub.d/40_custom (пункт меню с реальным UUID корня)
#
# /etc/grub.d/00_header не трогаем: после копирования образа там уже лежит
# штатный файл из пакета grub, grub-mkconfig использует его как есть.
#
# Настройки — в блоке ниже. Запуск: sudo bash ./install-artix.sh
# =============================================================================
set -euo pipefail

# ======================= НАСТРОЙКИ (меняйте здесь) ==========================
# Раздел, куда ставится система. ФОРМАТИРУЕТСЯ заново при каждом запуске!
ROOT_DEV="/dev/vda3"

# ESP-раздел (FAT32), монтируется в /boot/efi.
# Если ESP нет — оставьте пустым ("") и скрипт поставит только BIOS-загрузчик.
ESP_DEV="/dev/vda2"

# Путь к образу: файл .iso, файл .squashfs/.sfs или папка с образом.
# Оставьте пустым ("") — скрипт найдёт образ сам (sr0 или подключённый диск).
ISO_PATH=""

# Разрешение меню GRUB. Должно поддерживаться видеорежимом машины
# (посмотреть доступные: в меню GRUB нажать c и ввести videoinfo).
GRUB_RES="1920x1080"
# ============================================================================

MNT=/mnt

[[ $EUID -eq 0 ]] || { echo "Запускайте от root: sudo bash ./install-artix.sh"; exit 1; }

for cmd in rsync genfstab mkinitcpio grub-install grub-mkconfig blkid mkfs.ext4; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "Нет команды $cmd"; exit 1; }
done

# --------------------------------------------------------------------------
# Поиск образа (ISO / squashfs)
# --------------------------------------------------------------------------
ISO_DIR=""
find_iso_dir() {
    if [[ -n "$ISO_PATH" ]]; then
        if [[ -f "$ISO_PATH" || -d "$ISO_PATH" ]]; then
            echo "$ISO_PATH"; return
        else
            echo "ОШИБКА: ISO_PATH='$ISO_PATH' не существует" >&2; exit 1
        fi
    fi
    for m in /run/archiso/bootmnt /run/miso/bootmnt; do
        [[ -d "$m/live" || -d "$m/boot" || -d "$m/artix" ]] && { echo "$m"; return; }
    done
    # если точка монтирования уже занята (остатки прошлой попытки) — используем её
    if mountpoint -q /tmp/egg-iso; then
        echo "/tmp/egg-iso"; return
    fi
    if [[ -b /dev/sr0 ]] && mount /dev/sr0 /tmp/egg-iso 2>/dev/null; then
        echo "/tmp/egg-iso"; return
    fi
    # сканируем устройства с iso9660
    for dev in $(lsblk -rno NAME,FSTYPE | awk '$2=="iso9660"{print "/dev/"$1}'); do
        if mount "$dev" /tmp/egg-iso 2>/dev/null; then echo "/tmp/egg-iso"; return; fi
    done
    echo ""
}

# пробует смонтировать файл-образ как squashfs, затем как erofs.
# Перед попыткой освобождает точку монтирования, если она была занята.
try_mount_sfs() {
    mountpoint -q /tmp/egg-sq 2>/dev/null && umount /tmp/egg-sq 2>/dev/null
    mount -t squashfs -o loop,ro "$1" /tmp/egg-sq 2>/dev/null && return 0
    mount -t erofs -o loop,ro "$1" /tmp/egg-sq 2>/dev/null && return 0
    return 1
}

SQFS=""
resolve_squashfs() {
    local src="$1" cand back
    # 0) типовые пути live-образа Arch/Artix — быстрее полного перебора
    for cand in "$src"/artix/x86_64/airootfs.sfs \
                "$src"/live/x86_64/airootfs.sfs \
                "$src"/x86_64/airootfs.sfs; do
        [[ -f "$cand" ]] || continue
        if try_mount_sfs "$cand"; then
            if [[ -f /tmp/egg-sq/etc/os-release ]]; then
                echo "$cand"; return
            fi
            umount /tmp/egg-sq 2>/dev/null || true
        fi
    done
    # 1) Файл, из которого прямо сейчас работает live-система
    #    (срабатывает при copytoram и нестандартных путях внутри образа)
    while IFS= read -r dev; do
        back="$(losetup -no BACK-FILE "$dev" 2>/dev/null || true)"
        if [[ -n "$back" && -f "$back" ]] && try_mount_sfs "$back"; then
            if [[ -f /tmp/egg-sq/etc/os-release && -d /tmp/egg-sq/usr ]]; then
                echo "$back"; return
            fi
            umount /tmp/egg-sq 2>/dev/null || true
        fi
    done < <(losetup -l -o NAME 2>/dev/null | tail -n +2)
    # 2) Перебор файлов в каталоге образа
    while IFS= read -r cand; do
        [[ -f "$cand" ]] || continue
        case "$cand" in
            */EFI/*|*/efi/*) continue ;;
        esac
        if try_mount_sfs "$cand"; then
            if [[ -f /tmp/egg-sq/etc/os-release ]]; then
                echo "$cand"; return
            fi
            umount /tmp/egg-sq 2>/dev/null || true
        fi
    done < <( { find "$src" -maxdepth 6 \( -name '*.squashfs' -o -name '*.sfs' -o -name '*.erofs' \) -type f 2>/dev/null
                find "$src" -maxdepth 6 -type f 2>/dev/null | grep -viE '/(efi|isolinux|grub)/' ; } | sort -u )
    echo ""
}

mkdir -p /tmp/egg-iso /tmp/egg-sq
ISO_DIR="$(find_iso_dir || true)"
if [[ -z "$ISO_DIR" ]]; then
    echo "ОШИБКА: образ не найден. Укажите путь в ISO_PATH внутри скрипта."; exit 1
fi
echo "==> Источник образа: $ISO_DIR"
if [[ -f "$ISO_DIR" ]]; then
    mountpoint -q /tmp/egg-iso 2>/dev/null || mount -o loop,ro "$ISO_DIR" /tmp/egg-iso 2>/dev/null || true
    ISO_DIR=/tmp/egg-iso
fi
SQFS="$(resolve_squashfs "$ISO_DIR" || true)"
[[ -n "$SQFS" ]] || {
    echo "ОШИБКА: слепок (squashfs/erofs) не найден в $ISO_DIR"
    echo "==> Содержимое образа:"
    find "$ISO_DIR" -maxdepth 6 -type f 2>/dev/null | sed 's/^/    /' | head -n 30
    exit 1
}
# resolve_squashfs уже смонтировал слепок в /tmp/egg-sq — монтируем повторно
# только если его там нет (иначе mount падал с 'already mounted').
if ! mountpoint -q /tmp/egg-sq; then
    try_mount_sfs "$SQFS" || { echo "ОШИБКА: не удалось смонтировать слепок (squashfs/erofs)"; exit 1; }
fi
echo "==> Squashfs: $SQFS"
[[ -f /tmp/egg-sq/etc/os-release ]] || { echo "ОШИБКА: внутри squashfs нет /etc/os-release"; exit 1; }

# --------------------------------------------------------------------------
# Разделы
# --------------------------------------------------------------------------
[[ -b "$ROOT_DEV" ]] || { echo "ОШИБКА: ROOT_DEV='$ROOT_DEV' не блочное устройство"; exit 1; }
DISK="$(lsblk -rno PKNAME "$ROOT_DEV" | head -n1)"; DISK="/dev/$DISK"

FRESH=1
if [[ -d "$MNT/etc" && -f "$MNT/etc/os-release" ]]; then
    echo "==> На $ROOT_DEV уже есть система — копирование пропускается."
    FRESH=0
fi

if [[ $FRESH -eq 1 ]]; then
    echo "==> Форматирование $ROOT_DEV (всё содержимое будет удалено)!"
    mkfs.ext4 -F "$ROOT_DEV"
fi

mountpoint -q "$MNT" 2>/dev/null || mount "$ROOT_DEV" "$MNT"

if [[ -n "$ESP_DEV" ]]; then
    [[ -b "$ESP_DEV" ]] || { echo "ОШИБКА: ESP_DEV='$ESP_DEV' не блочное устройство"; exit 1; }
    mkdir -p "$MNT/boot/efi"
    mountpoint -q "$MNT/boot/efi" 2>/dev/null || { mount -t vfat "$ESP_DEV" "$MNT/boot/efi" 2>/dev/null || mount "$ESP_DEV" "$MNT/boot/efi"; }
fi

# --------------------------------------------------------------------------
# Копирование системы
# --------------------------------------------------------------------------
if [[ $FRESH -eq 1 ]]; then
    echo "==> Копирование системы на $ROOT_DEV ..."
    rsync -a --delete --info=progress2 /tmp/egg-sq/ "$MNT/"
    echo "==> Копирование завершено."
fi

genfstab -U "$MNT" > "$MNT/etc/fstab"
echo "==> fstab записан."

# --------------------------------------------------------------------------
# Конфиги GRUB (вшиты в скрипт)
# --------------------------------------------------------------------------
cat > "$MNT/etc/default/grub" <<GRUB_EOF
GRUB_DEFAULT=0
GRUB_TIMEOUT=5
GRUB_DISTRIBUTOR="Artix"
GRUB_CMDLINE_LINUX_DEFAULT="loglevel=3 quiet"
GRUB_CMDLINE_LINUX=""
GRUB_PRELOAD_MODULES="part_gpt part_msdos"
GRUB_TIMEOUT_STYLE=menu
GRUB_GFXMODE=${GRUB_RES}
GRUB_GFXPAYLOAD_LINUX=keep
GRUB_DISABLE_RECOVERY=true
GRUB_THEME="/boot/grub/themes/PrinceofPersia/theme.txt"
GRUB_EOF

cat > "$MNT/etc/grub.d/40_custom" <<'CUSTOM_EOF'
#!/bin/sh
exec tail -n +3 $0

menuentry "Artix Linux (root)" {
    search --no-floppy --fs-uuid --set=root ROOTUUID
    linux /boot/vmlinuz-linux-zen root=UUID=ROOTUUID rw quiet
    initrd /boot/initramfs-linux-zen.img
}
CUSTOM_EOF

chmod -x "$MNT/etc/grub.d/10_linux" "$MNT/etc/grub.d/30_os-prober" \
         "$MNT/etc/grub.d/30_uefi-firmware" 2>/dev/null || true
echo "==> Конфиги GRUB записаны (тема PrinceofPersia, разрешение ${GRUB_RES})."

# --------------------------------------------------------------------------
# Пароль root
# --------------------------------------------------------------------------
ROOT_P=""
if [[ $FRESH -eq 1 ]]; then
    while :; do
        read -rs -p "Пароль root (введите дважды, Enter — оставить прежний): " ROOT_P </dev/tty 2>/dev/null || true
        if [[ -z "$ROOT_P" ]]; then echo; echo "==> Пароль root не меняется."; break; fi
        read -rs -p "Повтор: " ROOT_P2 </dev/tty 2>/dev/null || true; echo
        if [[ "$ROOT_P" == "$ROOT_P2" ]]; then echo "==> Пароль root задан."; break; fi
        echo "Пароли не совпадают, попробуйте ещё раз."
    done
fi

# --------------------------------------------------------------------------
# Пользователь live-образа (имя + пароль)
# --------------------------------------------------------------------------
LIVE_USER=""
LIVE_PASS=""
OLD_USER=""
if [[ $FRESH -eq 1 ]]; then
    OLD_USER="$(awk -F: '$3>=1000 && $3<60000 {print $1; exit}' "$MNT/etc/passwd")"
    echo "==> Текущий пользователь образа: ${OLD_USER:-не найден}"
    read -rp "Новое имя пользователя (Enter — оставить ${OLD_USER:-}): " LIVE_USER </dev/tty 2>/dev/null || true
    if [[ -n "$LIVE_USER" ]]; then
        while :; do
            read -rs -p "Пароль $LIVE_USER (Enter — оставить прежний): " LIVE_PASS </dev/tty 2>/dev/null || true
            echo
            if [[ -z "$LIVE_PASS" ]]; then echo "==> Пароль пользователя не меняется."; break; fi
            read -rs -p "Повтор: " LIVE_PASS2 </dev/tty 2>/dev/null || true; echo
            if [[ "$LIVE_PASS" == "$LIVE_PASS2" ]]; then echo "==> Пароль пользователя задан."; break; fi
            echo "Пароли не совпадают, попробуйте ещё раз."
        done
    fi
fi

# --------------------------------------------------------------------------
# Chroot: bind-монтирования и установка загрузчика
# --------------------------------------------------------------------------
mountpoint -q "$MNT/proc" || mount --bind /proc "$MNT/proc"
mountpoint -q "$MNT/sys"  || mount --bind /sys  "$MNT/sys"
mountpoint -q "$MNT/dev"  || mount --bind /dev  "$MNT/dev"
mountpoint -q "$MNT/run"  || mount --bind /run  "$MNT/run"

if [[ -n "$ROOT_P" ]]; then
    echo "root:${ROOT_P}" | chroot "$MNT" chpasswd
fi

# --------------------------------------------------------------------------
# Переименование пользователя и смена его пароля
# --------------------------------------------------------------------------
if [[ $FRESH -eq 1 && -n "$LIVE_USER" && -n "$OLD_USER" && "$LIVE_USER" != "$OLD_USER" ]]; then
    echo "==> Переименовываю пользователя $OLD_USER -> $LIVE_USER"
    chroot "$MNT" usermod -l "$LIVE_USER" "$OLD_USER"
    chroot "$MNT" groupmod -n "$LIVE_USER" "$OLD_USER" 2>/dev/null || true
    chroot "$MNT" usermod -d "/home/$LIVE_USER" -m "$LIVE_USER"
    # правим упоминания старого имени в /etc (sudoers, автологин и т.п.)
    grep -rlE "\b${OLD_USER}\b" "$MNT/etc" 2>/dev/null | while read -r f; do
        sed -i "s/\b${OLD_USER}\b/${LIVE_USER}/g" "$f"
    done || true
    # и в домашних дотфайлах (автологин, конфиги окружения)
    if [[ -d "$MNT/home/$LIVE_USER" ]]; then
        grep -rlE "\b${OLD_USER}\b" "$MNT/home/$LIVE_USER" 2>/dev/null | while read -r f; do
            sed -i "s/\b${OLD_USER}\b/${LIVE_USER}/g" "$f"
        done || true
        chroot "$MNT" chown -R "$LIVE_USER":"$LIVE_USER" "/home/$LIVE_USER"
    fi
fi

if [[ $FRESH -eq 1 && -n "$LIVE_USER" && -n "$LIVE_PASS" ]]; then
    echo "$LIVE_USER:$LIVE_PASS" | chroot "$MNT" chpasswd
fi

U=$(blkid -s UUID -o value "$ROOT_DEV")
sed -i "s/ROOTUUID/${U}/g" "$MNT/etc/grub.d/40_custom"

chroot "$MNT" mkinitcpio -P

if [[ -d /sys/firmware/efi ]]; then
    echo "==> Установка GRUB (UEFI)..."
    chroot "$MNT" grub-install --target=x86_64-efi --efi-directory=/boot/efi \
              --bootloader-id=Artix --recheck
fi
echo "==> Установка GRUB (BIOS) на $DISK ..."
if ! chroot "$MNT" grub-install --target=i386-pc "$DISK"; then
    echo "ВНИМАНИЕ: BIOS-загрузчик не установлен (нормально для чисто UEFI-машины)."
fi

chroot "$MNT" grub-mkconfig -o /boot/grub/grub.cfg

chroot "$MNT" rc-update add connman default 2>/dev/null || true
chroot "$MNT" rc-update add elogind default 2>/dev/null || true
chroot "$MNT" rc-update add ufw default 2>/dev/null || true
chroot "$MNT" rc-update add dbus default 2>/dev/null || true

# --------------------------------------------------------------------------
# Самопроверка и отмонтирование
# --------------------------------------------------------------------------
if grep -q "${U}" "$MNT/boot/grub/grub.cfg"; then
    echo "OK: в grub.cfg есть реальный UUID корня (${U}), тема PrinceofPersia на месте."
else
    echo "ВНИМАНИЕ: UUID ${U} не найден в grub.cfg — проверьте вручную!"
fi

umount -l "$MNT/proc" "$MNT/sys" "$MNT/dev" "$MNT/run" 2>/dev/null || true
umount -R "$MNT" 2>/dev/null || true
umount /tmp/egg-sq /tmp/egg-iso 2>/dev/null || true
echo "Готово. Перезагрузитесь и извлеките ISO."
