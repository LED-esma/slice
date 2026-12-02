# Slice

A free Mac app that shows what is using your disk, as a ring chart.

![Slice](docs/screenshot.png)

## What it does

- Draws a ring chart of your folders and files, biggest first.
- Click a slice to zoom in. Click the center to go back out.
- Show in Finder opens the item where it lives.
- Move to Trash takes it away, with Undo.

## Install

Download the DMG from [Releases](https://github.com/LED-esma/slice/releases/latest), open it, and drag Slice to Applications.

Needs macOS 15 or later. Runs on Apple silicon and Intel.

## Permissions

- Slice asks for nothing when it opens.
- Folders that macOS protects, such as Desktop and Documents, show as Not scanned until you click Scan beside one.
- Full Disk Access is optional. With it, Slice measures every folder without asking.

## Privacy

Slice makes no network connections and sends nothing anywhere. It only reads file sizes.

## Build from source

You need Xcode and [xcodegen](https://github.com/yonaskolb/XcodeGen).

```bash
./build.sh
```

The app lands in `dist/Slice.app`. Without a Developer ID certificate it is signed ad hoc.

## License

MIT. See [LICENSE](LICENSE).
