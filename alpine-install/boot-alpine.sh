#!/system/bin/sh
# Run after boot: wait for Android to finish booting, start daemonized Alpine/sshd,
# wait 1 minute, and kill Android UI if the screen is still locked.

until [ "$(getprop sys.boot_completed)" = "1" ]; do
    sleep 2
done

# Mount Alpine chroot and start sshd daemon in the background
/data/local/start-alpine.sh /bin/sh -c 'exit 0'

# Give the user 1 minute to unlock the screen if interactive Android access is needed
sleep 60

if dumpsys window policy | grep -q "mShowingLockscreen=true"; then
    stop
fi
