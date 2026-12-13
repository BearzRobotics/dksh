# disk: partition tables and file systems, read only

`disk.dksh` reads the partition table of a disk image or device and names the file system that starts at a byte
offset. It is for the rescue-disk job: look at a Windows machine's disk from Linux before anything is mounted. It is a
shipped module: `share/dksh/lib/disk.dksh`, imported for every shell by `etc/dksh/dkshrc.d/40-disk.dksh` (rename that
file to `40-disk.dksh.disabled` to leave it out), and `help disk` describes it.

```dksh
import "disk" as disk

var d = disk.partitions("/dev/sda")       # an image works too: disk.partitions("backup.img")
print("${d.scheme}, ${len(d.partitions)} partitions\n")
for (p in d.partitions) {
	print("${p.index} ${p.type_name} ${bytes.formatSize(p.size)} ${p.filesystem}\n")
}
print("${disk.filesystem("/dev/sda2")}\n")   # "ntfs", "bitlocker", "ext4", ...; null when none it knows
```

- `disk.partitions(device)`: `{scheme, sector, disk_guid, size, partitions}`. `scheme` is `"gpt"`, `"mbr"` or `"none"`;
  `sector` 512 or 4096; `size` is the size of an image (null for a device). A partition is `{index, start, size, type,
  type_name, name, guid, bootable, filesystem}`, `start` and `size` in bytes. `name` and `guid` belong to GPT; an MBR type
  is two hex digits (`"07"`). The logical drives of an extended partition are followed.
- `disk.filesystem(device, offset = 0)`: `ntfs`, `bitlocker`, `exfat`, `refs`, `fat12`, `fat16`, `fat32`, `ext2`, `ext3`,
  `ext4`, `xfs`, `btrfs`, `swap`, `luks`, `lvm2` or `apfs`.

It only reads. A BitLocker volume is recognized and never unlocked; mounting stays the system's job (`ntfs-3g`,
`mount`). Reading a device needs the right to read it.

`tests/disk_layout.py` checks it against `sgdisk`, `sfdisk` and the `mkfs` programs, with crafted images for 4096-byte
sectors, BitLocker and LUKS, and damaged ones.
