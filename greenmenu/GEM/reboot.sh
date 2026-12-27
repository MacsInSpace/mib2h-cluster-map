#!/bin/sh
# Green menu: restart the head unit (same call as M.I.B. apps/reboot).
PATH=/proc/boot:/sbin:/bin:/usr/bin:/usr/sbin:$PATH
export PATH

# Never reboot while M.I.B. is flashing or backing up.
for f in flash backup rccd svm vim ambient; do
    if [ -f /net/rcc/dev/shmem/$f.mib ]; then
        echo "Another process is running ($f), not rebooting."
        exit 0
    fi
done

echo "Head unit reboots in 3 seconds..."
sync; sync; sync
sleep 3
on -f rcc /usr/apps/mib2_ioc_flash reboot
exit 0
