# Lua-OS

An operating system for the computers of [FicsIt-Networks](https://ficsit.app/mod/FicsItNetworks)
(1.3) in Satisfactory, made to feel like Linux: a shell with pipes and
jobs, `ls`, `cat`, `nano`, `top`, `ps`, `systemctl`, `journalctl`, `ssh`,
`pacman` and more. It also comes with drivers and commands for the
factory itself, so you can run your factory from the command line.

```
machine                      every machine on the network, what it makes and why it stopped
machine 3 clock 150          set a machine's clock speed
power                        each power circuit: what is made, used and stored
lights nightmode on          a Lights Control Panel
train / truck / drone        stations and what they move
sink                         the AWESOME Sink's coupons
indicator 1 red              Indicator Poles, buzzers, speakers (ogg123)
pacman -S factory            add-on tools, like factory: what your factory
                             produces and consumes, on the whole screen
```

Every command takes `-h` for its help.

## What a computer needs

- A Computer Case with a Lua CPU, RAM and an EEPROM
- A hard drive
- A GPU (T1 or T2) and a screen: a Screen Driver card in the case, or a
  screen on the network
- Optional: a Network Card (other computers, `ssh`, updates and packages
  from them), an Internet Card (`curl`), network cable to the buildings
  you want to control

## Install

### From the internet

The computer needs an Internet Card, a GPU with a Screen Driver card (to
type on) and an empty drive.

1. Open the computer's EEPROM and paste in the contents of
   [`netinstall.lua`](https://github.com/KalebGore28/Lua-OS/releases/latest/download/netinstall.lua)
   (the same file as [`boot/netinstall.lua`](rootfs/boot/netinstall.lua)).
2. Turn the computer on. It asks on screen before it connects to the
   internet; press `y`. It downloads the newest release onto the drive,
   puts the real bootloader in the EEPROM and starts Lua-OS.

If a drive already has Lua-OS, the installer offers to start that one
instead (no internet needed), or to download the newest over it.

### By hand

1. Build the computer with a drive in it, and turn it on once, so the game
   makes the drive's folder:
   `%LOCALAPPDATA%\FactoryGame\Saved\SaveGames\Computers\<drive UUID>` (the
   newest folder there).
2. Download `luaos-<build>.zip` from the
   [latest release](https://github.com/KalebGore28/Lua-OS/releases/latest)
   and unzip its files into that folder, so it has `bin`, `boot`, `etc`,
   `lib` and so on.
3. In the game, open the computer's EEPROM and paste in the contents of
   [`boot/eeprom.lua`](rootfs/boot/eeprom.lua). Turn the computer on.

### From another Lua-OS computer

Put a second drive in it and run `luaos-install`, then move the drive to
the new computer and paste [`boot/eeprom.lua`](rootfs/boot/eeprom.lua) into
its EEPROM.

## Updates and packages

A computer that runs `luaos-updated` (`systemctl enable --now luaos-updated`)
shares its Lua-OS and its packages with the network. Others update with
`luaos-update` and install packages with `pacman -S NAME`. The newest build
wins.

Each push to `main` makes a new [release](https://github.com/KalebGore28/Lua-OS/releases),
numbered by build. With an Internet Card, `luaos-update --from github`
updates from the newest release and `pacman -S github/NAME` installs a
package from it. Both ask before they connect to the internet, every time.

## Developing

`rootfs/` is the drive: in development a game computer's drive folder is
linked to it, so a change is live after a reboot. [`dev/`](dev/README.md)
has a simulator that boots Lua-OS outside the game, and tests. Turn on the
commit hook once per clone, so `BUILD_ID` follows the commit count like
the releases do:

```sh
git config core.hooksPath .githooks
```
