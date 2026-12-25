<div align="center">

<img src="assets/icon.png" width="128" alt="">

# StayOn

A tiny Mac menu bar app with two switches:<br>keep the screen on, and keep the Mac running with the lid closed.

<img src="assets/menu.png" width="720" alt="The StayOn menu under its coffee cup in the menu bar: switches for Keep Screen On and Stay Awake with Lid Closed, and Lock Keyboard for Cleaning. Then the time on, battery, temperature and a bar for each processor core, the RAM and the apps that use the most of it, how the last time with the lid closed went, Open Dashboard, and a switch for Open at Login">

</div>

<br>

Close your laptop and let Claude Code, a big download or a long build finish.

## Install

Paste this into Terminal:

```sh
curl -fsSL https://raw.githubusercontent.com/nikola0020/StayOn/main/install.sh | sh
```

It downloads the latest release, puts StayOn in your Applications folder and opens it. You can read [the script](install.sh) first, it's short.

When there is a new version, **Update** shows up in StayOn's menu. One click installs it. If you have 1.3 or older, run the command above once more.

### Without Terminal

1. Download [StayOn.zip](https://github.com/nikola0020/StayOn/releases/latest/download/StayOn.zip) and double-click it.
2. Drag StayOn into your Applications folder and open it. macOS will say it can't verify the app, because it isn't notarized by Apple.
3. Go to System Settings > Privacy & Security, scroll down to Security and click **Open Anyway**.

Needs macOS 15 or later, on Apple Silicon or Intel.

## Use

Click the coffee cup in the menu bar.

| Switch | What it does |
| --- | --- |
| **Keep Screen On** | Stops the screen from turning off by itself. |
| **Stay Awake with Lid Closed** | Keeps the Mac running after you close it. The screen still turns off. |
| **Open at Login** | Brings StayOn back after a restart. This one starts switched on. |

The cup shows what's going on: an outline when everything is off, filled when the screen stays on, steaming when the Mac won't sleep.

The first time you turn on **Stay Awake with Lid Closed**, your Mac asks for your password. [Here is why.](#why-does-it-need-my-password)

### Clean the keyboard

Choose **Lock Keyboard for Cleaning**. The screen goes black and no key does anything, so you can wipe away while everything keeps running. Click **Unlock** when you're done.

Go easy on the Touch ID or power button. A press might still lock the screen, and holding it down turns off any Mac.

It needs no permission and can't see what you type in other apps. The keyboard also comes back by itself when the screen locks or turns off, when StayOn quits, and after 5 minutes without anyone touching the Mac.

### See how it's going

Below the switches, the menu shows:

| Status | What it tells you |
| --- | --- |
| **Time On** | How long StayOn has been on. Time the Mac spent asleep doesn't count. |
| **Battery** | How full it is, and how long it will last. |
| **CPU Temperature** | The average of the processor's own sensors, and whether macOS calls the Mac normal, warm, hot or too hot. |
| **The bars** | One for each processor core. The fuller the bar, the busier the core. The color goes from blue when it's cool to red when it's hot. |
| **RAM** | How much memory is in use, counted like Activity Monitor does, and whether macOS calls that normal, high or too high. |
| **The apps** | The five that use the most memory, each with everything it started, like the terminals inside VS Code. |
| **Last Lid Close** | How long the lid was closed and if the Mac stayed on, with the battery before and after and the highest temperature. |

The fast and the efficient cores each show their own temperature on M2, M3, M4 and the regular M5. On other chips all bars get the color of the average. Intel Macs show the temperature as just the word, without degrees, and often two bars per core.

Together the apps can use more memory than your Mac has. macOS then compresses some of it and moves some to the disk, which makes the Mac slower.

### Look back

<img src="assets/dashboard.png" width="720" alt="The StayOn dashboard for the last 24 hours. At the top the battery used, how long a full battery lasts, the highest temperature and how long the lid was closed. Below that graphs of the battery, the battery used per hour, the processor's temperature and use, and the RAM">

**Open Dashboard** shows graphs of the last 24 hours, or the last 7, 30 or 90 days. Move the pointer over one of them, and all of them show how it was at that moment. Below the graphs is a list of the last times the lid was closed.

StayOn writes down a line of numbers every minute. macOS keeps about a week of battery levels itself, so that graph has something to show right away. The others start when you install StayOn 1.4.

The history stays on your Mac, in `~/Library/Application Support/StayOn`. Everything older than about three months gets deleted.

## Good to know

- **Don't put it in a bag while it's on.** A closed Mac that is still working gets warm, and in a bag the heat has nowhere to go.
- **Nothing puts the Mac to sleep while the lid switch is on,** not even Sleep in the Apple menu.
- **It can't keep the internet on.** If your Mac uses your phone's hotspot, leave the phone next to it, or Claude Code and downloads will stop.
- **It steps aside when it should.** At 5% battery without a charger, or when the Mac gets critically hot, StayOn lets it sleep until that has passed.
- **It cleans up after itself.** Normal sleep comes back when you turn the switch off or quit StayOn, and also if the app crashes.

## Why does it need my password?

The usual way to keep a Mac awake, which is also what `caffeinate` does, stops working when the lid closes. The setting that still works is `disablesleep` in Apple's own `pmset` tool, and macOS only lets an administrator change it.

So StayOn asks once and adds one rule, in `/etc/sudoers.d/stayon`. It lets your account run these two commands without a password, and nothing else:

```sh
/usr/bin/pmset -a disablesleep 1
/usr/bin/pmset -a disablesleep 0
```

macOS shows the password prompt, so StayOn never sees what you type.

## Does it send anything?

No. Once a day it asks GitHub for the number of the latest version, and that is all it uses the internet for. It downloads something only when you click **Update**.

## Uninstall

Turn off **Open at Login**, quit StayOn from its menu, then run:

```sh
rm -rf /Applications/StayOn.app
rm -rf ~/Library/Application\ Support/StayOn
sudo rm -f /etc/sudoers.d/stayon
```

If your Mac ever won't sleep after that, `sudo pmset -a disablesleep 0` puts it right.

## Build it yourself

You need Xcode or its command line tools.

```sh
git clone https://github.com/nikola0020/StayOn.git
cd StayOn
./build.sh
```

This builds the app and installs it. There are no dependencies, only these Swift files:

| File | What it does |
| --- | --- |
| [main.swift](main.swift) | The menu |
| [Power.swift](Power.swift) | Keeps the Mac awake |
| [Status.swift](Status.swift) | Measures how the Mac is doing |
| [History.swift](History.swift) | Writes that down every minute |
| [Dashboard.swift](Dashboard.swift) | Shows it in graphs |
| [Keyboard.swift](Keyboard.swift) | Locks the keyboard |
| [Updates.swift](Updates.swift) | Looks for new versions |

StayOn is made on an M4 MacBook Air with macOS 26. macOS 15 and Intel Macs should work, but nobody has tried them on a real machine yet, so please [open an issue](https://github.com/nikola0020/StayOn/issues) if something is off.

## License

[MIT](LICENSE). The cup in the app icon comes from [Lucide](https://lucide.dev), under [its own license](THIRD-PARTY-NOTICES.txt).
