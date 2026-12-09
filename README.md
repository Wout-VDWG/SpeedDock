# SpeedDock

SpeedDock adds two small panels next to the macOS Dock, one on each side, filled with
one-click tools. It doesn't replace the Dock, but sits on either side of it. When the Dock grows,
shrinks, hides or moves to another edge or display, the panels move with it, and when
space runs out, you decide what modules hide first.

## Modules

| Module | What it does |
|---|---|
| File Shelf | Park files and pick them up later. |
| Clipboard | Your last 10 copies. |
| Keep Awake | Keeps the Mac from sleeping. |
| Quick Note | A scratchpad that stays until you clear it. |
| Color Picker | Pick a colour anywhere on screen and copy it. |
| Magnifier | A loupe that follows the pointer. |
| Localhost | Dev servers running on this Mac. |
| Day Progress | How much of your workday is left. |
| Stopwatch | Time how long something takes. |
| Shortcuts | Run your Shortcuts with one click. |
| Lock Screen | Locks the Mac right away. |
| Appearance | Switch the Mac between Light, Dark and Automatic. |
| Touch Screen | Turn the touch display on or off. |
| Logo Light | Dim or turn off the glowing logo on the lid. |
| Window Presets | Save where your windows are and put them back with a click. |

Turn modules on or off in Settings › Modules, drag them between panels in Settings ›
Panels, and choose which ones hide first in Settings › Priority. Touch Screen and Logo
Light only appear on Macs with that hardware.

Settings › General also has a **Dock lock**, which stops the Dock from jumping to
another display when the pointer pushes against that display's bottom edge, without having to
turn off "Displays have separate Spaces" in system settings.

## Requirements

- macOS 26 or later. SpeedDock is developed and tested on macOS 27 on Apple silicon.
- Xcode 26 or later (Swift 6.2) to build it.

## Building

```bash
./scripts/build.sh run
```

This builds a release version, installs it as `/Applications/SpeedDock.app`
(replacing any copy that's already there) and launches it. SpeedDock runs without a
Dock icon. Right-click a panel to open Settings.

### Signing and the Accessibility permission

macOS ties the Accessibility permission to the app's code signature. With an ad-hoc
signature (the default) the signature changes on every build, so after each rebuild
you have to remove SpeedDock from Privacy & Security › Accessibility and add it again.

To avoid that, create a self-signed code-signing certificate named **SpeedDock Dev**
in Keychain Access (Certificate Assistant › Create a Certificate…, type "Code
Signing"). `build.sh` uses it automatically. To use another identity, set
`SPEEDDOCK_SIGN_ID`.

If the permission ever looks stuck (it's on in Settings, but SpeedDock still says it
doesn't have it), reset it and relaunch:

```bash
tccutil reset Accessibility com.speeddock.SpeedDock
```

## Permissions

SpeedDock asks for a permission only when something needs it. Accessibility is the
one permission it asks for at first launch, because the panels can't work without
it. Every other permission belongs to a single module and is asked for when you turn
that module on in Settings. Each request first explains why it's needed, and
"Not Now" leaves the module on but inactive until you grant it.

| Permission | Used by | Why |
|---|---|---|
| Accessibility | The panels, Window Presets, Clipboard | Reading the Dock's size and position is how the panels know where to go. Window Presets moves and resizes other apps' windows. Clipboard notices ⌘-key presses to know when to look for a new copy. |
| Screen Recording | Magnifier | The loupe shows an enlarged image of the screen under the pointer. |
| Paste from Other Apps | Clipboard | Keeping a history means reading the clipboard after each copy. Copies that password managers mark as secret are skipped, and the history is never written to disk. |
| Full Disk Access | Touch Screen | See below. |
| Automation (System Events) | Appearance | Only a fallback for if a future macOS removes the call SpeedDock normally uses. As long as that call exists, you won't see this request. |

### Why Touch Screen needs Full Disk Access

Full Disk Access sounds like far more than turning a touch screen on and off, and it
is, but there's no narrower permission that does the job.

The touch on/off switch is the setting "Ignore Touch Gestures" in System Settings ›
Accessibility › Touch. macOS stores it in the `com.apple.universalaccess`
preferences, and macOS protects that whole domain: only System Settings itself and apps
with Full Disk Access may change it. There's no public API for this setting and no
permission that covers only this domain, so the only options are Full Disk Access or
no Touch Screen module at all.

What SpeedDock does with it:

- It writes that one setting, through the same system component System Settings uses.
- It doesn't read or change any other protected data. The only other protected file it
  touches is a check that opens the privacy database (`TCC.db`) and closes it again
  right away, without reading it, to see whether Full Disk Access is on, because macOS
  has no call that answers that question.
- When you turn touch back on, it restarts `AXVisualSupportAgent`, the system process
  that blocks touches, because that process only accepts the "touch on" message from
  System Settings. macOS starts it again right away.

If you'd rather not grant it, leave the Touch Screen module off.

## Private APIs

A few features use parts of macOS that Apple doesn't document. They can stop working
after a macOS update. When that happens the feature turns itself off and the rest of
SpeedDock keeps working.

| Feature | What it uses |
|---|---|
| Appearance | SkyLight's appearance calls, the ones System Settings uses (falls back to System Events). |
| Logo Light | CoreBrightness's `LEBacklightMode` and the logo's PWM channel in IOKit. |
| Touch Screen | UniversalAccess's `UASidecarTouchDisableManager`. |
| Lock Screen | `SACLockScreenImmediate` from the login framework. |
| Dock lock | The Dock's hidden `allow-display-switching` preference. |

Because of these, and because SpeedDock needs Accessibility, it can't be sandboxed or
distributed through the Mac App Store.

## Debugging

```bash
./scripts/build.sh debug
```

builds with test hooks compiled in and launches SpeedDock with `SPEEDDOCK_DEBUG=1`,
logging to `build/debug.log`. The test hooks let other processes post clicks and
drags through SpeedDock's permissions, so normal builds leave them out.

## Efficiency

SpeedDock is written to be as resource-light as it can possibly be. It is designed to replace many seperate single-purpose background apps into a single, efficient package. The idle app uses only 17mb of RAM with all modules loaded.

For reference, tools like [DockAnchor](https://github.com/bwya77/DockAnchor) use more RAM for its single purpose than the entirety of SpeedDock where it is just 1 of its many features.

## Credits

Logo Light follows the approach of [LogoLight](https://github.com/jaxmef/LogoLight)
(MIT) for driving the lid logo.

SpeedDock isn't affiliated with or endorsed by Apple.

## License

[MIT](LICENSE)

## Author

SpeedDock is created by me, Wout.
The majority of the code is written with assistance of Claude Code, as I do not have experience with native Swift code.
It is not 'vibecoded' however, as I closely monitor its structure, quality and efficiency.
