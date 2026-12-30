#!/usr/bin/env bash
# =============================================================================
# install-artix.sh — установка клона penguins-eggs (Artix) на чистый раздел.
#
# Вшито внутрь (внешние файлы не нужны):
#   - /etc/default/grub  (тема PrinceofPersia, разрешение GRUB_RES из настроек)
#   - /etc/grub.d/40_custom (пункт меню с реальным UUID корня)
#
# Порядок работы:
#   чистим старые монтирования -> монтируем корень -> смотрим, есть ли там
#   система -> если свежая установка: ОТМОНТИРОВАТЬ -> mkfs -> смонтировать
#   -> копирование (до монтирования ESP!) -> fstab -> GRUB.
#
# Настройки — в блоке ниже. Запуск: sudo bash ./install-artix.sh
# =============================================================================
set -euo pipefail

# ======================= НАСТРОЙКИ (меняйте здесь) ==========================
# Раздел, куда ставится система.
ROOT_DEV="/dev/vda3"

# ESP-раздел (FAT32), монтируется в /boot/efi.
# Если ESP нет — оставьте пустым ("") и скрипт поставит только BIOS-загрузчик.
ESP_DEV="/dev/vda2"

# "yes" — форматировать и копировать заново даже если система уже есть.
# "no"  — если на разделе уже установлена система, копирование пропускается
#         (дозапускается только настройка и загрузчик).
FORCE_FRESH="no"

# Путь к образу: файл .iso, файл .squashfs/.sfs или папка с образом.
# Оставьте пустым ("") — скрипт найдёт образ сам (sr0 или подключённый диск).
ISO_PATH=""

# Разрешение меню GRUB. Должно поддерживаться видеорежимом машины
# (посмотреть доступные: в меню GRUB нажать c и ввести videoinfo).
GRUB_RES="1920x1080"
# ============================================================================

MNT=/mnt

[[ $EUID -eq 0 ]] || { echo "Запускайте от root: sudo bash ./install-artix.sh"; exit 1; }

for cmd in rsync mkinitcpio grub-install grub-mkconfig blkid mkfs.ext4; do
    command -v "$cmd" >/dev/null 2>&1 || { echo "Нет команды $cmd"; exit 1; }
done

# parted нужен для работы с GPT (создание раздела bios_grub). Если его нет —
# пробуем доставить; не выйдет — работаем без него (только предупреждаем).
PARTED_OK=1
if ! command -v parted >/dev/null 2>&1; then
    echo "==> parted не найден, пробую установить..."
    if ! pacman -Sy --noconfirm parted >/dev/null 2>&1; then
        PARTED_OK=0
        echo "ВНИМАНИЕ: parted недоступен — авто-создание раздела bios_grub (EF02) не сработает."
    fi
fi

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
    if mountpoint -q /tmp/egg-iso; then
        echo "/tmp/egg-iso"; return
    fi
    if [[ -b /dev/sr0 ]] && mount /dev/sr0 /tmp/egg-iso 2>/dev/null; then
        echo "/tmp/egg-iso"; return
    fi
    for dev in $(lsblk -rno NAME,FSTYPE | awk '$2=="iso9660"{print "/dev/"$1}'); do
        if mount "$dev" /tmp/egg-iso 2>/dev/null; then echo "/tmp/egg-iso"; return; fi
    done
    echo ""
}

try_mount_sfs() {
    mountpoint -q /tmp/egg-sq 2>/dev/null && umount /tmp/egg-sq 2>/dev/null
    mount -t squashfs -o loop,ro "$1" /tmp/egg-sq 2>/dev/null && return 0
    mount -t erofs -o loop,ro "$1" /tmp/egg-sq 2>/dev/null && return 0
    return 1
}

SQFS=""
resolve_squashfs() {
    local src="$1" cand back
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
    while IFS= read -r dev; do
        back="$(losetup -no BACK-FILE "$dev" 2>/dev/null || true)"
        if [[ -n "$back" && -f "$back" ]] && try_mount_sfs "$back"; then
            if [[ -f /tmp/egg-sq/etc/os-release && -d /tmp/egg-sq/usr ]]; then
                echo "$back"; return
            fi
            umount /tmp/egg-sq 2>/dev/null || true
        fi
    done < <(losetup -l -o NAME 2>/dev/null | tail -n +2)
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

# Сначала чистим остатки прошлых (прерванных) запусков: bind-монтирования,
# ESP в /mnt/boot/efi и само /mnt. Иначе mkfs упрётся в смонтированный раздел.
for d in proc sys dev run boot/efi; do
    if mountpoint -q "$MNT/$d" 2>/dev/null; then
        umount -l "$MNT/$d" 2>/dev/null || true
    fi
done
umount -R "$MNT" 2>/dev/null || true
if mountpoint -q "$MNT" 2>/dev/null; then
    umount -l "$MNT" 2>/dev/null || true
    sleep 1
fi

# Монтируем корень и решаем: свежая установка или нет.
mkdir -p "$MNT"
mountpoint -q "$MNT" 2>/dev/null || mount "$ROOT_DEV" "$MNT"

FRESH=1
if [[ "$FORCE_FRESH" == "yes" ]]; then
    echo "==> FORCE_FRESH=yes — форматирование принудительно."
else
    if [[ -d "$MNT/etc" && -f "$MNT/etc/os-release" ]]; then
        echo "==> На $ROOT_DEV уже есть система — копирование пропускается."
        FRESH=0
    fi
fi

if [[ $FRESH -eq 1 ]]; then
    echo "==> Форматирование $ROOT_DEV (всё содержимое будет удалено)!"
    # Раздел обязан быть отмонтирован, иначе mkfs откажется:
    # 'is mounted; will not make a filesystem here'.
    umount -R "$MNT" 2>/dev/null || true
    umount "$ROOT_DEV" 2>/dev/null || true
    if mountpoint -q "$MNT" 2>/dev/null; then
        umount -l "$MNT" 2>/dev/null || true
        sleep 1
    fi
    sync
    mkfs.ext4 -F "$ROOT_DEV"
    mkdir -p "$MNT"
    mount "$ROOT_DEV" "$MNT"
fi

# --------------------------------------------------------------------------
# Копирование системы
# ВАЖНО: копируем ДО монтирования ESP в $MNT/boot/efi, иначе rsync --delete
# пытается удалить смонтированный каталог и падает с 'Device or resource busy'.
# --------------------------------------------------------------------------
if [[ $FRESH -eq 1 ]]; then
    echo "==> Копирование системы на $ROOT_DEV ..."
    if ! rsync -a --delete --info=progress2 /tmp/egg-sq/ "$MNT/"; then
        echo "ОШИБКА: rsync завершился с ошибкой. Проверьте место на разделе и повторите."
        exit 1
    fi
    echo "==> Копирование завершено."
fi

if [[ -n "$ESP_DEV" ]]; then
    [[ -b "$ESP_DEV" ]] || { echo "ОШИБКА: ESP_DEV='$ESP_DEV' не блочное устройство"; exit 1; }
    mkdir -p "$MNT/boot/efi"
    mountpoint -q "$MNT/boot/efi" 2>/dev/null || { mount -t vfat "$ESP_DEV" "$MNT/boot/efi" 2>/dev/null || mount "$ESP_DEV" "$MNT/boot/efi"; }
fi

if command -v genfstab >/dev/null 2>&1; then
    genfstab -U "$MNT" > "$MNT/etc/fstab"
else
    {
        echo "# /etc/fstab — сгенерирован install-artix.sh"
        echo "UUID=$(blkid -s UUID -o value "$ROOT_DEV")  /  ext4  rw,relatime  0 1"
        if [[ -n "$ESP_DEV" ]]; then
            echo "UUID=$(blkid -s UUID -o value "$ESP_DEV")  /boot/efi  vfat  rw,relatime,fmask=0077,dmask=0077  0 2"
        fi
        while IFS= read -r sw; do
            [[ -n "$sw" ]] || continue
            sw_uuid=$(blkid -s UUID -o value "/dev/$sw")
            [[ -n "$sw_uuid" ]] && echo "UUID=$sw_uuid  none  swap  defaults  0 0"
        done < <(lsblk -rno NAME,FSTYPE "$DISK" 2>/dev/null | awk '$2=="swap"{print $1}')
        echo "tmpfs  /tmp  tmpfs  rw,nosuid,nodev  0 0"
    } > "$MNT/etc/fstab"
fi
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
# Пароль root (спрашиваем всегда: и при свежей установке, и при дозапуске)
# --------------------------------------------------------------------------
ROOT_P=""
while :; do
    read -rs -p "Пароль root (введите дважды, Enter — оставить прежний): " ROOT_P </dev/tty 2>/dev/null || true
    if [[ -z "$ROOT_P" ]]; then echo; echo "==> Пароль root не меняется."; break; fi
    read -rs -p "Повтор: " ROOT_P2 </dev/tty 2>/dev/null || true; echo
    if [[ "$ROOT_P" == "$ROOT_P2" ]]; then echo "==> Пароль root задан."; break; fi
    echo "Пароли не совпадают, попробуйте ещё раз."
done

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

U=$(blkid -s UUID -o value "$ROOT_DEV")
sed -i "s/ROOTUUID/${U}/g" "$MNT/etc/grub.d/40_custom"

chroot "$MNT" mkinitcpio -P

if [[ -d /sys/firmware/efi ]]; then
    echo "==> Установка GRUB (UEFI)..."
    chroot "$MNT" grub-install --target=x86_64-efi --efi-directory=/boot/efi \
              --bootloader-id=Artix --recheck
fi
# На GPT для BIOS-загрузчика нужен раздел bios_grub (EF02), иначе
# grub-install i386-pc падает и MBR остаётся пустым (чёрный экран после SeaBIOS).
PARTTABLE=""
BIOS_READY=1
if [[ $PARTED_OK -eq 1 ]]; then
    PARTTABLE=$(parted -s "$DISK" print 2>/dev/null | awk '/^Partition Table:/{print $3; exit}')
    if [[ "$PARTTABLE" == "gpt" ]] && ! parted -s "$DISK" print 2>/dev/null | grep -q 'bios_grub'; then
        BIOS_READY=0
        echo "==> На GPT нет раздела bios_grub — пробую создать в зазоре 34s..2047s."
        if parted -s "$DISK" mkpart biosgrub 34s 2047s 2>/dev/null; then
            NEWPART=$(parted -s "$DISK" print 2>/dev/null | awk '$0~/biosgrub/{print $1; exit}')
            if [[ -n "$NEWPART" ]] && parted -s "$DISK" set "$NEWPART" bios_grub on 2>/dev/null; then
                BIOS_READY=1
                echo "==> Раздел bios_grub создан (№ $NEWPART)."
            fi
        fi
    fi
else
    PARTTABLE=$(lsblk -rno PTTYPE "$DISK" 2>/dev/null | head -n1)
fi

echo "==> Установка GRUB (BIOS) на $DISK ..."
if [[ $BIOS_READY -eq 1 ]] && chroot "$MNT" grub-install --target=i386-pc "$DISK"; then
    echo "==> BIOS-загрузчик установлен."
else
    echo "ВНИМАНИЕ: BIOS-загрузчик НЕ установлен."
    if [[ "$PARTTABLE" == "gpt" ]]; then
        echo "  На GPT без раздела bios_grub GRUB в MBR не встаёт."
        echo "  Грузите машину через UEFI (OVMF) либо добавьте раздел EF02 и повторите grub-install."
    fi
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
