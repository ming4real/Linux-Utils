# Linux-Utils

## Linux System Inventory

The standalone POSIX shell collector records Linux hardware, storage, software
and operating-system evidence. Run it from the repository root with:

```sh
sh tools/linux-inventory/linux-inventory.sh --basic
```

By default, inventories are written to the invocation directory’s `results/`
folder, which Git ignores. The utility has its own usage guide, changelog and
validation report. [Linux System Inventory](tools/linux-inventory/README.md)

## Linux Storage Audit

The standalone storage audit reports filesystem pressure, observed allocation
and cleanup candidates with their risks and estimated recovery. Stream a
bounded audit without local scratch storage:

```sh
sh tools/linux-storage-audit/linux-storage-audit.sh --quick --output -
```

[Linux Storage Audit](tools/linux-storage-audit/README.md)

## License

Linux-Utils is available under the [MIT License](LICENSE).
