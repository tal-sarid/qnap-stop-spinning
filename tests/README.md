# Tests

`run.sh` runs the real scripts against a simulated NAS and checks what they did. It needs no NAS and no
administrator rights, and does not touch real disks.

## Run them

You need bash and the usual Linux tools. On Windows, use Git Bash, which is where they were run so far.
macOS is not supported.

```sh
tests/run.sh                      # all tests, takes up to a few minutes
tests/run.sh swap cache           # only these
TEST_SHELL=dash tests/run.sh      # run the scripts with another shell, the default is sh
```

Each test prints `ok` or `FAILED`. A failed test also shows what was expected and what the script
printed. The exit code is 0 only if all of them passed.

## What is simulated

Each test gets its own NAS in a temporary folder, which is deleted at the end:

- **Disks:** 2 HDDs, 2 SSDs and a USB HDD, as small text files like those Linux has in `/sys` and `/proc`.
- **System mirrors:** `md9` and `md13`, on all disks except the USB one.
- **Swap:** one area on the HDDs and one on the SSDs.
- **A volume** with a few folders and a file.
- **Commands:** `mdadm`, `swapoff`, `mount`, `umount`, `sync`, `python`, `getcfg`, `logger` and `write_log` are
  replaced by small stand-ins. They change the simulated files, and most of them note how they were called.

A test changes something, for example marks an SSD as faulty, runs a script, and compares its output, exit
code, event log messages and the disks left in the mirrors with what is expected.

## What is tested

| Test | What it checks |
|---|---|
| `detach_attach_sync` | The normal use: only the HDDs are taken out and put back, and the USB disk is left alone |
| `mirrors_dry_run` | `--dry-run` shows the right plan and changes nothing |
| `mirrors_all_problems_at_once` | Wrong QTS version, no bitmap, a faulty SSD and a waiting firmware update are all reported, and nothing is changed |
| `one_ssd` | One SSD is refused by default, and accepted with `MIN_SSDS=1` |
| `hdds_only` | A NAS without SSDs is always refused, also with a wrong `MIN_SSDS` |
| `only_hdds_are_detached` | The last check before each removal stops if the disk is not an HDD |
| `unsupported_can_attach` | `attach` works on an unsupported system, and `detach` doesn't |
| `hold` | `--hold` blocks `detach` and `sync`, also after a restart, until `--unhold` |
| `hold_not_saved` | A hold that can't be set or ended is reported, and no HDD is taken out |
| `failed_copy_keeps_hdds` | If an HDD can't be put back, `sync` leaves the others attached |
| `parallel_runs` | A second run waits for the first |
| `mirrors_other_cases` | Older mirror format, busy disk, leftover lock, ambiguous partitions, wrong options, no administrator rights |
| `swap` | Only the HDD swap is turned off, and the memory and swap numbers are right |
| `swap_kinds` | Swap on both kinds of disks, in a file or on unknown disks stays on |
| `cache` | Listing, `check` and `renew` work, and no file is lost |
| `cache_renew_not_needed` | `renew` is skipped if the volume doesn't save last read times, and listing is refused if it saves them on every read |
| `cache_problems` | Missing volume, no volume set, and a failed `renew` are reported |

## What is not tested

The simulation only knows what we told it about QNAP. These need a real NAS:

- Whether QTS and its versions of the commands behave as simulated.
- Whether Linux really copies the mirrors, saves the last read times, or keeps listings in memory.
- Whether the HDDs really go to sleep.
- Restarts, firmware updates, and starting from an HDD after the SSDs failed.
