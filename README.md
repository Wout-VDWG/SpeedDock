# SpeedDock

![SpeedDock: panels of one-click tools on both sides of the macOS Dock, with its Settings window](docs/images/banner.jpg)

SpeedDock adds two small panels next to the macOS Dock, one on each side, filled with
one-click tools. It doesn't replace the Dock, but sits on either side of it. When the Dock grows,
shrinks, hides or moves to another edge or display, the panels move with it, and when
space runs out, you decide which modules hide first.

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
| Days Counter | Days until a date, or since it: before the day it counts the days left, after it the days since. Click it to pick the date on a calendar and give it a name, like Holiday. |
| Stopwatch | Time how long something takes. |
| Pomodoro | Focus in rounds, with a break after each: 25 minutes of focus, a 5-minute break, and a 15-minute break after every fourth round (all four are options). Click to start, pause or resume. When time's up it pulses until you click it to start the next segment; right-click to pause, skip or reset. |
| Shortcuts | Run your Shortcuts with one click. |
| Lock Screen | Locks the Mac right away. |
| Appearance | Switch the Mac between Light, Dark and Automatic. |
| Touch Screen | Turn the touch display on or off. |
| Logo Light | Dim or turn off the glowing logo on the lid. |
| Window Presets | Save where your windows are and put them back with a click. |
| CPU & Memory | How busy the processor and memory are: two bars (Small), two rings (Medium), or a CPU graph and a memory ring (Large). Click it for the CPU history and load, what the memory is used for, memory pressure and swap. |

Each layout has a page in Settings (Default, to start with) that shows both panels next
to the Dock: drag modules there to move or reorder them, and turn a panel off with the
switch under it. Below that, the Modules tab
turns modules on or off, and the Priority tab chooses which ones hide first when the
Dock grows. Touch Screen and Logo Light only appear on Macs with that hardware.

CPU & Memory, Pomodoro and Days Counter come in three sizes: one, two or three icons
wide, picked next to their switch. Pomodoro shows a ring with the minutes left (Small),
adds the time left beside it (Medium), and when the segment ends (Large). Days Counter
shows the number of days (Small), adds a calendar page with the date (Medium), and what
it counts to, like "days until Holiday" (Large).

CPU & Memory and Days Counter are off until you turn them on; Days Counter has nothing
to count until you choose a date. CPU & Memory only updates while you can see it: when
the Dock hides, a full-screen app covers the panel or the display sleeps, it stops
measuring until it's back. Days Counter runs no timer at all: it redraws when the day
changes. Pomodoro's time runs on while it's out of sight, but it only
redraws while you can see it.

The panels' look is up to you: plain symbols on glass that matches the Dock (top), or
coloured icons on tinted glass (bottom), among other combinations in Settings › General.

![The same panels in two styles: plain symbols on Dock glass, and coloured icons on red tinted glass](docs/images/styles.jpg)

## Per-app layouts

Give an app its own layout, and the panels switch to it when that app comes to the
front: a CPU graph and Localhost for your editor, the Color Picker and the File Shelf
for a design app. Your first layout is **Default**, used by every app without its own.

Make another with **New Layout…** in the Settings sidebar, as a copy of one you have or
with empty panels, and pick the apps that use it. Right-click a panel to see which layout
is showing, give the app in front a layout, or edit the one showing. Settings › Per-App
Layouts lists every app with its layout.

The panels switch a moment after an app comes to the front (0.3 seconds unless you
change it), so ⌘-Tabbing past an app doesn't flash its layout. Apps without a layout
use Default, or keep the last layout shown if you choose that. A module that's hidden in
one layout keeps running when another layout uses it: a Pomodoro keeps counting and the
Clipboard keeps its history.

## Features

Settings › Features has extras for the Dock itself. They're off until you turn them on,
and nothing runs for one that's off.

**Dock lock** stops the Dock from jumping to another display when the pointer pushes
against that display's bottom edge, without having to turn off "Displays have separate
Spaces" in System Settings.

**Window previews** work like the Windows taskbar: rest the pointer on a running app in
the Dock and its windows appear above the icon. Click one to bring that window forward,
or its × (or a middle-click) to close it. Previews show the windows on the Spaces you're
on, and minimized ones. Nothing watches the pointer: the Dock itself reports which icon
is under it. Windows are captured only when a preview opens, scaled down to the size
they're shown at, and dropped when it closes. So previews cost nothing until you use
them, and opening one takes about 20 ms of processor time.

**Closing windows** can make apps quit the way they do on Windows: close an app's last
window and a second later it quits, the same as ⌘Q, so it can still ask about unsaved
work. Minimized windows and windows on other Spaces or in full screen keep an app open.
Apps in the Keep Running list stay open without windows. The list starts with music,
mail, chat and call apps, which work in the background. Finder never quits, and neither
do apps that drop their Dock icon when their window closes, as many menu bar apps do.
Nothing is polled: an Accessibility observer per app hears its windows open and close.

## Installing

```bash
brew tap Wout-VDWG/tap
brew trust wout-vdwg/tap
brew install --cask speeddock
```

Homebrew only installs from a third-party tap after you trust it, which is what
the middle line does.

SpeedDock isn't notarized by Apple, so macOS blocks it the first time you open it.
Open it once, then click **Open Anyway** under System Settings › Privacy & Security.
Update with `brew upgrade --cask speeddock`.

You can also download the zip from [Releases](https://github.com/Wout-VDWG/SpeedDock/releases)
and move `SpeedDock.app` to your Applications folder.

## Requirements

- macOS 26 or later on Apple silicon. SpeedDock is developed and tested on macOS 27.
- To build it yourself: Xcode 26 or later, or just its Command Line Tools (Swift 6.2).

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
it. Every other permission belongs to a single module or feature and is asked for when
you turn it on in Settings. Each request first explains why it's needed. "Not Now"
turns it off again, and turning it back on asks again.

| Permission | Used by | Why |
|---|---|---|
| Accessibility | The panels, Window Presets, Clipboard, Closing windows | Reading the Dock's size and position is how the panels know where to go. Window Presets moves and resizes other apps' windows. Clipboard notices ⌘-key presses to know when to look for a new copy. Closing windows hears when an app's windows open and close. |
| Screen Recording | Magnifier, Window previews | The loupe shows an enlarged image of the screen under the pointer. Window previews show a small picture of each window; without the permission they show the app's icon instead. |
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
| Window previews | SkyLight's `CGSHWCaptureWindowList`, which captures one window by its number without listing every window first, and `_AXUIElementGetWindow`, which finds that number. Without them the previews show the app's icon instead of a picture. |
| Closing windows | SkyLight's `SLSWindowQueryWindows`, which tells a window on another Space or in full screen from one an app has closed but kept. Without it no app is quit. |

Because of these, and because SpeedDock needs Accessibility, it can't be sandboxed or
distributed through the Mac App Store.

## Debugging

```bash
./scripts/build.sh debug
```

builds with test hooks compiled in and launches SpeedDock with `SPEEDDOCK_DEBUG=1`,
logging to `build/debug.log`. The test hooks let other processes post clicks and
drags through SpeedDock's permissions, so normal builds leave them out.

## Releasing

Set the new version in `App/Info.plist`, commit and push, then run:

```bash
./scripts/release.sh
```

It builds and signs the app, publishes it as a GitHub release and points the
Homebrew tap at it. Releases are always signed with the same certificate, so users
keep their permissions when they update.

## Efficiency

SpeedDock is written to be as resource-light as it can possibly be. A module that's off, or has no room in its panel, isn't loaded at all. It's designed to replace many separate single-purpose background apps with a single, efficient package. The idle app uses only about 20 MB of RAM with all modules loaded.

For reference, tools like [DockAnchor](https://github.com/bwya77/DockAnchor) use more RAM for their single purpose than all of SpeedDock, where that's just one of many features.

## Credits

Logo Light follows the approach of [LogoLight](https://github.com/jaxmef/LogoLight)
(MIT) for driving the lid logo.

Window previews were inspired by [DockDoor](https://github.com/ejbills/DockDoor). SpeedDock
shares no code with it.

SpeedDock isn't affiliated with or endorsed by Apple.

## License

[MIT](LICENSE)

## Author

SpeedDock is made by me, Wout. Most of the code is written with the help of Claude Code, since I don't have experience with native Swift. It isn't 'vibecoded', though: I closely monitor its structure, quality and efficiency.
