# Drive intake and recovery

DriveManager should be the place to identify, test, catalog, image, and recover data from loose SATA disks, external enclosures, and USB flash drives. The first release prioritizes cataloging and imaging the box of drives. Loose NAS and Drobo members can be cataloged and imaged in this release. Reconstructing arrays and exporting files from them follows separately.

## Workflow

1. **Identify the disk.** Show the physical source, capacity, logical sector size, dock or USB connection, hardware identity where available, and SMART status. Keep the catalog entry after unplugging. Use the drive's own verified identity when available. When identity is missing or ambiguous, ask the operator to link the disk to a sticker label or create a new record. A dock serial, BSD device name, or matching model and capacity alone cannot identify loose media.
2. **Inspect what is on it.** Run a bounded, read-only probe when requested. Show the partition map, partition type, and detected filesystem or storage signature in separate fields. Record offsets, sector sizes, and any conflicting evidence. Support whole-disk filesystems as well as partitioned drives. Report read errors, unknown formats, suspected array members, and locked volumes as distinct outcomes. Offer a shallow file and folder listing for readable formats, with file-type counts for the entries actually scanned.
3. **Image drives that may hold valuable data.** Offer a resumable raw image using GNU ddrescue, with its mapfile and a manifest recording the intended source, destination, and imaging status. Report rescued, unreadable, and unattempted ranges. A checksum of the output documents the captured bytes and is recorded alongside mapfile coverage. Subsequent inspection can open the image directly, without attaching it as a macOS volume.
4. **Test drives being evaluated for reuse.** Keep existing SMART collection and short and extended self-tests. Add a host-side read check for flash media and bridges without SMART. Distinguish a quick sample from a sequential surface scan and record bytes covered and read errors. Surface tests are opt-in. For suspect drives with data to save, the default action is imaging before an extended test. Existing write benchmarks remain a separate action on a mounted writable volume.
5. **Document the result.** Extend the Drives catalog and its report with drive labels, source notes, inspection results, health and test history, image paths and coverage, and a disposition. Import existing SMART-backed records with their labels, notes, and history. Save human-readable Markdown and structured JSON. File names and directory snapshots stay local and are optional in exported reports.

## Tooling and app boundaries

| Approach | Tradeoff |
| --- | --- |
| Shared Swift package and versioned JSON CLI | Reuses detection, jobs, and report types in both apps and provides a scriptable interface. Each app can ship independently. Shared cross-app job control would need a service. |
| Shared XPC service | Gives both apps a single process to own hardware access and job lifetimes. Introduces service installation, signing, authorization, and upgrade coordination. |
| Direct CLI calls within each app | Has the smallest initial integration cost. Each app would separately maintain tool validation, result parsing, and imaging behavior. |

The proposed first implementation is a Swift package developed with DriveManager and exercised through a versioned JSON CLI. DriveManager owns the catalog and user workflow. USBSmart provides SATA identity, SMART data, and self-tests through its existing CLI and can reuse the package for inspection and imaging. Drobo continues to supply chassis and bay information through its existing interfaces. It can use the shared tooling for exposed logical volumes and direct the user to DriveManager for loose members. Extract the package to its own repository once the second consumer validates the API. Add a narrowly scoped XPC service if access requirements or shared job ownership justify it.

Keep macOS inventory and native volume information in IOKit and Disk Arbitration. Start filesystem inspection with The Sleuth Kit CLI, using its partition and filesystem tools to inspect GPT, MBR, Apple partition maps, ext2/3/4, NTFS, FAT/exFAT, HFS+, and supported APFS layouts. Verify each capability against the shipped tool version. Treat other Linux and Windows formats, encryption, and RAID signatures as separate capabilities. Add recognizers only with documented signatures and representative fixtures. Report tool installation and version problems separately from disk format detection.

Recovery after the first release should start with browsing and exporting files from supported images to a separate volume. Consider deleted-file recovery and carving as distinct operations with distinct results. Test QNAP QTS configurations with Linux RAID and LVM tooling and QuTS hero with OpenZFS, using copies of member images and verifying compatibility against real layouts. Drobo BeyondRAID requires a dedicated reconstruction backend or a documented handoff to a tool that handles the disk pack. Preserve each member's label, original bay if known, and geometry to support that handoff.

## Source integrity and verification

Open original media read-only in the inspection and imaging paths. macOS can independently auto-mount a recognized volume. Check mount state before imaging and require normal unmount of mounted source volumes. Recovery work must use a separate destination. Resolve the destination volume's backing disks, require an image file and mapfile, and reject destinations backed by the selected source or whose relationship cannot be established. On resume, recheck the physical source identity, geometry, and image/mapfile pairing. Refuse a mismatched source after reconnect or device-number reuse. Use explicit arguments and verified tool paths. Crash and disconnect recovery must retain a usable mapfile and visibly incomplete status.

Use generated GPT, MBR, and whole-disk images with representative filesystems, including 4K logical sectors, unsupported signatures, and truncated metadata. Test disconnect and resume, ambiguous identity, blocked source destinations, legacy catalog import, and report export. Verify on a known-good SATA disk in a dock and a flash drive without SMART before using a suspect drive. For the physical inventory, keep intentionally opened image files out of automatic discovery and preserve checks for Apple developer images and remembered image entries.

## References

- [The Sleuth Kit filesystem and volume-system support](https://www.sleuthkit.org/sleuthkit/desc.php)
- [GNU ddrescue manual](https://www.gnu.org/software/ddrescue/manual/ddrescue_manual.html)
- [QNAP comparison of QTS and QuTS hero](https://www.qnap.com/en-uk/how-to/faq/article/can-i-switch-my-nas-os-a-practical-guide-between-qts-and-quts-hero)
- [OpenZFS pool import](https://openzfs.github.io/openzfs-docs/man/master/8/zpool-import.8.html)
- [UFS Explorer BeyondRAID Assistant](https://www.ufsexplorer.com/manual/standard/drobo-beyond-raid-assistant/)
