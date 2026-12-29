# QNAP, stop spinning my hard disks!

Lets the hard disks (HDDs) of a QNAP NAS sleep, if it also has SSDs.

QNAP keeps a copy of its system area on every disk and writes to it regularly. So the HDDs never
sleep, even if all your apps are on SSDs. These scripts keep the system area on the SSDs only, and
sync it to the HDDs once a day.

| Script | What it does | |
|---|---|---|
| `system-mirrors.sh` | Takes the HDDs out of the system mirrors (`md9`, `md13`) and syncs them daily | Main script |
| `hdd-swap-off.sh` | Turns off the swap areas that are only on HDDs | Optional |
| `cache-listings.sh` | Keeps folder listings in memory, so that apps looking for new files don't wake the HDDs | Optional |

Your data volumes stay as they are.

> [!WARNING]
> **This is a beta that changes how your NAS stores its system area. Use it at your own risk, and have
> a backup.** It has only been tested on one NAS so far: **QNAP TS-453D** (Intel J4125, 4 HDDs, and
> 2 M.2 SSDs on a QNAP QM2 card) with **QTS 5.2.11.3683**.
>
> - Between daily syncs, only the SSDs have an up-to-date system area. If all of them fail, the copies
>   on the HDDs can be up to a day old. Starting the NAS from such a copy has not been tested.
> - **[Put the HDDs back](#before-a-firmware-update) before every firmware update.**

## Requirements

- QTS 5. QuTS hero and other versions are not supported, and the first two scripts refuse to run there.
- SSDs that are part of the system mirrors: two or more, or one if you
  [allow it](#2-change-the-settings). It does not help a NAS with only HDDs.
- HDD standby turned on in the Control Panel, under System -> Hardware -> General.
- SSH access with an administrator account.
- Your apps and their data on the SSDs. Anything that uses files on the HDDs still wakes them.

## Installation

### 1. Copy the files

Download this repository, copy its folder to a shared folder of your NAS, and connect with SSH. Then
copy the scripts to `/etc/config`, which is kept after a restart. Replace `Public` with your shared folder:

```sh
sudo mkdir -p /etc/config/qnap-stop-spinning
cd /share/Public/qnap-stop-spinning
sudo cp *.sh settings.conf /etc/config/qnap-stop-spinning/
sudo chmod +x /etc/config/qnap-stop-spinning/*.sh
cd /etc/config/qnap-stop-spinning
```

### 2. Change the settings

`settings.conf` has two settings:

- `MIN_SSDS`: how many healthy SSDs must hold the system area. The default is 2.
- `CACHE_VOLUMES`: the volumes on your HDDs. Only needed for `cache-listings.sh`.

### 3. Check whether your NAS is compatible

This runs all checks and shows what would happen, without changing anything:

```sh
sudo ./system-mirrors.sh detach --dry-run
```

Continue only if it says `COMPATIBLE`, and the listed partitions are really on your HDDs. The same
checks run before every real change.

### 4. Try it

```sh
sudo ./system-mirrors.sh detach
sudo ./system-mirrors.sh status
sudo ./system-mirrors.sh attach
```

`attach` waits until the HDDs are up to date again, usually a few minutes at most.

If you want the optional scripts, try them too:

```sh
sudo ./hdd-swap-off.sh --dry-run
sudo ./cache-listings.sh check
```

- **Swap:** it shows how much memory and swap you have, and how much swap would be left. It's up to you
  to decide whether that is enough. With too little, apps can crash when the memory is full.
- **Listings:** `check` lists everything twice and shows both times. If the second is short, listings
  stay in memory. If both are short, they already were. It also tells you whether you need
  [`renew`](#why-renew).

### 5. Run it after every startup

QNAP adds the HDDs back and turns their swap on at every startup. Follow QNAP's guide
[Running Your Own Application at Startup](https://www.qnap.com/en/how-to/faq/article/running-your-own-application-at-startup)
and add this line to `autorun.sh`. Keep any lines that are already there:

```sh
(sleep 300; /etc/config/qnap-stop-spinning/system-mirrors.sh detach) >/dev/null 2>&1 &
```

Or this one, to also turn off the swap on HDDs:

```sh
(sleep 300; /etc/config/qnap-stop-spinning/hdd-swap-off.sh; /etc/config/qnap-stop-spinning/system-mirrors.sh detach) >/dev/null 2>&1 &
```

It waits 5 minutes, so that QNAP has finished adding the HDDs.

To check it, open the Control Panel, under System -> Hardware -> General. "Run user defined startup" must be turned on, and "View autorun.sh" must show the line you added.

### 6. Run it on a schedule

Follow QNAP's guide
[How to add jobs to crontab](https://www.qnap.com/en/how-to/faq/article/how-to-add-jobs-to-crontab-to-schedule-a-job)
and add this line to `/etc/config/crontab`, for the daily sync at 3:05:

```
5 3 * * * /etc/config/qnap-stop-spinning/system-mirrors.sh sync >/dev/null 2>&1
```

To also keep the listings in memory, add this one:

```
*/5 * * * * /etc/config/qnap-stop-spinning/cache-listings.sh >/dev/null 2>&1
```

And this one, if `cache-listings.sh check` said that `renew` is needed:

```
12 3 * * * /etc/config/qnap-stop-spinning/cache-listings.sh renew >/dev/null 2>&1
```

The sync wakes the HDDs once a day, so choose a time when they are awake anyway. Keep `renew` a few
minutes after it. Then load the new schedule, as in the guide:

```sh
sudo crontab /etc/config/crontab && sudo /etc/init.d/crond.sh restart
```

Results and problems appear in QNAP's event log. Listing every 5 minutes is not reported there.

#### Why renew?

Linux can save the time when each folder was last read. With the usual setting (`relatime`), reading a
folder saves a new time if the old one is more than a day old. That is a write to the HDD, so **even a
listing that comes from memory can wake it**, and at a different time for each folder.

`renew` updates the times of all folders together, once a day, while the HDDs are awake after the sync.
The listings during the rest of the day then have nothing to save.

It depends on how the volume is mounted, and `check` tells you which one you have:

| Last read times | Every 5 minutes | Daily `renew` |
|---|---|---|
| Saved about once a day (`relatime`) | Yes | Needed |
| Not saved (`noatime`, `nodiratime`) | Yes | Not needed, and does nothing |
| Saved on every read | Doesn't help: each listing would wake the HDDs, so the script refuses | No |

## Before a firmware update

1. Put the HDDs back, and wait for `all HDDs are attached and in sync`:

   ```sh
   sudo /etc/config/qnap-stop-spinning/system-mirrors.sh attach --hold
   ```

   With `--hold`, `detach` and `sync` do nothing until you end the hold, also after a restart or a
   power failure.
2. Update, and restart as often as needed.
3. When the update is finished and the NAS works well, check that everything is still in place:
   - **Startup:** in the Control Panel, under System -> Hardware -> General, "Run user defined startup" is still turned on, and "View autorun.sh" still shows your line.
   - **Schedule:** this still shows your lines:

     ```sh
     sudo crontab -l | grep qnap-stop-spinning
     ```

4. End the hold and take the HDDs out again:

   ```sh
   sudo /etc/config/qnap-stop-spinning/system-mirrors.sh detach --unhold
   ```

Do the same when you replace or add a disk, and end the hold only when the rebuild has finished.

The HDDs don't sleep during a hold. If you forget to end it, the daily sync reminds you in QNAP's event
log, and `system-mirrors.sh status` shows it too.

## Uninstall

1. Remove the lines from `autorun.sh` and `/etc/config/crontab`, and load the schedule again.
2. Put the HDDs back: `sudo /etc/config/qnap-stop-spinning/system-mirrors.sh attach`
3. Restart the NAS. This also turns the HDD swap back on.
4. Delete the scripts: `sudo rm -r /etc/config/qnap-stop-spinning`

If `attach` ever fails, a restart normally helps too, because QNAP adds the HDDs back itself. Take the
line out of `autorun.sh` first, so they stay attached.

## Tests

The scripts are tested against a simulated NAS. See [tests/README.md](tests/README.md).

They were also tested by hand on a QNAP TS-453D with QTS 5.2.11.3683:

- The compatibility check, and refusing when there are too few SSDs
- `attach`, `detach`, `sync` and the hold, also after a restart
- Turning off the swap on HDDs
- `cache-listings.sh`, with `check` and `renew`
- Running from `autorun.sh` and from cron

Not tested on a real NAS yet: a firmware update, replacing a disk, using only one SSD, and starting the NAS
after its SSDs failed.

## License

[MIT](LICENSE)
