# EasyMoveResize_Mac

EasyMoveResize is a macOS menu bar utility that lets you move and resize windows with keyboard modifiers and mouse movement. It brings the window under your pointer to the front when you start a gesture.

- **Move** — Hold Control + Command and move the mouse.
- **Resize** — Hold Control + Command + Shift and move the mouse to resize from the right and bottom edges.

No mouse click is needed. Use the menu bar icon to change the shortcut modifiers or enable Launch at Login. The app remembers your shortcut settings.

## Build and run

Requires macOS 13 or later and the Xcode Command Line Tools.

```sh
./build.sh
```

Move the resulting `EasyMoveResize.app` to Applications and open it. When prompted, allow EasyMoveResize under **System Settings → Privacy & Security → Accessibility** so it can move and resize windows.
