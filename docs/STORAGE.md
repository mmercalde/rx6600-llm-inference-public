# Storage layout for LLM models (central library + local copies)

Set up 2026-11-28. Addresses in this file are the real LAN addresses (private range, not reachable from
outside), unlike the placeholders used elsewhere in this mirror.

| Machine | Proxmox host | Worker |
|---|---|---|
| Zeus | 192.168.3.128 | VM101 at 192.168.3.177 (DHCP, not yet pinned) |
| rrig6600 (rig A) | 192.168.3.121 | CT100 at 192.168.3.122 |
| rrig6600b (rig B) | 192.168.3.155 | CT100 at 192.168.3.156 |
| rrig6600c (rig C) | 192.168.3.163 | CT100 at 192.168.3.164 |

## Why two levels

All hosts are on 1 GbE. A 20 GB model takes about 3 minutes to copy over that link. So models are
downloaded **once** into a central library, and each rig keeps a **local copy** of the models it runs.
A model loads from the rig's own drive: fast, and it does not depend on Zeus being up.

## Where things are

| What | Host path | Seen inside the container as | Access |
|---|---|---|---|
| Central library | Zeus Proxmox host: `/mnt/crucial-bk/models` (Crucial P310, shares ~496 GB with VM backups) | VM101: `/mnt/models-library` | VM101 read-write; rigs read-only |
| Library, on each rig host | `/mnt/models-library` (NFS mount of the above) | not mounted in containers | read-only |
| Local models, each rig | `/mnt/sata/models` (the old 256 GB bare-metal SATA drive, ~222 GB free) | CT100: `/mnt/models`; rig C also CT110: `/mnt/models` | read-write |
| Scratch, each rig | `/mnt/sata/tfm` | CT100: `/mnt/tfm` | read-write |
| Container backups, each rig | `/mnt/sata/dump` (Proxmox storage `sata`) | n/a | Proxmox |

Rule of thumb: keep the library under about 200 GB until the size of the weekly VM backup that shares
the drive is known.

## Download a model (once)

On VM101, into the library:

```
cd /mnt/models-library
huggingface-cli download <repo> <file>.gguf --local-dir .
```

## Put a model on a rig

On the rig's **Proxmox host** (not inside the container):

```
model-sync                      # no name: list what is in the library
model-sync <file-or-folder>     # copy it to /mnt/sata/models
```

`model-sync` is `/usr/local/bin/model-sync`, a two-line rsync wrapper:
`rsync -a --info=progress2 /mnt/models-library/<name> /mnt/sata/models/`.

Inside CT100 the model is then at `/mnt/models/<name>`. Point `llama-server` / `rpc-server` there.

## How it is wired (to rebuild after a reinstall)

Zeus Proxmox host:

```
apt-get install -y nfs-kernel-server
mkdir -p /mnt/crucial-bk/models && chown 1000:1000 /mnt/crucial-bk/models
# /etc/exports
/mnt/crucial-bk/models 192.168.3.177(rw,sync,no_subtree_check) 192.168.3.121(ro,sync,no_subtree_check) 192.168.3.155(ro,sync,no_subtree_check) 192.168.3.163(ro,sync,no_subtree_check)
exportfs -ra && systemctl enable --now nfs-server
```

One line in `/etc/fstab`. The two differ: read-only on the rigs, read-write on VM101.

```
# each rig host (read-only)
192.168.3.128:/mnt/crucial-bk/models /mnt/models-library nfs ro,nofail,x-systemd.automount,_netdev 0 0
# VM101 (read-write)
192.168.3.128:/mnt/crucial-bk/models /mnt/models-library nfs defaults,nofail,x-systemd.automount,_netdev 0 0
```

Writes need matching user ids: the library is owned by `1000:1000` and NFS squashes root, so VM101 writes
as uid 1000 (the normal user there). A different uid, or root, cannot write.

Each rig host, the local drive and the container mounts:

```
# /etc/fstab
UUID=<sata-partition-uuid> /mnt/sata ext4 defaults,nofail 0 2
pvesm add dir sata --path /mnt/sata --content backup --is_mountpoint 1
pct set 100 -mp0 /mnt/sata/models,mp=/mnt/models -mp1 /mnt/sata/tfm,mp=/mnt/tfm
pct set 110 -mp0 /mnt/sata/models,mp=/mnt/models      # rig C only
```

### Permissions (checked 2026-11-28)

- **The containers are privileged.** CT100 on all three rigs and CT110 on rig C have no `unprivileged` line in
  `/etc/pve/lxc/<id>.conf`, which in Proxmox means privileged. A user id inside the container is the same
  user id on the host, so there is no `100000` offset to allow for.
- **Library files must stay readable by everyone** (files `644` or `664`, folders `755`). `model-sync` runs as
  root on the rig host, and NFS maps root to `nobody`, so a file only its owner can read will not copy. Today
  every file and folder in the library passes.
- **Synced models can be removed from inside a container.** `rsync -a` keeps the library owner `1000:1000`,
  which is the normal user inside the container, so that user (or root) can delete or replace a local copy.
  The library itself stays read-only to the rigs, so nothing is lost there.
- **Who can write the local folders.** Root in the container can write both. The normal user (uid 1000) can
  write only a folder it owns. On 2026-11-28 `/mnt/sata/models` was `1000:1000` on rig C and `root` on
  rigs A and B; `/mnt/sata/tfm` was `root` on all three. To let uid 1000 write, on each rig host:
  `chown 1000:1000 /mnt/sata/models /mnt/sata/tfm`.

## If a drive does not mount

`/mnt/sata` (rigs) and `/mnt/crucial-bk` (Zeus) are mounted with `nofail`, so a missing drive does not stop
the boot. To keep a missing drive from being silently replaced by the root disk, the empty mount-point
folders underneath are locked (`chattr +i`, set through a bind mount of `/`). With the drive absent:

- nothing can be written at `/mnt/sata/...`, so the root disk cannot fill up;
- `/mnt/sata/models` and `/mnt/sata/tfm` do not exist, so CT100 fails to start with a clear error
  instead of running on empty folders.

To redo the lock after a reinstall (drive unmounted or not, it does not matter):

```
mkdir -p /mnt/.rootview && mount --bind / /mnt/.rootview
chattr +i /mnt/.rootview/mnt/sata        # /mnt/crucial-bk on Zeus
umount /mnt/.rootview && rmdir /mnt/.rootview
```

## Related host changes made the same day

- Every rig, and Zeus, now boots Proxmox first. The bare-metal Ubuntu installs are gone (their drives are
  the `sata` storage above, and Zeus's Crucial drive). `boot-proxmox` is no longer needed.
- On each rig the network card is named `lan0` by its hardware address
  (`/etc/systemd/network/10-lan0.link`), and the bridge uses `lan0`. Before, the name depended on how many
  GPUs were detected, so a rig booted with the GPU power supply off came up with no network.
- CT100 starts at boot on all three rigs.

## Notes

- `~/models` inside CT100 on rig C is now a link to `/mnt/models`, so old paths keep working.
- After the first weekly VM backup, check how much of the shared drive it takes: `du -sh /mnt/crucial-bk/*`
  on the Zeus host.
- The library is plain NFS with no authentication beyond the client address list. LAN only.
