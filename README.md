# Sweep

A disk cleaner and Mac health monitor for macOS. Built as a replacement for
CleanMyMac, which charges a subscription for the same handful of checks.

## Using it

The sidebar holds seven scans. Each one shows what it found, lets you untick
anything you want to keep, and only then removes it.

- **Smart Care** -- every check below at once, in one pass.
- **Cleanup** -- caches, logs and build leftovers you will never miss.
- **Performance** -- things launching at login behind your back.
- **Applications** -- which apps are biggest, and removing them cleanly
  (the app plus the support files, caches and preferences it leaves behind).
- **Duplicates** -- the same file saved four times, matched byte for byte.
  Images are also compared by content, so re-saved copies still match.
- **My Clutter** -- huge, forgotten files in your home folder.
- **Space Lens** -- walk the drive folder by folder and see where it all went.

**My Activity** at the foot of the sidebar keeps a running log of everything
Sweep has cleared, and shows how the Mac is doing right now.

## The health score

One number built from seven measured things: free storage, days since restart,
memory pressure, swap used, CPU load, drive health and startup items. Each
carries a different weight, and anything dragging the score down comes with a
line saying what to do about it.

Sweep also watches memory pressure in the background and raises a panel when
the Mac starts swapping hard.

## Safety

Nothing is deleted without being shown to you first. A built-in safety list
keeps Sweep away from files that look like junk but are not -- active app
support data, anything inside a running app, and system paths that should
never be touched.

Removing system-level leftovers needs a root helper. Sweep asks for it only
when a scan actually finds something there, and never hands root a path it
was given by something else.

## Permissions

Full Disk Access, so Sweep can measure and clean caches across your Library
folders. Without it, the scans still run but see much less.

The build signs with a stable local certificate rather than ad-hoc,
specifically so macOS keeps that Full Disk Access grant across rebuilds
instead of dropping it every time.

## Building it again

    ./build.sh

Produces `dist/Sweep.app`. If the local signing certificate is missing it
falls back to ad-hoc and says so -- the app still works, but Full Disk Access
has to be granted again.
